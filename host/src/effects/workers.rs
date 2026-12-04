use super::files::{self, Entry};
use super::{MAX_TIMEOUT, Result, put_string};
use crate::abi::{
    RocBox, RocList, box_worker_handle, roc_engine_ask, roc_engine_forget, roc_engine_prepare,
    roc_engine_work,
};
use crate::wire::Reader;
use std::cell::RefCell;
use std::collections::HashMap;
use std::io;
use std::sync::atomic::{AtomicBool, Ordering};
use windows_sys::Win32::Foundation::{
    ERROR_ACCESS_DENIED, ERROR_DISK_FULL, ERROR_HANDLE_DISK_FULL,
};

const MAX_HANDLES: usize = 64;
const CONTRACT: u8 = 1;
const RESOURCE_LIMIT: u8 = 2;

pub(super) struct Order {
    task: String,
    input: Vec<u8>,
    files: Vec<Entry>,
    prep: Option<(String, usize, usize)>,
    pub(super) timeout: u32,
    pub(super) finish_on_cancel: bool,
}

impl Order {
    pub(super) fn read(handles: &[u64], reader: &mut Reader<'_>) -> Result<Self> {
        let task = reader.string()?.to_owned();
        let len = reader.u32()? as usize;
        let input = reader.raw(len)?.to_vec();
        let count = reader.u32()? as usize;
        if count > MAX_HANDLES {
            return Err("too many worker file handles".into());
        }
        if count != handles.len() {
            return Err("worker file handle count mismatch".into());
        }
        let mut files = Vec::with_capacity(count);
        for &token in handles {
            let entry = files::resolve(token)?;
            let start = reader.u64()?;
            let len = reader.u64()?;
            if entry.folder.is_some() {
                return Err("worker file input is a folder capability".into());
            }
            if !start.checked_add(len).is_some_and(|end| end <= entry.size) {
                return Err("worker input range is outside its file".into());
            }
            files.push(entry);
        }
        let timeout = reader.u32()?.min(MAX_TIMEOUT);
        let policy = reader.u8()?;
        if !matches!(policy, 1 | 2) {
            return Err("invalid worker cancellation policy".into());
        }
        let prep = match reader.u8()? {
            0 => None,
            1 => {
                let name = reader.string()?.to_owned();
                let init_len = reader.u32()? as usize;
                let init_files = reader.u32()? as usize;
                if init_len > input.len() || init_files > files.len() {
                    return Err("invalid worker preparation arguments".into());
                }
                Some((name, init_len, init_files))
            }
            _ => return Err("invalid worker preparation flag".into()),
        };
        Ok(Self {
            task,
            input,
            files,
            prep,
            timeout,
            finish_on_cancel: policy == 2,
        })
    }

    /// The task's name, which identifies the worker function.
    pub(super) fn task(&self) -> &str {
        &self.task
    }

    pub(super) fn run(self, stop: &AtomicBool) -> super::Outcome {
        let mut output = Vec::new();
        let mut files = Vec::new();
        let result = self.call(stop, &mut output, &mut files);
        WORKER.with(|worker| worker.borrow_mut().clear());
        match result {
            Ok(()) => super::Outcome::Work { output, files },
            Err(reason) => {
                super::Outcome::Bytes(crate::wire::service_answer(true, 11, 0, &[reason]))
            }
        }
    }

    fn call(
        self,
        stop: &AtomicBool,
        output: &mut Vec<u8>,
        files: &mut Vec<Entry>,
    ) -> std::result::Result<(), u8> {
        let (input, inputs, prepared) = if let Some((name, len, count)) = &self.prep {
            let boxes = mint_inputs(&self.files[..*count])?;
            // The instance, its lists and any resulting state are used on this worker only.
            let held = unsafe { roc_engine_prepare(payload(name, &self.input[..*len]), boxes) };
            (&self.input[*len..], &self.files[*count..], Some(held))
        } else {
            (&self.input[..], &self.files[..], None)
        };
        let answer = match (mint_inputs(inputs), prepared) {
            (Ok(boxes), Some(held)) => unsafe {
                let answer = roc_engine_ask(held, payload(&self.task, input), boxes);
                roc_engine_forget(answer.held);
                answer.out
            },
            (Ok(boxes), None) => unsafe { roc_engine_work(payload(&self.task, input), boxes) },
            (Err(reason), held) => {
                if let Some(held) = held {
                    unsafe {
                        roc_engine_forget(held);
                    }
                }
                return Err(reason);
            }
        };
        let result = if stop.load(Ordering::Relaxed) {
            Err(6)
        } else {
            decode_answer(answer.bytes(), output, files)
        };
        unsafe {
            answer.release_bytes();
        }
        result
    }
}

fn payload(name: &str, input: &[u8]) -> RocList {
    let mut data = Vec::new();
    put_string(&mut data, name);
    data.extend(input);
    RocList::owned_bytes(&data)
}

fn decode_answer(
    bytes: &[u8],
    output: &mut Vec<u8>,
    files: &mut Vec<Entry>,
) -> std::result::Result<(), u8> {
    let mut reader = Reader::new(bytes);
    let count = reader.u32().map_err(|_| CONTRACT)?;
    if count as usize > MAX_HANDLES {
        return Err(RESOURCE_LIMIT);
    }
    for _ in 0..count {
        let token = reader.u64().map_err(|_| CONTRACT)?;
        files.push(entry(token).ok_or(CONTRACT)?);
    }
    output.extend(
        reader
            .raw(bytes.len() - 4 - 8 * count as usize)
            .map_err(|_| CONTRACT)?,
    );
    Ok(())
}

enum Resource {
    Empty,
    File(Entry),
    Builder {
        name: String,
        mime: String,
        data: Vec<u8>,
    },
}
thread_local! {
    static WORKER: RefCell<HashMap<u64, Resource>> = RefCell::new(HashMap::new());
}

fn mint_inputs(files: &[Entry]) -> std::result::Result<RocList, u8> {
    WORKER.with(|worker| {
        let mut worker = worker.borrow_mut();
        if worker.len() + files.len() > MAX_HANDLES {
            return Err(RESOURCE_LIMIT);
        }
        let mut tokens = Vec::with_capacity(files.len());
        for file in files {
            let token = files::next_token();
            worker.insert(token, Resource::File(file.clone()));
            tokens.push(token);
        }
        Ok(RocList::owned_worker_handles(&tokens))
    })
}

fn entry(token: u64) -> Option<Entry> {
    WORKER.with(|worker| match worker.borrow().get(&token) {
        Some(Resource::File(file)) => Some(file.clone()),
        _ => None,
    })
}

#[unsafe(no_mangle)]
extern "C" fn roc_task_size(token: u64) -> u64 {
    entry(token).map_or(0, |file| file.size)
}

#[unsafe(no_mangle)]
extern "C" fn roc_task_read(token: u64, start: u64, len: u64) -> RocList {
    let Some(file) = entry(token).filter(|file| file.check_range(start, len).is_ok()) else {
        return RocList::EMPTY;
    };
    RocList::owned_filled(len as usize, |out| file.read_range_into(start, out).is_ok())
}

#[unsafe(no_mangle)]
extern "C" fn roc_task_mint() -> RocBox {
    let token = files::next_token();
    WORKER.with(|worker| {
        let mut worker = worker.borrow_mut();
        if worker.len() < MAX_HANDLES {
            worker.insert(token, Resource::Empty);
        }
    });
    box_worker_handle(token)
}

const MAX_BUILDER_BYTES: usize = 64 << 20;

/// Why a builder effect did nothing. `open!`, `append!`, `append_file!`
/// and `finish!` answer an empty list when they did what was asked, and
/// otherwise the refusal's code byte followed by its payload, every number
/// little-endian (`Hosted.roc` documents the layout). Codes below 16 are
/// conditions a job handles; 16 and above are contract violations, which
/// the platform turns into a crash naming the call.
#[derive(Debug, PartialEq)]
enum Refusal {
    /// The builder would pass [`MAX_BUILDER_BYTES`]: it holds `size`
    /// bytes and the call would add `adding` more. Nothing was added.
    TooLarge { size: u64, adding: u64 },
    /// The source file could not be read: it changed or went away.
    Unreadable,
    /// The job already holds [`MAX_HANDLES`] handles.
    TooManyHandles,
    /// The finished file could not be written to temporary storage.
    Unwritable { problem: u8, code: u32 },
    /// `open!` on a handle that is already a builder or a file.
    NotFresh,
    /// The builder was finished.
    Finished,
    /// No builder of this job has the token: one from an earlier job.
    StaleBuilder,
    /// No file of this job has the token: one from an earlier job.
    StaleSource,
    /// The range does not lie within the source file.
    OutsideSource,
}

const TOO_LARGE: u8 = 1;
const UNREADABLE: u8 = 2;
const TOO_MANY_HANDLES: u8 = 3;
const UNWRITABLE: u8 = 4;
const NOT_FRESH: u8 = 16;
const FINISHED: u8 = 17;
const STALE_BUILDER: u8 = 18;
const STALE_SOURCE: u8 = 19;
const OUTSIDE_SOURCE: u8 = 20;

const DISK_FULL: u8 = 1;
const ACCESS_DENIED: u8 = 2;
const OTHER_PROBLEM: u8 = 3;

impl Refusal {
    fn encode(&self) -> Vec<u8> {
        let mut out = Vec::new();
        match *self {
            Self::TooLarge { size, adding } => {
                out.push(TOO_LARGE);
                out.extend((MAX_BUILDER_BYTES as u64).to_le_bytes());
                out.extend(size.to_le_bytes());
                out.extend(adding.to_le_bytes());
            }
            Self::Unreadable => out.push(UNREADABLE),
            Self::TooManyHandles => {
                out.push(TOO_MANY_HANDLES);
                out.extend((MAX_HANDLES as u64).to_le_bytes());
            }
            Self::Unwritable { problem, code } => {
                out.push(UNWRITABLE);
                out.push(problem);
                out.extend(code.to_le_bytes());
            }
            Self::NotFresh => out.push(NOT_FRESH),
            Self::Finished => out.push(FINISHED),
            Self::StaleBuilder => out.push(STALE_BUILDER),
            Self::StaleSource => out.push(STALE_SOURCE),
            Self::OutsideSource => out.push(OUTSIDE_SOURCE),
        }
        out
    }

    /// Classify a failure to write a finished builder out.
    fn unwritable(error: &io::Error) -> Self {
        let code = error.raw_os_error().map_or(0, |code| code as u32);
        let problem = if error.kind() == io::ErrorKind::StorageFull
            || code == ERROR_DISK_FULL
            || code == ERROR_HANDLE_DISK_FULL
        {
            DISK_FULL
        } else if error.kind() == io::ErrorKind::PermissionDenied || code == ERROR_ACCESS_DENIED {
            ACCESS_DENIED
        } else {
            OTHER_PROBLEM
        };
        Self::Unwritable { problem, code }
    }
}

/// The answer list for a builder effect: empty when it was done.
fn answer(result: std::result::Result<(), Refusal>) -> RocList {
    match result {
        Ok(()) => RocList::EMPTY,
        Err(refusal) => RocList::owned_bytes(&refusal.encode()),
    }
}

/// The refusal for a token that is not an open builder of this job.
fn not_a_builder(resource: Option<&Resource>) -> Refusal {
    match resource {
        // `finish!` turns the builder's own handle into its file.
        Some(Resource::File(_)) => Refusal::Finished,
        _ => Refusal::StaleBuilder,
    }
}

/// A source file of this job that holds `start..start + len`.
fn source(token: u64, start: u64, len: u64) -> std::result::Result<Entry, Refusal> {
    let file = entry(token).ok_or(Refusal::StaleSource)?;
    file.check_range(start, len)
        .map_err(|_| Refusal::OutsideSource)?;
    Ok(file)
}

#[unsafe(no_mangle)]
extern "C" fn roc_task_open(
    token: u64,
    name: RocList,
    mime: RocList,
    from: u64,
    start: u64,
    len: u64,
) -> RocList {
    let chosen_name = String::from_utf8_lossy(name.bytes()).into_owned();
    let chosen_mime = String::from_utf8_lossy(mime.bytes()).into_owned();
    unsafe {
        name.release_bytes();
        mime.release_bytes();
    }
    answer(open(token, chosen_name, chosen_mime, from, start, len))
}

fn open(
    token: u64,
    name: String,
    mime: String,
    from: u64,
    start: u64,
    len: u64,
) -> std::result::Result<(), Refusal> {
    // `mint!` leaves a handle out of the table when the job holds as many
    // as it may, and `open!` follows it directly.
    WORKER.with(|worker| match worker.borrow().get(&token) {
        Some(Resource::Empty) => Ok(()),
        Some(_) => Err(Refusal::NotFresh),
        None => Err(Refusal::TooManyHandles),
    })?;
    let data = if from == 0 {
        Vec::new()
    } else {
        // The starting range is copied into the builder, so it counts
        // against the builder bound like any append; refuse before reading.
        if len > MAX_BUILDER_BYTES as u64 {
            return Err(Refusal::TooLarge {
                size: 0,
                adding: len,
            });
        }
        source(from, start, len)?
            .read_range(start, len)
            .map_err(|_| Refusal::Unreadable)?
    };
    WORKER.with(|worker| {
        worker
            .borrow_mut()
            .insert(token, Resource::Builder { name, mime, data })
    });
    Ok(())
}

/// Make room for `extra` more bytes, or refuse when that would pass the
/// builder bound. Capacity still grows geometrically, so many small
/// appends stay linear, but never past the bound: a builder near it
/// cannot reserve up to twice the bound.
fn grow(data: &mut Vec<u8>, extra: u64) -> std::result::Result<(), Refusal> {
    let needed = usize::try_from(extra)
        .ok()
        .and_then(|extra| data.len().checked_add(extra))
        .filter(|&needed| needed <= MAX_BUILDER_BYTES)
        .ok_or(Refusal::TooLarge {
            size: data.len() as u64,
            adding: extra,
        })?;
    if needed > data.capacity() {
        let target = needed.max(data.capacity().saturating_mul(2).min(MAX_BUILDER_BYTES));
        data.reserve_exact(target - data.len());
    }
    Ok(())
}

fn append(token: u64, bytes: &[u8]) -> std::result::Result<(), Refusal> {
    WORKER.with(|worker| {
        let mut worker = worker.borrow_mut();
        let Some(Resource::Builder { data, .. }) = worker.get_mut(&token) else {
            return Err(not_a_builder(worker.get(&token)));
        };
        grow(data, bytes.len() as u64)?;
        data.extend(bytes);
        Ok(())
    })
}

#[unsafe(no_mangle)]
extern "C" fn roc_task_append(token: u64, bytes: RocList) -> RocList {
    let result = append(token, bytes.bytes());
    unsafe {
        bytes.release_bytes();
    }
    answer(result)
}

fn append_file(token: u64, file: u64, start: u64, len: u64) -> std::result::Result<(), Refusal> {
    let file = source(file, start, len);
    // Read straight onto the builder's tail rather than through a copy.
    WORKER.with(|worker| {
        let mut worker = worker.borrow_mut();
        let Some(Resource::Builder { data, .. }) = worker.get_mut(&token) else {
            return Err(not_a_builder(worker.get(&token)));
        };
        // The bound comes first, so a range past it is too large even when
        // it is also past what one read takes.
        grow(data, len)?;
        let file = file?;
        let at = data.len();
        data.resize(at + len as usize, 0);
        if file.read_range_into(start, &mut data[at..]).is_err() {
            data.truncate(at);
            return Err(Refusal::Unreadable);
        }
        Ok(())
    })
}

#[unsafe(no_mangle)]
extern "C" fn roc_task_append_file(token: u64, file: u64, start: u64, len: u64) -> RocList {
    answer(append_file(token, file, start, len))
}

/// Write the builder out and make its own handle the finished file, so
/// finishing never needs a handle the job may not have room for. A
/// builder whose file could not be written stays open.
fn finish(token: u64) -> std::result::Result<(), Refusal> {
    WORKER.with(|worker| {
        let mut worker = worker.borrow_mut();
        let Some(Resource::Builder { name, mime, data }) = worker.get(&token) else {
            return Err(not_a_builder(worker.get(&token)));
        };
        let file =
            Entry::temporary(name, mime, data).map_err(|error| Refusal::unwritable(&error))?;
        worker.insert(token, Resource::File(file));
        Ok(())
    })
}

#[unsafe(no_mangle)]
extern "C" fn roc_task_finish(token: u64) -> RocList {
    answer(finish(token))
}

#[cfg(test)]
mod tests {
    use super::*;

    fn hold(resource: Resource) -> u64 {
        let token = files::next_token();
        WORKER.with(|worker| worker.borrow_mut().insert(token, resource));
        token
    }

    #[test]
    fn worker_reads_fill_lists_and_builders_in_place() {
        let source = Entry::temporary("in.bin", "application/octet-stream", b"0123456789")
            .expect("temporary file");
        let file = hold(Resource::File(source));

        let read = roc_task_read(file, 2, 5);
        assert_eq!(read.bytes(), b"23456");
        // SAFETY: The host owns the only reference to the list it made.
        unsafe { read.release_bytes() };
        for (start, len) in [(8, 5), (u64::MAX, 2)] {
            assert!(roc_task_read(file, start, len).bytes().is_empty());
        }

        let builder = hold(Resource::Builder {
            name: "out.bin".into(),
            mime: "application/octet-stream".into(),
            data: b"ab".to_vec(),
        });
        assert!(roc_task_append_file(builder, file, 7, 3).bytes().is_empty());
        assert_eq!(
            append_file(builder, file, 9, 2),
            Err(Refusal::OutsideSource)
        );
        WORKER.with(|worker| match worker.borrow().get(&builder) {
            Some(Resource::Builder { data, .. }) => assert_eq!(data, b"ab789"),
            _ => panic!("the builder is gone"),
        });
        WORKER.with(|worker| worker.borrow_mut().clear());
    }

    /// Free a Box(U64) given its payload pointer.
    ///
    /// # Safety
    /// `payload` is a host-made handle box with one reference.
    unsafe fn free_box(payload: RocBox) {
        // SAFETY: The box's allocation starts one word before its payload.
        unsafe {
            crate::roc_platform_abi::roc_dealloc(payload.cast::<usize>().sub(1).cast(), 8);
        }
    }

    #[test]
    fn worker_handle_boxes_skip_the_global_handle_table() {
        use std::sync::mpsc;
        use std::time::Duration;

        // A worker must mint, use and free its handle boxes while the UI
        // thread (or another worker) holds the global handle table.
        let held = files::lock_handles();
        let (done, finished) = mpsc::channel();
        std::thread::spawn(move || {
            let source = Entry::temporary("in.bin", "application/octet-stream", b"abc")
                .expect("temporary file");
            let source_file = source.file_watch().expect("an OS file");
            let list = mint_inputs(std::slice::from_ref(&source)).expect("a free slot");
            drop(source);
            // SAFETY: The list holds one owned box, and Box(U64) lists
            // store their count and refcount in the two words before it.
            unsafe {
                let boxes = list.elements.cast::<RocBox>();
                free_box(boxes.read());
                crate::roc_platform_abi::roc_dealloc(boxes.cast::<usize>().sub(2).cast(), 8);
            }

            let builder = roc_task_mint();
            // SAFETY: A live handle box holding its token.
            let token = unsafe { builder.cast::<u64>().read() };
            let opened = roc_task_open(token, RocList::EMPTY, RocList::EMPTY, 0, 0, 0);
            assert!(opened.bytes().is_empty());
            assert!(
                roc_task_append(token, RocList::owned_bytes(b"xyz"))
                    .bytes()
                    .is_empty()
            );
            assert!(roc_task_finish(token).bytes().is_empty());
            // The builder's own handle is now the finished file.
            let output = entry(token).expect("the finished file");
            assert_eq!(output.read_range(0, 3).expect("its bytes"), b"xyz");
            let output_file = output.file_watch().expect("an OS file");
            drop(output);
            // SAFETY: Roc would free it at refcount zero; we hold the only one.
            unsafe { free_box(builder) };
            // The worker table, not the box, owns the handle until the job ends.
            assert!(entry(token).is_some());
            WORKER.with(|worker| worker.borrow_mut().clear());
            done.send((source_file, output_file)).unwrap();
        });
        let result = finished.recv_timeout(Duration::from_secs(10));
        drop(held);
        let (source_file, output_file) =
            result.expect("worker handle boxes waited on the global handle table");
        // Ending the job closed both OS files, deleting the temporary ones.
        assert!(source_file.upgrade().is_none());
        assert!(output_file.upgrade().is_none());
    }

    #[test]
    fn builders_never_hold_more_than_their_bound() {
        // A starting range past the bound is refused before any read, and
        // the handle stays unopened; one at the bound opens.
        let past = vec![1u8; MAX_BUILDER_BYTES + 1];
        let source = hold(Resource::File(
            Entry::temporary("big.bin", "application/octet-stream", &past).expect("temporary file"),
        ));
        drop(past);
        let refused = minted();
        let past_bound = MAX_BUILDER_BYTES as u64 + 1;
        let answer = roc_task_open(
            refused,
            RocList::EMPTY,
            RocList::EMPTY,
            source,
            0,
            past_bound,
        );
        assert_eq!(
            answer.bytes(),
            Refusal::TooLarge {
                size: 0,
                adding: past_bound
            }
            .encode()
        );
        // SAFETY: The host owns the only reference to the list it made.
        unsafe { answer.release_bytes() };
        WORKER.with(|worker| {
            assert!(matches!(
                worker.borrow().get(&refused),
                Some(Resource::Empty)
            ));
        });
        let opened = minted();
        let at_bound = MAX_BUILDER_BYTES as u64;
        let answer = roc_task_open(opened, RocList::EMPTY, RocList::EMPTY, source, 1, at_bound);
        assert!(answer.bytes().is_empty());
        assert_eq!(
            append(opened, &[0]),
            Err(Refusal::TooLarge {
                size: at_bound,
                adding: 1
            })
        );
        // A whole file past the bound is too large to append, before any read.
        let fresh = builder(b"ab");
        assert_eq!(
            append_file(fresh, source, 0, past_bound),
            Err(Refusal::TooLarge {
                size: 2,
                adding: past_bound
            })
        );

        // Appends grow capacity geometrically but never past the bound.
        let growing = builder(b"");
        let chunk = vec![7u8; 5 << 20];
        while append(growing, &chunk).is_ok() {}
        assert_eq!(append(growing, &[0; 4 << 20]), Ok(()));
        assert_eq!(
            append(growing, &[0]),
            Err(Refusal::TooLarge {
                size: MAX_BUILDER_BYTES as u64,
                adding: 1
            })
        );
        WORKER.with(|worker| match worker.borrow().get(&growing) {
            Some(Resource::Builder { data, .. }) => {
                assert_eq!(data.len(), MAX_BUILDER_BYTES);
                assert!(data.capacity() <= MAX_BUILDER_BYTES);
            }
            _ => panic!("the builder is gone"),
        });
        WORKER.with(|worker| worker.borrow_mut().clear());
    }

    /// The token of a handle from `mint!`, its box freed.
    fn minted() -> u64 {
        let token = roc_task_mint();
        // SAFETY: A fresh handle box holding its token.
        let id = unsafe { token.cast::<u64>().read() };
        // SAFETY: We hold the only reference to the box.
        unsafe { free_box(token) };
        id
    }

    fn builder(data: &[u8]) -> u64 {
        hold(Resource::Builder {
            name: "out.txt".into(),
            mime: "text/plain".into(),
            data: data.to_vec(),
        })
    }

    #[test]
    fn refusals_carry_their_payloads() {
        let mut too_large = vec![TOO_LARGE];
        too_large.extend((MAX_BUILDER_BYTES as u64).to_le_bytes());
        too_large.extend(5u64.to_le_bytes());
        too_large.extend(9u64.to_le_bytes());
        assert_eq!(Refusal::TooLarge { size: 5, adding: 9 }.encode(), too_large);
        let mut handles = vec![TOO_MANY_HANDLES];
        handles.extend((MAX_HANDLES as u64).to_le_bytes());
        assert_eq!(Refusal::TooManyHandles.encode(), handles);
        assert_eq!(Refusal::Unreadable.encode(), [UNREADABLE]);
        assert_eq!(Refusal::Finished.encode(), [FINISHED]);
        assert!(answer(Ok(())).bytes().is_empty());

        let classified = |error: io::Error| match Refusal::unwritable(&error) {
            Refusal::Unwritable { problem, code } => (problem, code),
            other => panic!("not an unwritable refusal: {other:?}"),
        };
        let os = |code: u32| io::Error::from_raw_os_error(code as i32);
        assert_eq!(
            classified(os(ERROR_DISK_FULL)),
            (DISK_FULL, ERROR_DISK_FULL)
        );
        assert_eq!(
            classified(os(ERROR_HANDLE_DISK_FULL)),
            (DISK_FULL, ERROR_HANDLE_DISK_FULL)
        );
        assert_eq!(
            classified(io::ErrorKind::StorageFull.into()),
            (DISK_FULL, 0)
        );
        assert_eq!(
            classified(os(ERROR_ACCESS_DENIED)),
            (ACCESS_DENIED, ERROR_ACCESS_DENIED)
        );
        assert_eq!(classified(os(21)), (OTHER_PROBLEM, 21));
        assert_eq!(
            Refusal::Unwritable {
                problem: DISK_FULL,
                code: 112
            }
            .encode(),
            [UNWRITABLE, DISK_FULL, 112, 0, 0, 0]
        );
    }

    #[test]
    fn builder_effects_say_why_they_did_nothing() {
        let name = || String::from("out.txt");
        let source = hold(Resource::File(
            Entry::temporary("in.txt", "text/plain", b"abc").expect("temporary file"),
        ));

        // `mint!` leaves the handle out of a full table, so `open!` of it
        // says the job holds too many.
        let crowded: Vec<u64> = (1..MAX_HANDLES).map(|_| minted()).collect();
        let unminted = minted();
        assert!(WORKER.with(|worker| !worker.borrow().contains_key(&unminted)));
        assert_eq!(
            open(unminted, name(), String::new(), 0, 0, 0),
            Err(Refusal::TooManyHandles)
        );
        WORKER.with(|worker| {
            let mut worker = worker.borrow_mut();
            for token in crowded {
                worker.remove(&token);
            }
        });

        let fresh = hold(Resource::Empty);
        assert_eq!(
            open(fresh, name(), String::new(), files::next_token(), 0, 1),
            Err(Refusal::StaleSource)
        );
        assert_eq!(
            open(fresh, name(), String::new(), source, 2, 2),
            Err(Refusal::OutsideSource)
        );
        assert_eq!(open(fresh, name(), String::new(), source, 1, 2), Ok(()));
        assert_eq!(
            open(fresh, name(), String::new(), 0, 0, 0),
            Err(Refusal::NotFresh)
        );
        assert_eq!(
            open(source, name(), String::new(), 0, 0, 0),
            Err(Refusal::NotFresh)
        );

        // Finishing turns the builder's own handle into its file, after
        // which the builder takes nothing more.
        assert_eq!(append(fresh, b"!"), Ok(()));
        assert_eq!(finish(fresh), Ok(()));
        let finished = entry(fresh).expect("the finished file");
        assert_eq!(finished.read_range(0, 3).expect("its bytes"), b"bc!");
        assert_eq!(append(fresh, b"?"), Err(Refusal::Finished));
        assert_eq!(append_file(fresh, source, 0, 1), Err(Refusal::Finished));
        assert_eq!(finish(fresh), Err(Refusal::Finished));

        // A token from an earlier job names nothing in this one.
        let stale = files::next_token();
        assert_eq!(append(stale, b"?"), Err(Refusal::StaleBuilder));
        assert_eq!(finish(stale), Err(Refusal::StaleBuilder));
        assert_eq!(
            append_file(builder(b""), stale, 0, 0),
            Err(Refusal::StaleSource)
        );
        WORKER.with(|worker| worker.borrow_mut().clear());
    }

    #[test]
    fn a_source_that_shrank_is_unreadable() {
        let path = std::env::temp_dir().join(format!(
            "roc-builder-source-{}-{}.txt",
            std::process::id(),
            files::next_token()
        ));
        std::fs::write(&path, b"0123456789").unwrap();
        let shrunk = Entry::open_picked(&path).expect("the source");
        std::fs::write(&path, b"01").unwrap();
        let source = hold(Resource::File(shrunk));

        let fresh = hold(Resource::Empty);
        assert_eq!(
            open(fresh, "out.txt".into(), String::new(), source, 0, 8),
            Err(Refusal::Unreadable)
        );
        let open_builder = builder(b"ab");
        assert_eq!(
            append_file(open_builder, source, 4, 4),
            Err(Refusal::Unreadable)
        );
        // Nothing of the failed read stays in the builder.
        assert_eq!(finish(open_builder), Ok(()));
        let finished = entry(open_builder).expect("the finished file");
        assert_eq!(finished.read_range(0, 2).expect("its bytes"), b"ab");
        assert_eq!(finished.read_range(0, 3).ok(), None);
        WORKER.with(|worker| worker.borrow_mut().clear());
        let _ = std::fs::remove_file(path);
    }
}
