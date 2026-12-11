//! Windows endpoints. The registration for each class supplies its own
//! entry points. SetupAPI and HID exports come only from System32.

use super::*;
use std::ffi::c_void;
use std::os::windows::io::FromRawHandle;
use windows_sys::Win32::{
    Devices::{Communication::*, DeviceAndDriverInstallation::*, HumanInterfaceDevice::*},
    Storage::FileSystem::*,
    System::{LibraryLoader::*, Registry::*},
};
use windows_sys::core::{GUID, w};

const COM: GUID = GUID::from_u128(0x86e0d1e0_8089_11d0_9ce4_08003e301f73);

macro_rules! exports {
    ($name:ident, $dll:literal, {$( $field:ident: $symbol:ident($($arg:ty),*) -> $ret:ty ),* $(,)?}) => {
        struct $name { $($field: unsafe extern "system" fn($($arg),*) -> $ret),* }
        impl $name {
            fn load() -> Result<&'static Self> {
                static API: OnceLock<Option<$name>> = OnceLock::new();
                API.get_or_init(|| {
                    // SAFETY: One process-lifetime reference, and the exact
                    // Win32 prototypes for the exports listed below.
                    unsafe {
                        let module = LoadLibraryExW(w!($dll),null_mut(),LOAD_LIBRARY_SEARCH_SYSTEM32);
                        if module.is_null() {return None}
                        Some(Self { $($field: std::mem::transmute::<unsafe extern "system" fn() -> isize, unsafe extern "system" fn($($arg),*) -> $ret>(
                            GetProcAddress(module,concat!(stringify!($symbol),"\0").as_ptr())?
                        )),* })
                    }
                }).as_ref().ok_or(UNAVAILABLE)
            }
        }
    };
}

exports!(Setup, "setupapi.dll", {
    devices: SetupDiGetClassDevsW(*const GUID,*const u16, HWND, u32) -> HDEVINFO,
    next: SetupDiEnumDeviceInterfaces(HDEVINFO,*const SP_DEVINFO_DATA,*const GUID,u32,*mut SP_DEVICE_INTERFACE_DATA) -> i32,
    detail: SetupDiGetDeviceInterfaceDetailW(HDEVINFO,*const SP_DEVICE_INTERFACE_DATA,*mut SP_DEVICE_INTERFACE_DETAIL_DATA_W,u32,*mut u32,*mut SP_DEVINFO_DATA) -> i32,
    close: SetupDiDestroyDeviceInfoList(HDEVINFO) -> i32,
    property: SetupDiGetDeviceRegistryPropertyW(HDEVINFO,*const SP_DEVINFO_DATA,u32,*mut u32,*mut u8,u32,*mut u32) -> i32,
    key: SetupDiOpenDevRegKey(HDEVINFO,*const SP_DEVINFO_DATA,u32,u32,u32,u32) -> HKEY,
});

exports!(HidApi, "hid.dll", {
    attributes: HidD_GetAttributes(HANDLE,*mut HIDD_ATTRIBUTES) -> bool,
    preparsed: HidD_GetPreparsedData(HANDLE,*mut PHIDP_PREPARSED_DATA) -> bool,
    free: HidD_FreePreparsedData(PHIDP_PREPARSED_DATA) -> bool,
    caps: HidP_GetCaps(PHIDP_PREPARSED_DATA,*mut HIDP_CAPS) -> i32,
    product: HidD_GetProductString(HANDLE,*mut c_void,u32) -> bool,
    maker: HidD_GetManufacturerString(HANDLE,*mut c_void,u32) -> bool,
    get: HidD_GetFeature(HANDLE,*mut c_void,u32) -> bool,
    set: HidD_SetFeature(HANDLE,*const c_void,u32) -> bool,
});

pub(super) fn serial_driver() -> Driver {
    Driver {
        list: || enumerate(&COM, serial_descriptor),
        open: serial_open,
        control: serial_control,
        subscribe: |hwnd| watch::Listener::new(hwnd, COM),
    }
}

pub(super) fn hid_driver() -> Driver {
    Driver {
        list: hid_list,
        open: hid_open,
        control: hid_control,
        subscribe: |hwnd| watch::Listener::new(hwnd, GUID_DEVINTERFACE_HID),
    }
}

fn wide_text(s: &[u16]) -> String {
    String::from_utf16_lossy(s.split(|&c| c == 0).next().unwrap_or_default())
}

fn enumerate(
    guid: &GUID,
    describe: fn(&Setup, HDEVINFO, &SP_DEVINFO_DATA, String) -> Option<Descriptor>,
) -> Result<Vec<Descriptor>> {
    let api = Setup::load()?;
    let mut rows = vec![];
    // SAFETY: Fixed-size SetupAPI records carry their sizes. The variable
    // path buffer is u32-aligned and bounded to 32,768 UTF-16 units.
    unsafe {
        let list = (api.devices)(
            guid,
            null(),
            null_mut(),
            DIGCF_PRESENT | DIGCF_DEVICEINTERFACE,
        );
        if list == -1 {
            return Err(error(GetLastError()));
        }
        let mut details = vec![0_u32; 16_385];
        for index in 0..4096 {
            let mut iface = SP_DEVICE_INTERFACE_DATA {
                cbSize: size_of::<SP_DEVICE_INTERFACE_DATA>() as u32,
                ..Default::default()
            };
            if (api.next)(list, null(), guid, index, &mut iface) == 0 {
                break;
            }
            let mut device = SP_DEVINFO_DATA {
                cbSize: size_of::<SP_DEVINFO_DATA>() as u32,
                ..Default::default()
            };
            let detail = details
                .as_mut_ptr()
                .cast::<SP_DEVICE_INTERFACE_DETAIL_DATA_W>();
            (*detail).cbSize = size_of::<SP_DEVICE_INTERFACE_DETAIL_DATA_W>() as u32;
            if (api.detail)(
                list,
                &iface,
                detail,
                (details.len() * 4) as u32,
                null_mut(),
                &mut device,
            ) == 0
            {
                continue;
            }
            let path = wide_text(std::slice::from_raw_parts(
                details.as_ptr().add(1).cast(),
                32768,
            ));
            if let Some(row) = describe(api, list, &device, path) {
                rows.push(row);
            }
        }
        (api.close)(list);
    }
    rows.sort_by(|a, b| a.path.cmp(&b.path));
    rows.dedup_by(|a, b| a.path == b.path);
    Ok(rows)
}

fn serial_descriptor(
    api: &Setup,
    list: HDEVINFO,
    device: &SP_DEVINFO_DATA,
    _path: String,
) -> Option<Descriptor> {
    let property = |key| {
        let mut wide = [0u16; 1024];
        if unsafe {
            (api.property)(
                list,
                device,
                key,
                null_mut(),
                wide.as_mut_ptr().cast(),
                size_of_val(&wide) as u32,
                null_mut(),
            )
        } == 0
        {
            return String::new();
        }
        wide_text(&wide)
    };
    let mut name = [0u16; 32];
    unsafe {
        let key = (api.key)(
            list,
            device,
            DICS_FLAG_GLOBAL,
            0,
            DIREG_DEV,
            KEY_QUERY_VALUE,
        );
        if key == INVALID_HANDLE_VALUE {
            return None;
        }
        let mut len = size_of_val(&name) as u32;
        let status = RegGetValueW(
            key,
            null(),
            w!("PortName"),
            RRF_RT_REG_SZ,
            null_mut(),
            name.as_mut_ptr().cast(),
            &mut len,
        );
        RegCloseKey(key);
        if status != 0 {
            return None;
        }
    }
    let hw = property(SPDRP_HARDWAREID).to_ascii_uppercase();
    let part = |tag: &str| u16::from_str_radix(hw.split_once(tag)?.1.get(..4)?, 16).ok();
    let row = Descriptor {
        path: wide_text(&name).to_ascii_uppercase(),
        name: property(SPDRP_FRIENDLYNAME),
        maker: property(SPDRP_MFG),
        vendor: part("VID_"),
        product: part("PID_"),
        ..Descriptor::default()
    };
    row.allowed(Serial).then_some(row)
}

fn file(path: &str, access: u32, share: u32, flags: u32) -> Result<File> {
    let name: Vec<u16> = path.encode_utf16().chain([0]).collect();
    // SAFETY: Only canonical COM names or current SetupAPI paths reach here.
    unsafe {
        let raw = CreateFileW(
            name.as_ptr(),
            access,
            share,
            null(),
            OPEN_EXISTING,
            flags,
            null_mut(),
        );
        if raw == INVALID_HANDLE_VALUE {
            return Err(error(GetLastError()));
        }
        Ok(File::from_raw_handle(raw))
    }
}

pub(super) fn settings(bytes: &[u8]) -> Result<(DCB, u32)> {
    let mut r = Reader::new(bytes);
    let baud = r.u32().map_err(|_| INVALID)?;
    let timeout = r.u32().map_err(|_| INVALID)?;
    let &[bits, parity, stops, flow] = r.rest() else {
        return Err(INVALID);
    };
    if baud == 0
        || !(1..=600_000).contains(&timeout)
        || !(5..=8).contains(&bits)
        || parity > 2
        || stops > 2
        || flow > 2
        || (stops == 1 && bits != 5)
        || (stops == 2 && bits == 5)
    {
        return Err(INVALID);
    }
    // fBinary, optional fParity, fDtrControl=ENABLE. RTS can be set
    // manually unless the driver owns it for CTS handshaking.
    let mut flags = 1 | (u32::from(parity != 0) << 1) | (1 << 4);
    flags |= if flow == 1 {
        (1 << 2) | (2 << 12)
    } else {
        1 << 12
    };
    if flow == 2 {
        flags |= (1 << 8) | (1 << 9)
    }
    Ok((
        DCB {
            DCBlength: size_of::<DCB>() as u32,
            BaudRate: baud,
            _bitfield: flags,
            ByteSize: bits,
            Parity: parity,
            StopBits: stops,
            XonChar: 17,
            XoffChar: 19,
            XonLim: 128,
            XoffLim: 128,
            ..Default::default()
        },
        timeout,
    ))
}

fn serial_open(path: &str, bytes: &[u8]) -> Result<Port> {
    let (dcb, timeout) = settings(bytes)?;
    if !host_policy::devices::Serial::valid(path) {
        return Err(DENIED);
    }
    let file = file(
        &format!(r"\\.\{path}"),
        GENERIC_READ | GENERIC_WRITE,
        0,
        FILE_FLAG_OVERLAPPED,
    )?;
    let timeouts = COMMTIMEOUTS {
        ReadIntervalTimeout: u32::MAX,
        ReadTotalTimeoutMultiplier: u32::MAX,
        ReadTotalTimeoutConstant: timeout,
        WriteTotalTimeoutConstant: timeout,
        ..Default::default()
    };
    unsafe {
        if SetCommState(file.as_raw_handle(), &dcb) == 0
            || SetCommTimeouts(file.as_raw_handle(), &timeouts) == 0
        {
            return Err(error(GetLastError()));
        }
    }
    Ok(Port {
        io: Io::new(file)?,
        timeout,
        sizes: None,
        feature: None,
    })
}

fn serial_control(port: &Port, op: u8, bytes: &[u8]) -> Result<Vec<u8>> {
    let handle = port.io.file.as_raw_handle();
    if op == 6 && bytes.is_empty() {
        if unsafe { FlushFileBuffers(handle) } == 0 {
            return Err(error(unsafe { GetLastError() }));
        }
    } else if let [dtr, rts] = bytes {
        for (value, on, off) in [(dtr, SETDTR, CLRDTR), (rts, SETRTS, CLRRTS)] {
            let action = match value {
                0 => continue,
                1 => on,
                2 => off,
                _ => return Err(INVALID),
            };
            if unsafe { EscapeCommFunction(handle, action) } == 0 {
                return Err(error(unsafe { GetLastError() }));
            }
        }
    } else {
        return Err(INVALID);
    }
    Ok(vec![])
}

fn identify(file: &File, path: String) -> Result<(Descriptor, HIDP_CAPS)> {
    let api = HidApi::load()?;
    let handle = file.as_raw_handle();
    let mut attrs = HIDD_ATTRIBUTES {
        Size: size_of::<HIDD_ATTRIBUTES>() as u32,
        ..Default::default()
    };
    let mut caps = HIDP_CAPS::default();
    let mut data = 0;
    unsafe {
        if !(api.attributes)(handle, &mut attrs) || !(api.preparsed)(handle, &mut data) {
            return Err(DISCONNECTED);
        }
        let status = (api.caps)(data, &mut caps);
        (api.free)(data);
        if status != HIDP_STATUS_SUCCESS {
            return Err(UNAVAILABLE);
        }
    }
    let mut row = Descriptor {
        path,
        vendor: Some(attrs.VendorID),
        product: Some(attrs.ProductID),
        page: caps.UsagePage,
        usage: caps.Usage,
        ..Default::default()
    };
    if !row.allowed(Hid) {
        return Err(DENIED);
    }
    let text = |get: unsafe extern "system" fn(HANDLE, *mut c_void, u32) -> bool| {
        let mut buffer = [0u16; 256];
        if unsafe {
            get(
                handle,
                buffer.as_mut_ptr().cast(),
                size_of_val(&buffer) as u32,
            )
        } {
            wide_text(&buffer)
        } else {
            String::new()
        }
    };
    row.name = text(api.product);
    row.maker = text(api.maker);
    Ok((row, caps))
}

fn hid_list() -> Result<Vec<Descriptor>> {
    HidApi::load()?;
    enumerate(&GUID_DEVINTERFACE_HID, |_, _, _, path| {
        let file = file(&path, 0, FILE_SHARE_READ | FILE_SHARE_WRITE, 0).ok()?;
        identify(&file, path).ok().map(|(row, _)| row)
    })
}

fn hid_open(path: &str, _bytes: &[u8]) -> Result<Port> {
    // Never pass an app-provided path to CreateFile. After opening, check
    // the live handle too in case the collection was replaced meanwhile.
    let row = hid_list()?
        .into_iter()
        .find(|row| row.path == path)
        .ok_or(DENIED)?;
    let open = |flags| {
        file(
            &row.path,
            GENERIC_READ | GENERIC_WRITE,
            FILE_SHARE_READ | FILE_SHARE_WRITE,
            flags,
        )
    };
    let file = open(FILE_FLAG_OVERLAPPED)?;
    let (_, caps) = identify(&file, row.path.clone())?;
    // HidD uses its own operations. Keep them off our completion port,
    // whose packets must all carry a reactor-owned OVERLAPPED.
    let feature = if caps.FeatureReportByteLength > 0 {
        let control = open(0)?;
        let (_, current) = identify(&control, row.path)?;
        if current.FeatureReportByteLength != caps.FeatureReportByteLength {
            return Err(DISCONNECTED);
        }
        Some(Arc::new(control))
    } else {
        None
    };
    let sizes = [
        caps.InputReportByteLength,
        caps.OutputReportByteLength,
        caps.FeatureReportByteLength,
    ]
    .map(usize::from);
    Ok(Port {
        io: Io::new(file)?,
        timeout: 1000,
        sizes: Some(sizes),
        feature,
    })
}

fn hid_control(port: &Port, op: u8, bytes: &[u8]) -> Result<Vec<u8>> {
    let handle = port.feature.as_ref().ok_or(WRONG_SIZE)?.as_raw_handle();
    let [_, _, size] = port.sizes.ok_or(INVALID)?;
    if size == 0 {
        return Err(WRONG_SIZE);
    }
    let api = HidApi::load()?;
    let mut answer = vec![];
    let ok = unsafe {
        if op == 5 && bytes.len() == 1 {
            answer.resize(size, 0);
            answer[0] = bytes[0];
            (api.get)(handle, answer.as_mut_ptr().cast(), size as u32)
        } else if op == 6 && bytes.len() == size {
            (api.set)(handle, bytes.as_ptr().cast(), size as u32)
        } else {
            return Err(WRONG_SIZE);
        }
    };
    if !ok {
        return Err(error(unsafe { GetLastError() }));
    }
    Ok(answer)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn framing_checks_parity_flow_and_invalid_stop_combinations() {
        let mut bytes = 115200_u32.to_le_bytes().to_vec();
        bytes.extend(1000_u32.to_le_bytes());
        bytes.extend([8, 2, 0, 1]);
        let (dcb, timeout) = settings(&bytes).unwrap();
        assert_eq!(
            (
                dcb.BaudRate,
                dcb.ByteSize,
                dcb.Parity,
                dcb.StopBits,
                timeout
            ),
            (115200, 8, EVENPARITY, ONESTOPBIT, 1000)
        );
        assert_ne!(dcb._bitfield & (1 << 2), 0);
        bytes[10] = 1;
        assert!(settings(&bytes).is_err());
        bytes[8] = 5;
        assert!(settings(&bytes).is_ok());
    }

    #[test]
    fn system32_exports_resolve_without_opening_peripherals() {
        assert!(Setup::load().is_ok());
        assert!(HidApi::load().is_ok());
    }
}
