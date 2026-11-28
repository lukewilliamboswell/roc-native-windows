//! Build wire command batches by name in tests, instead of by byte.

use crate::wire::{Reader, Tree, put_str};

/// A batch of engine view commands, encoded as `Tree::command` reads them.
#[derive(Default)]
pub(crate) struct Commands(Vec<u8>);

impl Commands {
    pub(crate) fn new() -> Self {
        Self::default()
    }

    fn op(&mut self, code: u8, words: &[u32]) -> &mut Self {
        self.0.push(code);
        for word in words {
            self.0.extend_from_slice(&word.to_le_bytes());
        }
        self
    }

    fn name(&mut self, value: &str) -> &mut Self {
        self.0.push(0);
        put_str(&mut self.0, "");
        put_str(&mut self.0, value);
        self
    }

    /// Opcode 8: an element `tag` under `parent`, before `before` (0 appends).
    pub(crate) fn element(&mut self, id: u32, parent: u32, before: u32, tag: &str) -> &mut Self {
        self.op(8, &[id, parent, before]).name(tag);
        self.0.push(0);
        self
    }

    /// Opcode 10: a text node.
    pub(crate) fn text(&mut self, id: u32, parent: u32, before: u32, text: &str) -> &mut Self {
        self.op(10, &[id, parent, before]);
        put_str(&mut self.0, text);
        self
    }

    /// Opcode 9: set or, with `None`, remove an attribute.
    pub(crate) fn attr(&mut self, id: u32, name: &str, value: Option<&str>) -> &mut Self {
        self.op(9, &[id]).name(name);
        match value {
            Some(value) => {
                self.0.push(1);
                put_str(&mut self.0, value);
            }
            None => self.0.push(0),
        }
        self
    }

    /// Opcode 11: listen for `event` with `handler`.
    pub(crate) fn listen(&mut self, id: u32, handler: u32, event: &str) -> &mut Self {
        self.op(11, &[id, handler]);
        put_str(&mut self.0, event);
        self.0.push(1);
        self.0.extend_from_slice(&0u32.to_le_bytes());
        self
    }

    /// Opcode 12: replace a node's text (an element's children too).
    pub(crate) fn set_text(&mut self, id: u32, text: &str) -> &mut Self {
        self.op(12, &[id]);
        put_str(&mut self.0, text);
        self
    }

    /// Opcode 4: move `id` before `before` (0 moves it last).
    pub(crate) fn move_before(&mut self, id: u32, before: u32) -> &mut Self {
        self.op(4, &[id, before])
    }

    /// Opcode 5: remove a node and its subtree.
    pub(crate) fn remove(&mut self, id: u32) -> &mut Self {
        self.op(5, &[id])
    }

    /// Opcode 6: remove every child of `id`.
    pub(crate) fn clear(&mut self, id: u32) -> &mut Self {
        self.op(6, &[id, 0])
    }

    pub(crate) fn apply(&self, tree: &mut Tree) -> crate::Result<()> {
        let mut reader = Reader::new(&self.0);
        while !reader.done() {
            let opcode = reader.u8()?;
            if !tree.command(opcode, &mut reader)? {
                return Err(format!("opcode {opcode} is not a view command"));
            }
        }
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn builds_and_edits_a_tree_by_id() {
        let mut tree = Tree::new();
        Commands::new()
            .element(1, 0, 0, "ui-vstack")
            .element(2, 1, 0, "ui-button")
            .text(3, 2, 0, "Save")
            .element(4, 1, 2, "ui-text")
            .attr(2, "enabled", Some("false"))
            .listen(2, 7, "click")
            .apply(&mut tree)
            .unwrap();
        let key = |tree: &Tree, id| tree.key(id).unwrap();
        let button = key(&tree, 2);
        assert_eq!(tree.node(key(&tree, 1)).children, [key(&tree, 4), button]);
        assert_eq!(tree.caption(button), "Save");
        assert_eq!(tree.node(button).attr("enabled"), Some("false"));
        assert!(tree.node(button).listens("click"));

        Commands::new()
            .set_text(3, "Saved")
            .attr(2, "enabled", None)
            .move_before(2, 4)
            .remove(4)
            .apply(&mut tree)
            .unwrap();
        assert_eq!(tree.caption(button), "Saved");
        assert_eq!(tree.node(button).attr("enabled"), None);
        assert_eq!(tree.key(4), None);
        Commands::new().clear(1).apply(&mut tree).unwrap();
        assert!(tree.node(key(&tree, 1)).children.is_empty());
    }
}
