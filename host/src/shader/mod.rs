//! Direct3D 11 shader view host and portable DXBC bytecode reflection.

pub(crate) mod bytecode;

#[cfg(windows)]
mod d3d;
#[cfg(windows)]
mod native;
#[cfg(windows)]
mod worker;

#[cfg(windows)]
pub(crate) use native::*;
