use crate::Result;
use crate::backdrop::Backdrop;
use crate::controls::progress::Progress;
use crate::style::Appearance;
use crate::wire::{Key, Kind, Tree};

pub(crate) struct WindowDeclaration {
    pub(crate) content: Key,
    pub(crate) tray: Option<Key>,
    pub(crate) taskbar_progress: Progress,
    pub(crate) appearance: Appearance,
    /// Only the Windows host applies the backdrop.
    #[cfg_attr(not(windows), allow(dead_code))]
    pub(crate) backdrop: Backdrop,
}

impl WindowDeclaration {
    pub(crate) fn read(tree: &Tree, wrapper: Option<Key>, content_root: Key) -> Result<Self> {
        let Some(wrapper) = wrapper else {
            return Ok(Self {
                content: content_root,
                tray: None,
                taskbar_progress: Progress::Idle,
                appearance: Appearance::default(),
                backdrop: Backdrop::default(),
            });
        };

        let mut content = None;
        let mut tray = None;
        let children = elements(tree, wrapper);
        for (child, tag) in children {
            match tag {
                "ui-window-content" if content.is_none() => content = Some(child),
                "ui-tray" if tray.is_none() => tray = Some(child),
                _ => return Err(format!("unexpected or repeated window declaration {tag:?}")),
            }
        }
        let backdrop = Backdrop::parse(tree.node(wrapper).attr("backdrop").unwrap_or(""))?;
        let mut appearance =
            Appearance::parse(tree.node(wrapper).attr("appearance").unwrap_or(""))?;
        appearance.material = backdrop.material;
        Ok(Self {
            content: content.ok_or("Ui.window needs a content element")?,
            tray,
            taskbar_progress: Progress::parse(
                tree.node(wrapper).attr("taskbar-progress").unwrap_or(""),
            )?,
            appearance,
            backdrop,
        })
    }
}

pub(crate) fn elements(tree: &Tree, parent: Key) -> impl Iterator<Item = (Key, &str)> + Clone {
    tree.node(parent)
        .children
        .iter()
        .filter_map(|&key| match &tree.node(key).kind {
            Kind::Element(tag) => Some((key, tag.as_str())),
            _ => None,
        })
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::wire::{ROOT, Reader, put_str};

    fn add_element(tree: &mut Tree, id: u32, parent: u32, tag: &str) {
        let mut command = Vec::new();
        for number in [id, parent, 0] {
            command.extend(number.to_le_bytes());
        }
        command.push(0);
        put_str(&mut command, "");
        put_str(&mut command, tag);
        command.push(0);
        assert!(tree.command(8, &mut Reader::new(&command)).unwrap());
    }

    #[test]
    fn places_the_root_wrapper_and_restores_implicit_content_when_removed() {
        let mut tree = Tree::new();
        add_element(&mut tree, 1, 0, "ui-window");
        add_element(&mut tree, 2, 1, "ui-window-content");
        add_element(&mut tree, 3, 1, "ui-tray");
        let window = WindowDeclaration::read(&tree, Some(1), ROOT).unwrap();
        assert_eq!(window.content, *tree.node(1).children.first().unwrap());
        assert_eq!(window.appearance, Appearance::default());
        assert!(window.tray.is_some());

        tree.command(5, &mut Reader::new(&1u32.to_le_bytes()))
            .unwrap();
        let window = WindowDeclaration::read(&tree, None, ROOT).unwrap();
        assert_eq!(window.content, ROOT);
        assert!(window.tray.is_none());
        assert_eq!(window.taskbar_progress, Progress::Idle);
    }

    #[test]
    fn rejects_multiple_chrome_declarations() {
        let mut tree = Tree::new();
        add_element(&mut tree, 1, 0, "ui-window");
        add_element(&mut tree, 3, 1, "ui-window-content");
        add_element(&mut tree, 4, 1, "ui-tray");
        add_element(&mut tree, 5, 1, "ui-tray");
        assert!(WindowDeclaration::read(&tree, Some(1), ROOT).is_err());
    }
}
