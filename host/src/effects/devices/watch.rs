//! A device broadcast is a hint. Compare filtered snapshots on a helper
//! thread to report COM names and to avoid leaking ungranted HID paths.

use super::*;

// Both kinds of watch produce the same answer tags.
const DEVICE_CHANGE: u16 = 320;
const DEVICE_ERROR: u16 = 321;
use std::collections::{BTreeMap, BTreeSet};
use std::sync::mpsc;
use windows_sys::{Win32::UI::WindowsAndMessaging::*, core::GUID};

// Keep the release path behind the grant, too.
pub(super) struct Listener {
    handle: HDEVNOTIFY,
    release: unsafe extern "system" fn(HDEVNOTIFY) -> i32,
}
impl Listener {
    pub(super) fn new(hwnd: HWND, guid: GUID) -> Result<Self> {
        let filter = DEV_BROADCAST_DEVICEINTERFACE_W {
            dbcc_size: size_of::<DEV_BROADCAST_DEVICEINTERFACE_W>() as u32,
            dbcc_devicetype: DBT_DEVTYP_DEVICEINTERFACE,
            dbcc_classguid: guid,
            ..Default::default()
        };
        let handle = unsafe {
            RegisterDeviceNotificationW(
                hwnd,
                (&raw const filter).cast(),
                DEVICE_NOTIFY_WINDOW_HANDLE,
            )
        };
        if handle.is_null() {
            Err(UNAVAILABLE)
        } else {
            Ok(Self {
                handle,
                release: UnregisterDeviceNotification,
            })
        }
    }
}
impl Drop for Listener {
    fn drop(&mut self) {
        unsafe { (self.release)(self.handle) };
    }
}

struct Watch {
    subscribers: BTreeSet<u32>,
    _listener: Option<Listener>,
    baseline: Option<BTreeSet<String>>,
    result: Option<mpsc::Receiver<Result<BTreeSet<String>>>>,
    dirty: bool,
}

impl Watch {
    fn refresh(&mut self, driver: &Driver) -> Result<()> {
        if self.result.is_some() {
            self.dirty = true;
            return Ok(());
        }
        let (send, receive) = mpsc::channel();
        let list = driver.list;
        std::thread::Builder::new()
            .name("device changes".into())
            .spawn(move || {
                let names = list().map(|rows| rows.into_iter().map(|row| row.path).collect());
                let _ = send.send(names);
            })
            .map_err(|_| UNAVAILABLE)?;
        self.result = Some(receive);
        self.dirty = false;
        Ok(())
    }
    fn notify(&self, arrived: bool, path: &str, answers: &mut Vec<(u32, Vec<u8>)>) {
        let mut payload = vec![u8::from(arrived)];
        put_str(&mut payload, path);
        for &id in &self.subscribers {
            answers.push((
                id,
                crate::wire::service_answer(false, DEVICE_CHANGE, 0, &payload),
            ));
        }
    }
}

#[derive(Default)]
pub(in crate::effects) struct Watches(BTreeMap<Class, Watch>);
impl Watches {
    pub(in crate::effects) fn subscribe(
        &mut self,
        id: u32,
        kind: u16,
        hwnd: HWND,
        simulated: bool,
    ) -> Result<()> {
        let class = if kind == SERIAL_WATCH { Serial } else { Hid };
        let driver = class.driver()?;
        if let std::collections::btree_map::Entry::Vacant(entry) = self.0.entry(class) {
            let listener = if simulated {
                None
            } else {
                Some((driver.subscribe)(hwnd)?)
            };
            let mut watch = Watch {
                subscribers: BTreeSet::new(),
                _listener: listener,
                baseline: None,
                result: None,
                dirty: false,
            };
            if !simulated {
                watch.refresh(driver)?;
            }
            entry.insert(watch);
        }
        self.0.get_mut(&class).unwrap().subscribers.insert(id);
        Ok(())
    }
    pub(in crate::effects) fn cancel(&mut self, id: u32) -> bool {
        let mut removed = false;
        self.0.retain(|_, watch| {
            removed |= watch.subscribers.remove(&id);
            !watch.subscribers.is_empty()
        });
        removed
    }
    pub(in crate::effects) fn busy(&self) -> bool {
        self.0
            .values()
            .any(|watch| watch.result.is_some() || watch.dirty)
    }
    pub(in crate::effects) fn refresh(&mut self) {
        for watch in self.0.values_mut() {
            watch.dirty = true;
        }
    }
    pub(in crate::effects) fn poll(&mut self, answers: &mut Vec<(u32, Vec<u8>)>) {
        self.0.retain(|class, watch| {
            if let Some(receive) = &watch.result {
                match receive.try_recv() {
                    Err(mpsc::TryRecvError::Empty) => return true,
                    Err(_) | Ok(Err(_)) => {
                        for &id in &watch.subscribers {
                            answers.push((id, failed(UNAVAILABLE)));
                        }
                        return false;
                    }
                    Ok(Ok(current)) => {
                        if let Some(previous) = &watch.baseline {
                            for path in previous.difference(&current) {
                                watch.notify(false, path, answers);
                            }
                            for path in current.difference(previous) {
                                watch.notify(true, path, answers);
                            }
                        }
                        watch.baseline = Some(current);
                        watch.result = None;
                    }
                }
            }
            if watch.dirty
                && class
                    .driver()
                    .and_then(|driver| watch.refresh(driver))
                    .is_err()
            {
                for &id in &watch.subscribers {
                    answers.push((id, failed(UNAVAILABLE)));
                }
                return false;
            }
            true
        });
    }
}

pub(in crate::effects) fn failed(code: u8) -> Vec<u8> {
    crate::wire::service_answer(true, DEVICE_ERROR, 0, &[code])
}

impl crate::effects::Effects {
    pub(crate) fn on_device_change(&mut self) {
        if self.spec.is_none() {
            self.device_watches.refresh();
        }
    }
    pub(crate) fn simulate_device(
        &self,
        kind: &str,
        path: &str,
        action: &str,
    ) -> crate::Result<()> {
        let class = match kind {
            "serial" => Serial,
            "hid" => Hid,
            _ => return Err("unknown device class".into()),
        };
        let arrived = match action {
            "arrived" => true,
            "removed" => false,
            _ => return Err("unknown device action".into()),
        };
        let visible = crate::spec::io::with(|io| io.devices.change(class, path, arrived))
            .ok_or("missing device simulation")??;
        if visible && let Some(watch) = self.device_watches.0.get(&class) {
            let mut answers = Vec::new();
            watch.notify(arrived, path, &mut answers);
            for (id, payload) in answers {
                self.answer(id, payload)
            }
        }
        Ok(())
    }
}
