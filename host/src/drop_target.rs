//! OLE `IDropTarget` registration for live drag-over highlights and Explorer file drops.

#![allow(non_snake_case)] // Keep the COM IDropTarget vtable method names.

use std::cell::Cell;
use std::ffi::c_void;
use std::mem::ManuallyDrop;
use std::path::PathBuf;
use std::ptr::null_mut;
use std::rc::Rc;
use windows::Win32::Foundation::{HWND, POINTL, S_OK};
use windows::Win32::System::Com::{DVASPECT_CONTENT, FORMATETC, IDataObject, TYMED_HGLOBAL};
use windows::Win32::System::Ole::{
    DROPEFFECT, DROPEFFECT_COPY, DROPEFFECT_NONE, IDropTarget, RegisterDragDrop, RevokeDragDrop,
};
use windows::core::{HRESULT, IUnknown, IUnknown_Vtbl, Interface, implement, interface};
use windows_sys::Win32::Foundation::{HWND as RawHwnd, POINT};
use windows_sys::Win32::Graphics::Gdi::ScreenToClient;
use windows_sys::Win32::UI::Shell::HDROP;

/// Standard Win32 clipboard format identifier for shell file drops.
const CF_HDROP: u16 = 15;

/// ABI-compatible layout for Win32 `STGMEDIUM` (`objidl.h`).
#[repr(C)]
struct StgMedium {
    tymed: u32,
    handle: *mut c_void,
    unk_for_release: *mut c_void,
}

#[repr(C)]
struct DataObjectVtbl {
    base: IUnknown_Vtbl,
    get_data: unsafe extern "system" fn(*mut c_void, *const FORMATETC, *mut StgMedium) -> HRESULT,
}

#[link(name = "ole32")]
unsafe extern "system" {
    fn ReleaseStgMedium(medium: *mut StgMedium);
}

/// COM `IDropTarget` ABI matching `oleidl.h` (`IID_IDropTarget`).
#[interface("00000122-0000-0000-c000-000000000046")]
unsafe trait DropTargetAbi: IUnknown {
    fn DragEnter(
        &self,
        pdataobj: *mut c_void,
        grfkeystate: u32,
        pt: POINTL,
        pdweffect: *mut DROPEFFECT,
    ) -> HRESULT;
    fn DragOver(&self, grfkeystate: u32, pt: POINTL, pdweffect: *mut DROPEFFECT) -> HRESULT;
    fn DragLeave(&self) -> HRESULT;
    fn Drop(
        &self,
        pdataobj: *mut c_void,
        grfkeystate: u32,
        pt: POINTL,
        pdweffect: *mut DROPEFFECT,
    ) -> HRESULT;
}

impl DropTargetAbi {
    fn into_drop_target(self) -> IDropTarget {
        // SAFETY: Both types share `IID_IDropTarget` and identical vtable layout.
        unsafe { IDropTarget::from_raw(self.into_raw()) }
    }
}

fn hdrop_format() -> FORMATETC {
    FORMATETC {
        cfFormat: CF_HDROP,
        ptd: null_mut(),
        dwAspect: DVASPECT_CONTENT.0,
        lindex: -1,
        tymed: TYMED_HGLOBAL.0 as u32,
    }
}

unsafe fn borrow_data_object<R>(raw: *mut c_void, f: impl FnOnce(&IDataObject) -> R) -> Option<R> {
    if raw.is_null() {
        return None;
    }
    // SAFETY: Caller provides a live borrowed `IDataObject` pointer for the
    // duration of the COM callback; `ManuallyDrop` prevents releasing the
    // caller's reference.
    let borrowed = ManuallyDrop::new(unsafe { IDataObject::from_raw(raw) });
    Some(f(&borrowed))
}

fn offers_files(data: &IDataObject) -> bool {
    let format = hdrop_format();
    // SAFETY: `data` is a live COM object provided by OLE on this UI thread.
    unsafe { data.QueryGetData(&format) }.is_ok()
}

fn extract_paths(data: &IDataObject) -> Option<Vec<PathBuf>> {
    let format = hdrop_format();
    let raw = data.as_raw();
    let mut medium = StgMedium {
        tymed: 0,
        handle: null_mut(),
        unk_for_release: null_mut(),
    };
    // SAFETY: `IDataObject` vtable slot 3 is `GetData(const FORMATETC*, STGMEDIUM*)`.
    let hr = unsafe {
        let vtbl = &*(*(raw as *const *const DataObjectVtbl));
        (vtbl.get_data)(raw, &format, &mut medium)
    };
    hr.ok().ok()?;
    let paths = if medium.tymed == TYMED_HGLOBAL.0 as u32 && !medium.handle.is_null() {
        crate::win32::paths_from_hdrop(medium.handle as HDROP)
    } else {
        Vec::new()
    };
    // SAFETY: Releases the storage medium obtained from `GetData`.
    unsafe { ReleaseStgMedium(&mut medium) };
    Some(paths)
}

fn read_effect(pdweffect: *mut DROPEFFECT) -> DROPEFFECT {
    if pdweffect.is_null() {
        DROPEFFECT_NONE
    } else {
        // SAFETY: OLE guarantees `pdweffect` points to a readable DROPEFFECT.
        unsafe { *pdweffect }
    }
}

fn set_effect(pdweffect: *mut DROPEFFECT, effect: DROPEFFECT) {
    if !pdweffect.is_null() {
        // SAFETY: OLE guarantees `pdweffect` points to a writable DROPEFFECT.
        unsafe { *pdweffect = effect };
    }
}

#[implement(DropTargetAbi)]
struct OleDropTarget {
    window: RawHwnd,
    has_files: Cell<bool>,
    highlighted: Rc<Cell<RawHwnd>>,
}

impl OleDropTarget {
    fn set_highlight(&self, next: RawHwnd) {
        let prev = self.highlighted.get();
        if prev != next {
            if !prev.is_null() {
                crate::theme::set_drop_target_active(prev, false);
            }
            if !next.is_null() {
                crate::theme::set_drop_target_active(next, true);
            }
            self.highlighted.set(next);
        }
    }

    fn clear_highlight(&self) {
        self.set_highlight(null_mut());
        crate::window::ole_drag_leave(self.window);
    }

    fn update_hover(&self, pt: POINTL, pdweffect: *mut DROPEFFECT) {
        if !self.has_files.get() {
            self.clear_highlight();
            set_effect(pdweffect, DROPEFFECT_NONE);
            return;
        }
        let mut client = POINT { x: pt.x, y: pt.y };
        // SAFETY: `self.window` is a live HWND on this UI thread.
        unsafe { ScreenToClient(self.window, &mut client) };
        let (target_hwnd, accepts) = crate::window::ole_drag_over(self.window, client);
        self.set_highlight(target_hwnd.unwrap_or(null_mut()));
        let allowed = read_effect(pdweffect);
        let effect = if accepts && (allowed.0 & DROPEFFECT_COPY.0) != 0 {
            DROPEFFECT_COPY
        } else {
            DROPEFFECT_NONE
        };
        set_effect(pdweffect, effect);
    }
}

impl DropTargetAbi_Impl for OleDropTarget_Impl {
    unsafe fn DragEnter(
        &self,
        pdataobj: *mut c_void,
        _grfkeystate: u32,
        pt: POINTL,
        pdweffect: *mut DROPEFFECT,
    ) -> HRESULT {
        // SAFETY: OLE supplies a valid borrowed IDataObject pointer for the call.
        let has_files = unsafe { borrow_data_object(pdataobj, offers_files) }.unwrap_or(false);
        self.has_files.set(has_files);
        self.update_hover(pt, pdweffect);
        S_OK
    }

    unsafe fn DragOver(
        &self,
        _grfkeystate: u32,
        pt: POINTL,
        pdweffect: *mut DROPEFFECT,
    ) -> HRESULT {
        self.update_hover(pt, pdweffect);
        S_OK
    }

    unsafe fn DragLeave(&self) -> HRESULT {
        self.has_files.set(false);
        self.clear_highlight();
        S_OK
    }

    unsafe fn Drop(
        &self,
        pdataobj: *mut c_void,
        _grfkeystate: u32,
        pt: POINTL,
        pdweffect: *mut DROPEFFECT,
    ) -> HRESULT {
        self.has_files.set(false);
        self.clear_highlight();
        // SAFETY: OLE supplies a valid borrowed IDataObject pointer for the call.
        let Some(paths) = unsafe { borrow_data_object(pdataobj, extract_paths) }.flatten() else {
            set_effect(pdweffect, DROPEFFECT_NONE);
            return S_OK;
        };
        let mut client = POINT { x: pt.x, y: pt.y };
        // SAFETY: `self.window` is a live HWND on this UI thread.
        unsafe { ScreenToClient(self.window, &mut client) };
        let allowed = read_effect(pdweffect);
        let delivered = crate::window::ole_drop_files(self.window, client, paths);
        let effect = if delivered && (allowed.0 & DROPEFFECT_COPY.0) != 0 {
            DROPEFFECT_COPY
        } else {
            DROPEFFECT_NONE
        };
        set_effect(pdweffect, effect);
        S_OK
    }
}

/// Active OLE `IDropTarget` registration for a top-level app window.
pub(crate) struct RegisteredDropTarget {
    window: RawHwnd,
    highlighted: Rc<Cell<RawHwnd>>,
}

impl RegisteredDropTarget {
    /// Register an OLE `IDropTarget` on `window`. Requires `OleInitialize` on
    /// the calling UI thread.
    pub(crate) fn register(window: RawHwnd) -> windows::core::Result<Self> {
        let highlighted = Rc::new(Cell::new(null_mut()));
        let abi: DropTargetAbi = OleDropTarget {
            window,
            has_files: Cell::new(false),
            highlighted: Rc::clone(&highlighted),
        }
        .into();
        let target = abi.into_drop_target();
        // SAFETY: `window` is a live HWND on this STA/OLE UI thread.
        unsafe { RegisterDragDrop(HWND(window), &target)? };
        Ok(Self {
            window,
            highlighted,
        })
    }
}

impl Drop for RegisteredDropTarget {
    fn drop(&mut self) {
        let prev = self.highlighted.replace(null_mut());
        if !prev.is_null() {
            crate::theme::set_drop_target_active(prev, false);
        }
        if !self.window.is_null() {
            crate::window::ole_drag_leave(self.window);
            // SAFETY: Matches the successful `RegisterDragDrop`; tolerates a closing HWND.
            let _ = unsafe { RevokeDragDrop(HWND(self.window)) };
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn drop_target_abi_matches_windows_iid() {
        assert_eq!(DropTargetAbi::IID, IDropTarget::IID);
    }

    #[test]
    fn register_and_revoke_drag_drop_on_ole_thread() {
        let _ole = crate::win32::com::Apartment::ole().expect("OleInitialize");
        crate::window::register_test_class();
        let window = crate::window::create_window("ole-drop").unwrap();
        let registered = RegisteredDropTarget::register(window.0).expect("RegisterDragDrop");
        drop(registered);
        // Re-registering succeeds, proving RevokeDragDrop cleaned up on drop.
        let again = RegisteredDropTarget::register(window.0).expect("re-register after revoke");
        drop(again);
    }
}
