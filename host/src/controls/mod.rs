//! Native Win32 control projections and their portable models.

#[cfg(any(test, windows))]
#[cfg_attr(not(windows), allow(dead_code))]
pub(crate) mod collection;

#[cfg(windows)]
pub(crate) mod choice;
#[cfg(windows)]
pub(crate) mod command_icon;
#[cfg(windows)]
pub(crate) mod grid;
#[cfg(any(test, windows))]
pub(crate) mod list_view;
#[cfg(windows)]
pub(crate) mod picture;
#[cfg(any(test, windows))]
pub(crate) mod progress;
#[cfg(any(test, windows))]
pub(crate) mod slider;
#[cfg(any(test, windows))]
pub(crate) mod toolbar;
#[cfg(any(test, windows))]
pub(crate) mod tree_model;
#[cfg(windows)]
pub(crate) mod tree_view;
