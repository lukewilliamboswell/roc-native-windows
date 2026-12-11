//! Grant-gated serial and HID sessions. A job owns the session exclusively
//! and its pending I/O lives on the process heap while the job is parked.

pub(crate) mod fixture;
mod native;
mod watch;
use super::{
    handles, preempt,
    reactor::{self, IoOp, IoTarget, OpCell, Waiter},
    workers,
};
use crate::abi::{RocBox, RocList, try_box_worker_handle};
use crate::wire::{Reader, put_str};
use host_handles::slot::{Destroy, KindSpec, Sharing};
use host_handles::table::KindTable;
use host_handles::token::{Kind, Token};
use host_policy::{
    context::Effect,
    grants::{Feature, Grant},
};
use host_reactor::wait::{AttemptKey, WaitToken, WakeCause};
use std::fs::File;
use std::os::windows::io::AsRawHandle;
use std::ptr::{null, null_mut};
use std::sync::{
    Arc, LazyLock, Mutex, OnceLock,
    atomic::{AtomicBool, Ordering},
};
use std::time::{Duration, Instant};
pub(super) use watch::{Watches, failed};
use windows_sys::Win32::{
    Foundation::*,
    Storage::FileSystem::{ReadFile, WriteFile},
    System::IO::{CancelIoEx, DeviceIoControl},
};

pub(super) const SERIAL_WATCH: u16 = 320;
pub(super) const HID_WATCH: u16 = 321;
const LIMIT: usize = 1 << 20;
const CLOSED: u8 = 48;
const INVALID: u8 = 220;
const DISCONNECTED: u8 = 221;
const TIMEOUT: u8 = 222;
const BUSY: u8 = 223;
const TOO_LARGE: u8 = 224;
const UNAVAILABLE: u8 = 225;
const WRONG_SIZE: u8 = 226;
const DENIED: u8 = 253;
const WRONG_CONTEXT: u8 = 254;
type Result<T> = std::result::Result<T, u8>;

fn error(code: u32) -> u8 {
    match code {
        ERROR_DEVICE_NOT_CONNECTED
        | ERROR_INVALID_HANDLE
        | ERROR_GEN_FAILURE
        | ERROR_FILE_NOT_FOUND
        | ERROR_BAD_COMMAND
        | ERROR_OPERATION_ABORTED
        | ERROR_NOT_READY => DISCONNECTED,
        ERROR_TIMEOUT | ERROR_SEM_TIMEOUT => TIMEOUT,
        ERROR_ACCESS_DENIED | ERROR_SHARING_VIOLATION => BUSY,
        ERROR_INVALID_PARAMETER => INVALID,
        _ => UNAVAILABLE,
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord)]
pub(crate) enum Class {
    Serial,
    Hid,
}
use Class::*;

impl Class {
    fn feature(self) -> Feature {
        match self {
            Serial => Feature::Serial,
            Hid => Feature::Hid,
        }
    }
    fn driver(self) -> Result<&'static Driver> {
        if !crate::grants::sealed().is_some_and(|g| g.has(self.feature())) {
            return Err(DENIED);
        }
        match self {
            Serial => SERIAL.get(),
            Hid => HID.get(),
        }
        .ok_or(DENIED)
    }
    fn table(self) -> &'static KindTable<Slot> {
        match self {
            Serial => &SERIAL_TABLE,
            Hid => &HID_TABLE,
        }
    }
}

#[derive(Debug, Clone, Default)]
struct Descriptor {
    path: String,
    name: String,
    maker: String,
    vendor: Option<u16>,
    product: Option<u16>,
    page: u16,
    usage: u16,
}

impl Descriptor {
    fn allowed(&self, class: Class) -> bool {
        let Some(grants) = crate::grants::sealed() else {
            return false;
        };
        match class {
            Serial => grants.serial().allows(&self.path),
            Hid => self
                .vendor
                .zip(self.product)
                .is_some_and(|(vendor, product)| grants.hid().allows(vendor, product, self.page)),
        }
    }
    fn encode(&self, out: &mut Vec<u8>) {
        put_str(out, &self.path);
        put_str(out, &self.name);
        put_str(out, &self.maker);
        out.extend(self.vendor.map_or(u32::MAX, u32::from).to_le_bytes());
        out.extend(self.product.map_or(u32::MAX, u32::from).to_le_bytes());
        out.extend(u32::from(self.page).to_le_bytes());
        out.extend(u32::from(self.usage).to_le_bytes());
    }
}

struct Driver {
    list: fn() -> Result<Vec<Descriptor>>,
    open: fn(&str, &[u8]) -> Result<Port>,
    control: fn(&Port, u8, &[u8]) -> Result<Vec<u8>>,
    subscribe: fn(HWND) -> Result<watch::Listener>,
}

static SERIAL: OnceLock<Driver> = OnceLock::new();
static HID: OnceLock<Driver> = OnceLock::new();
static SERIAL_TABLE: LazyLock<Arc<KindTable<Slot>>> = LazyLock::new(|| table(82));
static HID_TABLE: LazyLock<Arc<KindTable<Slot>>> = LazyLock::new(|| table(83));

fn table(kind: u8) -> Arc<KindTable<Slot>> {
    let table = Arc::new(KindTable::new(
        KindSpec {
            kind: Kind(kind),
            global_cap: 256,
            per_owner_cap: 32,
            sharing: Sharing::Exclusive,
            resource_byte_cap: 0,
        },
        handles::memory(),
    ));
    handles::heap().register(table.clone());
    table
}

#[unsafe(no_mangle)]
extern "C" fn roc_windows_register_serial(bytes: RocList) -> u8 {
    let grant = Grant::Serial(bytes.bytes().to_vec());
    unsafe { bytes.release_bytes() };
    crate::grants::register_with(Feature::Serial, grant, || {
        LazyLock::force(&SERIAL_TABLE);
        let _ = SERIAL.set(native::serial_driver());
    })
}

#[unsafe(no_mangle)]
extern "C" fn roc_windows_register_hid(bytes: RocList) -> u8 {
    let grant = Grant::Hid(bytes.bytes().to_vec());
    unsafe { bytes.release_bytes() };
    crate::grants::register_with(Feature::Hid, grant, || {
        LazyLock::force(&HID_TABLE);
        let _ = HID.set(native::hid_driver());
    })
}

struct Slot {
    boxed: AtomicBool,
    session: Arc<Mutex<Option<Session>>>,
}
impl Destroy for Slot {
    fn destroy(self: Box<Self>) {
        drop(self);
    }
}

enum Session {
    Native(Port),
    Fixture(fixture::Session),
}

struct Port {
    io: Arc<Io>,
    timeout: u32,
    feature: Option<Arc<File>>,
    // The Windows HID lengths include the leading report ID.
    sizes: Option<[usize; 3]>,
}

impl Drop for Port {
    fn drop(&mut self) {
        self.io.cancel();
    }
}

struct Io {
    file: File,
    cell: OpCell,
    bytes: Mutex<Vec<u8>>,
}
impl IoTarget for Io {
    fn completed(self: Arc<Self>, mut op: Box<IoOp>, result: std::result::Result<usize, u32>) {
        if let Ok(count) = result
            && op.tag == 2
        {
            op.buffer.truncate(count);
            *self.bytes.lock().unwrap() = std::mem::take(&mut op.buffer);
        }
        self.cell.complete(result);
    }
}

impl Io {
    fn new(file: File) -> Result<Arc<Self>> {
        reactor::reactor()
            .associate(file.as_raw_handle())
            .map_err(error)?;
        Ok(Arc::new(Self {
            file,
            cell: OpCell::default(),
            bytes: Mutex::default(),
        }))
    }
    fn cancel(&self) {
        // SAFETY: The operation keeps this file alive until its packet arrives.
        unsafe { CancelIoEx(self.file.as_raw_handle(), null()) };
    }
    fn start(self: &Arc<Self>, op: u32, buffer: Vec<u8>) -> Result<()> {
        let size = buffer.len() as u32;
        self.cell.reset();
        let ptr = IoOp::new(op, buffer, self.clone()).into_raw();
        // SAFETY: Both the OVERLAPPED and the buffer belong to the IoOp.
        // Even immediate success delivers a packet through IOCP.
        unsafe {
            let bytes = IoOp::buffer_of(ptr);
            let file = self.file.as_raw_handle();
            let ok = match op {
                2 => ReadFile(file, bytes, size, null_mut(), ptr),
                3 => WriteFile(file, bytes, size, null_mut(), ptr),
                ioctl => DeviceIoControl(file, ioctl, null(), 0, null_mut(), 0, null_mut(), ptr),
            };
            if ok == 0 {
                let code = GetLastError();
                if code != ERROR_IO_PENDING {
                    drop(IoOp::from_raw(ptr));
                    return Err(error(code));
                }
            }
        }
        Ok(())
    }
}

#[derive(Clone, Copy)]
struct Device {
    class: Class,
    token: u64,
}

impl Device {
    fn access(self) -> Result<Arc<Mutex<Option<Session>>>> {
        self.class
            .table()
            .with(
                Token(self.token),
                &|owner| workers::job_may_use(self.token, owner),
                |slot| Arc::clone(&slot.session),
            )
            .map_err(|_| CLOSED)
    }
    fn io(self) -> Result<Arc<Io>> {
        match &*self.access()?.lock().unwrap() {
            Some(Session::Native(port)) => Ok(Arc::clone(&port.io)),
            _ => Err(CLOSED),
        }
    }

    fn park(self, deadline: Option<Instant>) -> Result<WakeCause> {
        let io = self.io()?;
        let registration = preempt::wait_register().map_err(|_| WRONG_CONTEXT)?;
        let seq = registration.seq;
        let wait = WaitToken {
            attempt: AttemptKey(registration.attempt_key),
            seq,
        };
        if let Some(at) = deadline {
            reactor::reactor().add_deadline(
                wait,
                reactor::deadline_at(at),
                registration.job_id,
                Arc::clone(&registration.latch),
                Arc::clone(&registration.sink),
            );
        }
        io.cell.wait_with(Waiter::of(registration));
        drop(io);
        let cause = preempt::wait_park(seq);
        if deadline.is_some() {
            reactor::cancel(wait);
        }
        Ok(cause)
    }

    fn wait(self, deadline: Instant) -> Result<usize> {
        if self.park(Some(deadline))? != WakeCause::Ready && self.io()?.cell.done().is_none() {
            self.io()?.cancel();
            // Drain the cancelled packet before the next use of the cell.
            while self.io()?.cell.done().is_none() {
                self.park(None)?;
            }
            if self.io()?.cell.done() == Some(Err(ERROR_OPERATION_ABORTED)) {
                return Err(TIMEOUT);
            }
        }
        self.io()?.cell.done().ok_or(UNAVAILABLE)?.map_err(error)
    }
    fn lines(self, data: &[u8], timeout: u32) -> Result<Vec<u8>> {
        use windows_sys::Win32::Devices::SerialCommunication::*;
        // The COM handle belongs to IOCP, so use a reactor-owned OVERLAPPED
        // even for control requests that have no payload.
        let deadline = Instant::now() + Duration::from_millis(u64::from(timeout));
        for (value, on, off) in [
            (data[0], IOCTL_SERIAL_SET_DTR, IOCTL_SERIAL_CLR_DTR),
            (data[1], IOCTL_SERIAL_SET_RTS, IOCTL_SERIAL_CLR_RTS),
        ] {
            let ioctl = match value {
                0 => continue,
                1 => on,
                2 => off,
                _ => return Err(INVALID),
            };
            self.io()?.start(ioctl, vec![])?;
            self.wait(deadline)?;
        }
        Ok(vec![])
    }

    fn transfer(self, op: u8, bytes: &[u8], size: usize, timeout: u32) -> Result<Vec<u8>> {
        let deadline = Instant::now() + Duration::from_millis(u64::from(timeout));
        let mut offset = 0;
        loop {
            self.io()?.start(
                u32::from(op),
                if op == 2 {
                    vec![0; size]
                } else {
                    bytes[offset..].to_vec()
                },
            )?;
            let count = self.wait(deadline)?;
            let io = self.io()?;
            if count == 0 {
                return Err(TIMEOUT);
            }
            if op == 2 {
                return Ok(std::mem::take(&mut *io.bytes.lock().unwrap()));
            }
            offset += count;
            if offset == bytes.len() {
                return Ok(vec![]);
            }
            if self.class == Hid {
                return Err(WRONG_SIZE);
            }
        }
    }

    fn validate(self, op: u8, data: &[u8]) -> Result<()> {
        match (self.class, op, data) {
            (_, 4, []) | (Serial, 6, []) | (Hid, 2, []) | (Hid, 5, [_]) => Ok(()),
            (Serial, 5, [0..=2, 0..=2]) => Ok(()),
            (Serial, 2, bytes) => {
                match u32::from_le_bytes(bytes.try_into().map_err(|_| INVALID)?) {
                    0 => Err(INVALID),
                    n if n as usize > LIMIT => Err(TOO_LARGE),
                    _ => Ok(()),
                }
            }
            (_, 3, _) | (Hid, 6, _) if data.len() > LIMIT => Err(TOO_LARGE),
            (Hid, 3 | 6, []) => Err(WRONG_SIZE),
            (_, 3, [_, ..]) | (Hid, 6, [_, ..]) => Ok(()),
            _ => Err(INVALID),
        }
    }
    fn operate(self, op: u8, data: &[u8], driver: &Driver) -> Result<Vec<u8>> {
        self.validate(op, data)?;
        let (size, timeout) = {
            let shared = self.access()?;
            let mut session = shared.lock().unwrap();
            if op == 4 {
                session.take();
                return Ok(vec![]);
            }
            let open = session.as_mut().ok_or(CLOSED)?;
            let Session::Native(port) = open else {
                let Session::Fixture(script) = open else {
                    unreachable!()
                };
                return script.run(op, data);
            };
            if self.class == Serial && op == 5 {
                let timeout = port.timeout;
                drop(session);
                drop(shared);
                return self.lines(data, timeout);
            }
            if op == 5 || op == 6 {
                let io = Arc::clone(&port.io);
                return preempt::interruptible(
                    {
                        let feature = port.feature.clone();
                        move || {
                            if let Some(file) = &feature {
                                unsafe { CancelIoEx(file.as_raw_handle(), null()) };
                            } else {
                                io.cancel()
                            }
                        }
                    },
                    || (driver.control)(port, op, data),
                );
            }
            let size = match (op, port.sizes) {
                (2, None) => u32::from_le_bytes(data.try_into().map_err(|_| INVALID)?) as usize,
                (2, Some([input, ..])) => input,
                (3, Some([_, output, _])) if output != data.len() => return Err(WRONG_SIZE),
                (3, _) => data.len(),
                _ => return Err(INVALID),
            };
            if size == 0 {
                return Err(WRONG_SIZE);
            }
            (size, port.timeout)
        };
        // No owned allocations on the fiber stack when transfer parks.
        self.transfer(op, data, size, timeout)
    }
}

fn serve(class: Class, token: u64, request: &[u8]) -> Result<Vec<u8>> {
    crate::context::check(Effect::Device).map_err(|_| WRONG_CONTEXT)?;
    preempt::mark_active_run();
    let driver = class.driver()?;
    let (&op, bytes) = request.split_first().ok_or(INVALID)?;
    match op {
        0 if bytes.is_empty() => {
            let rows = match crate::spec::io::with(|io| io.devices.list(class)) {
                Some(rows) => rows,
                None => (driver.list)()?,
            };
            let mut answer = (rows.len() as u32).to_le_bytes().to_vec();
            for row in rows {
                row.encode(&mut answer);
                if answer.len() > LIMIT {
                    return Err(TOO_LARGE);
                }
            }
            Ok(answer)
        }
        1 => {
            let mut reader = Reader::new(bytes);
            let path = reader.string().map_err(|_| INVALID)?;
            if class == Serial {
                if !crate::grants::sealed().is_some_and(|g| g.serial().allows(path)) {
                    return Err(DENIED);
                }
                native::settings(reader.rest())?;
            } else if !reader.done() {
                return Err(INVALID);
            }
            let session = match crate::spec::io::with(|io| io.devices.open(class, path)) {
                Some(script) => Session::Fixture(script?),
                None => Session::Native((driver.open)(path, reader.rest())?),
            };
            let slot = Slot {
                boxed: AtomicBool::new(false),
                session: Arc::new(Mutex::new(Some(session))),
            };
            let token = workers::mint_for_job(class.table(), slot).map_err(|_| BUSY)?;
            Ok(token.0.to_le_bytes().to_vec())
        }
        2..=6 => {
            let device = Device { class, token };
            let result = device.operate(op, bytes, driver);
            if matches!(result, Err(DISCONNECTED))
                && let Ok(session) = device.access()
            {
                session.lock().unwrap().take();
            }
            result
        }
        _ => Err(INVALID),
    }
}

fn effect(class: Class, token: u64, request: RocList) -> RocList {
    workers::job_effect(|| {
        let response = serve(class, token, request.bytes());
        // SAFETY: Roc transferred one reference to the byte list.
        unsafe { request.release_bytes() };
        let (status, bytes) = match response {
            Ok(bytes) => (0, bytes),
            Err(code) => (code, Vec::new()),
        };
        let len = bytes.len() + 1;
        workers::with_job_run(|run| run.pending_answer = bytes);
        preempt::gate_reserve(workers::reserve_bytes_for_list(len));
        let bytes = workers::with_job_run(|run| std::mem::take(&mut run.pending_answer));
        RocList::try_owned_filled(len, |out| {
            out[0] = status;
            out[1..].copy_from_slice(&bytes);
            true
        })
        .unwrap_or_else(|| {
            preempt::set_pending_fate(preempt::StopCause::OutOfMemory);
            RocList::EMPTY
        })
    })
}

#[unsafe(no_mangle)]
extern "C" fn roc_serial_run(token: u64, request: RocList) -> RocList {
    effect(Serial, token, request)
}

#[unsafe(no_mangle)]
extern "C" fn roc_hid_run(token: u64, request: RocList) -> RocList {
    effect(Hid, token, request)
}

#[unsafe(no_mangle)]
extern "C" fn roc_device_box(token: u64) -> RocBox {
    workers::job_effect(|| {
        let class = match Token(token).kind() {
            Kind(82) => Some(Serial),
            Kind(83) => Some(Hid),
            _ => None,
        };
        if crate::context::check(Effect::Device).is_ok()
            && let Some(class) = class
            && class.driver().is_ok()
            && class
                .table()
                .with(Token(token), &workers::job_owns, |slot| {
                    !slot.boxed.swap(true, Ordering::Relaxed)
                })
                .unwrap_or(false)
        {
            return handles::slot_box(Token(token));
        }
        preempt::gate_reserve(workers::reserve_bytes_for_handles(1));
        try_box_worker_handle(0).unwrap_or_else(|| {
            preempt::set_pending_fate(preempt::StopCause::OutOfMemory);
            std::ptr::null_mut()
        })
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn overlapped_reads_writes_and_cancel_complete_through_the_reactor() {
        use std::io::{Read, Write};
        use std::os::windows::io::FromRawHandle;
        use windows_sys::Win32::{Storage::FileSystem::*, System::Pipes::*};

        let name = format!(r"\\.\pipe\roc-device-test-{}", std::process::id());
        let wide: Vec<u16> = name.encode_utf16().chain([0]).collect();
        // SAFETY: The local pipe is unique to this process. The File takes
        // ownership of its server handle and the test opens the other end.
        let server = unsafe {
            let handle = CreateNamedPipeW(
                wide.as_ptr(),
                PIPE_ACCESS_DUPLEX | FILE_FLAG_OVERLAPPED | FILE_FLAG_FIRST_PIPE_INSTANCE,
                PIPE_TYPE_BYTE | PIPE_REJECT_REMOTE_CLIENTS,
                1,
                4096,
                4096,
                0,
                null(),
            );
            assert_ne!(handle, INVALID_HANDLE_VALUE);
            File::from_raw_handle(handle)
        };
        let mut client = File::options().read(true).write(true).open(name).unwrap();
        let io = Io::new(server).unwrap();
        let completed = || {
            let until = Instant::now() + Duration::from_secs(10);
            loop {
                if let Some(done) = io.cell.done() {
                    return done;
                }
                assert!(Instant::now() < until, "completion never arrived");
                std::thread::sleep(Duration::from_millis(1));
            }
        };
        io.start(2, vec![0; 64]).unwrap();
        assert_eq!(io.cell.done(), None);
        client.write_all(b"abc").unwrap();
        assert_eq!(completed(), Ok(3));
        assert_eq!(&*io.bytes.lock().unwrap(), b"abc");
        io.start(3, b"hi".to_vec()).unwrap();
        assert_eq!(completed(), Ok(2));
        let mut output = [0; 2];
        client.read_exact(&mut output).unwrap();
        assert_eq!(&output, b"hi");
        io.start(2, vec![0; 64]).unwrap();
        io.cancel();
        assert_eq!(completed(), Err(ERROR_OPERATION_ABORTED));
    }

    #[test]
    fn worker_context_is_required_before_querying_a_driver() {
        assert_eq!(serve(Serial, 0, &[0]), Err(WRONG_CONTEXT));
        assert_eq!(serve(Hid, 0, &[0]), Err(WRONG_CONTEXT));
    }
    #[test]
    fn simulated_and_native_operations_share_validation() {
        let serial = Device {
            class: Serial,
            token: 0,
        };
        let hid = Device {
            class: Hid,
            token: 0,
        };
        assert_eq!(serial.validate(2, &0_u32.to_le_bytes()), Err(INVALID));
        assert_eq!(serial.validate(2, &u32::MAX.to_le_bytes()), Err(TOO_LARGE));
        assert_eq!(serial.validate(5, &[0, 3]), Err(INVALID));
        assert_eq!(hid.validate(6, &[]), Err(WRONG_SIZE));
        assert_eq!(hid.validate(5, &[1, 2]), Err(INVALID));
    }
}
