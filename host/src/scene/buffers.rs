//! Prepared `prim-layer` buffers (service kind 121, `buffer_bridge`)
//! reaching the scene hosts that hold their layers.
//!
//! A layer lives in the full-window scene host or in an embedded
//! `Control::Scene` child host, and either may be created after its
//! buffers arrived. So each update goes to every live host on the UI
//! thread that holds the layer, and the app keeps the buffer each slot
//! shows: a host seen for the first time gets all of them, and a known
//! host gets those of the layers the tree just created or changed.
//! Attaching the buffer a slot already shows changes nothing.

use std::cell::RefCell;
use std::collections::hash_map::Entry;
use std::collections::{BTreeMap, BTreeSet, HashMap};
use std::rc::{Rc, Weak};
use std::sync::Arc;

use host_scene::{BufferErrorCode, NodeId, NodeKind, PreparedBuffer};

use super::{SCENE_HOSTS, SceneHost, SceneWireEvent};
use crate::wire::Key as WireKey;
use crate::work::Op;

/// One layer slot: the layer's wire key and the slot id.
pub(crate) type LayerSlot = (WireKey, u16);

/// One prepared buffer to attach (`Some`) or clear (`None`).
pub(crate) type SlotChange = (LayerSlot, Option<Arc<PreparedBuffer>>);

thread_local! {
    /// Hosts that were given every attached buffer, by address. The weak
    /// handles keep each host's allocation, so a new host never reuses a
    /// known address.
    static FILLED: RefCell<HashMap<usize, Weak<RefCell<SceneHost>>>> =
        RefCell::new(HashMap::new());
}

/// The `buffer-error` event for a refused slot: `<slot>:<word>`.
pub(crate) fn refusal(key: WireKey, slot: u16, code: BufferErrorCode) -> SceneWireEvent {
    SceneWireEvent {
        node: key,
        event: "buffer-error",
        payload: format!("{slot}:{}", code.word()),
    }
}

impl SceneHost {
    /// Whether this host synced wire node `key` as a `prim-layer`.
    fn holds_layer(&self, key: WireKey) -> bool {
        self.synced_nodes.get(&NodeId(key as u64)) == Some(&NodeKind::Layer)
    }

    /// Attach (`Some`) or clear (`None`) `buffer` on slot `slot` of layer
    /// `key`, or `None` when this host does not hold that layer. A refused
    /// buffer leaves the slot as it was.
    pub(crate) fn attach_layer_buffer(
        &mut self,
        key: WireKey,
        slot: u16,
        buffer: Option<Arc<PreparedBuffer>>,
    ) -> Option<Result<(), BufferErrorCode>> {
        self.holds_layer(key)
            .then(|| self.scene.attach_buffer(NodeId(key as u64), slot, buffer))
    }

    /// The prepared geometry (slot 0) of layer `key`, for tests.
    #[cfg(test)]
    pub(crate) fn layer_geometry(&self, key: WireKey) -> Option<Arc<host_scene::PreparedGeometry>> {
        self.scene
            .node(NodeId(key as u64))?
            .layer_props
            .as_ref()?
            .geometry()
            .cloned()
    }
}

/// The live scene hosts on this thread, in window order.
fn hosts() -> Vec<Rc<RefCell<SceneHost>>> {
    let mut hosts: Vec<(usize, Rc<RefCell<SceneHost>>)> = SCENE_HOSTS.with(|map| {
        map.borrow()
            .iter()
            .filter_map(|(&hwnd, host)| Some((hwnd, host.upgrade()?)))
            .collect()
    });
    hosts.sort_by_key(|(hwnd, _)| *hwnd);
    hosts.into_iter().map(|(_, host)| host).collect()
}

/// Apply each batch of `changes` the host holds layers for, and present
/// the host if they damaged it. Collects the slots a layer refused.
fn apply(
    host: &Rc<RefCell<SceneHost>>,
    changes: &[&[SlotChange]],
    refused: &mut BTreeMap<LayerSlot, BufferErrorCode>,
) {
    if changes.iter().all(|batch| batch.is_empty()) {
        return;
    }
    let (a11y_events, announcements) = {
        let Ok(mut host) = host.try_borrow_mut() else {
            return;
        };
        let mut attached_any = false;
        for ((key, slot), buffer) in changes.iter().copied().flatten() {
            match host.attach_layer_buffer(*key, *slot, buffer.clone()) {
                Some(Ok(())) => attached_any = true,
                Some(Err(code)) => {
                    refused.insert((*key, *slot), code);
                }
                None => {}
            }
        }
        let _ = host.present_if_dirty();
        if attached_any {
            (host.sync_a11y(), host.take_pending_announcements())
        } else {
            (None, Vec::new())
        }
    };
    if let Some(events) = a11y_events {
        events.raise();
    }
    super::a11y::A11yShell::raise_pending_announcements(announcements);
}

/// Attach (`Some`) or clear (`None`) each slot in `updates` on the hosts
/// that hold its layer, then give `attached`, the buffer each slot shows,
/// to hosts seen for the first time and, on known hosts, to the layers in
/// `changed`. Returns each slot a layer refused, in key order.
pub(crate) fn publish(
    updates: &[SlotChange],
    attached: &BTreeMap<LayerSlot, Arc<PreparedBuffer>>,
    changed: &BTreeSet<WireKey>,
) -> Vec<(LayerSlot, BufferErrorCode)> {
    if updates.is_empty() && attached.is_empty() {
        return Vec::new();
    }
    let hosts = hosts();
    let remounted = if attached.is_empty() || changed.is_empty() {
        Vec::new()
    } else {
        remounted(attached, changed)
    };
    let mut everything = None;
    let mut refused = BTreeMap::new();
    FILLED.with(|filled| {
        let mut filled = filled.borrow_mut();
        filled.retain(|_, host| host.strong_count() > 0);
        for host in &hosts {
            let address = Rc::as_ptr(host) as usize;
            let extra = if let Entry::Vacant(seen) = filled.entry(address) {
                seen.insert(Rc::downgrade(host));
                everything.get_or_insert_with(|| {
                    crate::work::add(Op::BridgeVisit, attached.len() as u64);
                    attached
                        .iter()
                        .map(|(&slot, buffer)| (slot, Some(Arc::clone(buffer))))
                        .collect::<Vec<_>>()
                })
            } else {
                &remounted
            };
            apply(host, &[updates, extra], &mut refused);
        }
    });
    refused.into_iter().collect()
}

/// The attached buffers of the layers in `changed`, walking whichever of
/// the two is smaller.
fn remounted(
    attached: &BTreeMap<LayerSlot, Arc<PreparedBuffer>>,
    changed: &BTreeSet<WireKey>,
) -> Vec<SlotChange> {
    let some =
        |(&slot, buffer): (&LayerSlot, &Arc<PreparedBuffer>)| (slot, Some(Arc::clone(buffer)));
    if changed.len() < attached.len() {
        let mut walked = 0;
        let found = changed
            .iter()
            .flat_map(|&key| attached.range((key, 0)..=(key, u16::MAX)))
            .inspect(|_| walked += 1)
            .map(some)
            .collect();
        crate::work::add(Op::BridgeVisit, changed.len() as u64 + walked);
        found
    } else {
        crate::work::add(Op::BridgeVisit, attached.len() as u64);
        attached
            .iter()
            .filter(|((key, _), _)| changed.contains(key))
            .map(some)
            .collect()
    }
}

/// The prepared geometry of layer `key` in whichever host holds it.
#[cfg(test)]
pub(crate) fn layer_geometry(key: WireKey) -> Option<Arc<host_scene::PreparedGeometry>> {
    hosts()
        .iter()
        .find_map(|host| host.try_borrow().ok()?.layer_geometry(key))
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::scene::SceneHandle;
    use crate::wire::Tree as WireTree;
    use crate::wire_builder::Commands;
    use host_scene::prepare_layer_buffer;

    fn geometry() -> Arc<PreparedBuffer> {
        let bytes = crate::buffer_bridge::empty_geometry();
        Arc::new(prepare_layer_buffer(0, &bytes).unwrap())
    }

    fn shows(key: WireKey, buffer: &Arc<PreparedBuffer>) -> bool {
        let PreparedBuffer::Geometry(expected) = &**buffer else {
            return false;
        };
        layer_geometry(key).is_some_and(|shown| Arc::ptr_eq(&shown, expected))
    }

    // A buffer that arrived before its scene host existed reaches the
    // host when it is first seen, and a known host gets the buffers of the
    // layers the tree just created, and no others.
    #[test]
    fn hosts_and_layers_mounted_later_get_their_buffers() {
        let mut tree = WireTree::new();
        Commands::new()
            .element(1, 0, 0, "prim-canvas")
            .element(2, 1, 0, "prim-layer")
            .apply(&mut tree)
            .unwrap();
        let root = tree.key(1).unwrap();
        let first = tree.key(2).unwrap();
        let buffer = geometry();
        let mut attached = BTreeMap::from([((first, 0), Arc::clone(&buffer))]);
        let none = BTreeSet::new();
        // No host holds the layer yet.
        assert!(publish(&[((first, 0), Some(Arc::clone(&buffer)))], &attached, &none).is_empty());

        let handle = SceneHandle::new(std::ptr::null_mut(), false, "Buffers");
        handle.borrow_mut().sync_wire_tree(&tree, root).unwrap();
        assert!(layer_geometry(first).is_none());
        assert!(publish(&[], &attached, &none).is_empty());
        assert!(shows(first, &buffer));

        // A layer mounted into the known host after its buffer arrived.
        Commands::new()
            .element(3, 1, 0, "prim-layer")
            .apply(&mut tree)
            .unwrap();
        let second = tree.key(3).unwrap();
        handle.borrow_mut().sync_wire_tree(&tree, root).unwrap();
        let other = geometry();
        attached.insert((second, 0), Arc::clone(&other));
        publish(&[], &attached, &none);
        assert!(layer_geometry(second).is_none());
        publish(&[], &attached, &BTreeSet::from([second]));
        assert!(shows(second, &other) && shows(first, &buffer));

        // A clear detaches; a buffer of the wrong kind is refused and the
        // slot keeps what it had.
        let colors = Arc::new(prepare_layer_buffer(1, &[0; 4]).unwrap());
        attached.remove(&(first, 0));
        let refused = publish(
            &[((first, 0), None), ((second, 0), Some(colors))],
            &attached,
            &none,
        );
        assert_eq!(refused, [((second, 0), BufferErrorCode::InvalidBytes)]);
        assert!(layer_geometry(first).is_none() && shows(second, &other));
        assert_eq!(
            refusal(second, 0, BufferErrorCode::InvalidBytes).payload,
            "0:invalid-bytes"
        );
    }
}
