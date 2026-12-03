use super::files::{self, Entry};
use super::{MAX_TIMEOUT, Result, put_string};
use crate::abi::{
    RocBox, RocList, box_worker_handle, roc_engine_ask, roc_engine_forget, roc_engine_prepare,
    roc_engine_work,
};
use crate::wire::Reader;
use std::cell::RefCell;
use std::collections::HashMap;
use std::sync::atomic::{AtomicBool, Ordering};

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

#[unsafe(no_mangle)]
extern "C" fn roc_task_open(
    token: u64,
    name: RocList,
    mime: RocList,
    from: u64,
    start: u64,
    len: u64,
) -> u8 {
    let chosen_name = String::from_utf8_lossy(name.bytes()).into_owned();
    let chosen_mime = String::from_utf8_lossy(mime.bytes()).into_owned();
    unsafe {
        name.release_bytes();
        mime.release_bytes();
    }
    let data = if from == 0 {
        Vec::new()
    } else {
        // The starting range is copied into the builder, so it counts
        // against the builder bound like any append; refuse before reading.
        if len > MAX_BUILDER_BYTES as u64 {
            return 1;
        }
        let Some(data) = entry(from).and_then(|file| file.read_range(start, len).ok()) else {
            return 2;
        };
        data
    };
    WORKER.with(|worker| {
        let mut worker = worker.borrow_mut();
        if !matches!(worker.get(&token), Some(Resource::Empty)) {
            return 2;
        }
        worker.insert(
            token,
            Resource::Builder {
                name: chosen_name,
                mime: chosen_mime,
                data,
            },
        );
        0
    })
}

const MAX_BUILDER_BYTES: usize = 64 << 20;

/// Make room for `extra` more bytes, or false when that would pass the
/// builder bound. Capacity still grows geometrically, so many small
/// appends stay linear, but never past the bound: a builder near it
/// cannot reserve up to twice the bound.
fn grow(data: &mut Vec<u8>, extra: usize) -> bool {
    let Some(needed) = data
        .len()
        .checked_add(extra)
        .filter(|&needed| needed <= MAX_BUILDER_BYTES)
    else {
        return false;
    };
    if needed > data.capacity() {
        let target = needed.max(data.capacity().saturating_mul(2).min(MAX_BUILDER_BYTES));
        data.reserve_exact(target - data.len());
    }
    true
}

fn append(token: u64, bytes: &[u8]) -> u8 {
    WORKER.with(|worker| {
        let mut worker = worker.borrow_mut();
        let Some(Resource::Builder { data, .. }) = worker.get_mut(&token) else {
            return 2;
        };
        if !grow(data, bytes.len()) {
            return 1;
        }
        data.extend(bytes);
        0
    })
}

#[unsafe(no_mangle)]
extern "C" fn roc_task_append(token: u64, bytes: RocList) -> u8 {
    let status = append(token, bytes.bytes());
    unsafe {
        bytes.release_bytes();
    }
    status
}

#[unsafe(no_mangle)]
extern "C" fn roc_task_append_file(token: u64, file: u64, start: u64, len: u64) -> u8 {
    let Some(file) = entry(file).filter(|file| file.check_range(start, len).is_ok()) else {
        return 2;
    };
    // Read straight onto the builder's tail rather than through a copy.
    WORKER.with(|worker| {
        let mut worker = worker.borrow_mut();
        let Some(Resource::Builder { data, .. }) = worker.get_mut(&token) else {
            return 2;
        };
        let at = data.len();
        if !grow(data, len as usize) {
            return 1;
        }
        data.resize(at + len as usize, 0);
        if file.read_range_into(start, &mut data[at..]).is_err() {
            data.truncate(at);
            return 2;
        }
        0
    })
}

#[unsafe(no_mangle)]
extern "C" fn roc_task_finish(token: u64, destination: u64) -> u8 {
    WORKER.with(|worker| {
        let mut worker = worker.borrow_mut();
        if !matches!(worker.get(&destination), Some(Resource::Empty)) {
            return 2;
        }
        let Some(Resource::Builder { name, mime, data }) = worker.get(&token) else {
            return 2;
        };
        let Ok(file) = Entry::temporary(name, mime, data) else {
            return 2;
        };
        worker.remove(&token);
        worker.insert(destination, Resource::File(file));
        0
    })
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
        assert_eq!(roc_task_append_file(builder, file, 7, 3), 0);
        assert_eq!(roc_task_append_file(builder, file, 9, 2), 2);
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
            let destination = roc_task_mint();
            // SAFETY: Both are live handle boxes holding their tokens.
            let (builder_token, destination_token) = unsafe {
                (
                    builder.cast::<u64>().read(),
                    destination.cast::<u64>().read(),
                )
            };
            assert_eq!(
                roc_task_open(builder_token, RocList::EMPTY, RocList::EMPTY, 0, 0, 0),
                0
            );
            assert_eq!(
                roc_task_append(builder_token, RocList::owned_bytes(b"xyz")),
                0
            );
            assert_eq!(roc_task_finish(builder_token, destination_token), 0);
            let output = entry(destination_token).expect("the finished file");
            let output_file = output.file_watch().expect("an OS file");
            drop(output);
            // SAFETY: Roc would free these at refcount zero; we hold the only ones.
            unsafe {
                free_box(builder);
                free_box(destination);
            }
            // The worker table, not the box, owns the handle until the job ends.
            assert!(entry(destination_token).is_some());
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
        let empty = || {
            let token = roc_task_mint();
            // SAFETY: A fresh handle box holding its token.
            let id = unsafe { token.cast::<u64>().read() };
            // SAFETY: We hold the only reference to the box.
            unsafe { free_box(token) };
            id
        };
        // A starting range past the bound is refused before any read, and
        // the handle stays unopened; one at the bound opens.
        let past = vec![1u8; MAX_BUILDER_BYTES + 1];
        let source = hold(Resource::File(
            Entry::temporary("big.bin", "application/octet-stream", &past).expect("temporary file"),
        ));
        drop(past);
        let refused = empty();
        assert_eq!(
            roc_task_open(
                refused,
                RocList::EMPTY,
                RocList::EMPTY,
                source,
                0,
                MAX_BUILDER_BYTES as u64 + 1
            ),
            1
        );
        WORKER.with(|worker| {
            assert!(matches!(
                worker.borrow().get(&refused),
                Some(Resource::Empty)
            ));
        });
        let opened = empty();
        assert_eq!(
            roc_task_open(
                opened,
                RocList::EMPTY,
                RocList::EMPTY,
                source,
                1,
                MAX_BUILDER_BYTES as u64
            ),
            0
        );
        assert_eq!(append(opened, &[0]), 1);

        // Appends grow capacity geometrically but never past the bound.
        let builder = hold(Resource::Builder {
            name: "out.bin".into(),
            mime: "application/octet-stream".into(),
            data: Vec::new(),
        });
        let chunk = vec![7u8; 5 << 20];
        while append(builder, &chunk) == 0 {}
        assert_eq!(append(builder, &[0; 4 << 20]), 0);
        assert_eq!(append(builder, &[0]), 1);
        WORKER.with(|worker| match worker.borrow().get(&builder) {
            Some(Resource::Builder { data, .. }) => {
                assert_eq!(data.len(), MAX_BUILDER_BYTES);
                assert!(data.capacity() <= MAX_BUILDER_BYTES);
            }
            _ => panic!("the builder is gone"),
        });
        WORKER.with(|worker| worker.borrow_mut().clear());
    }
}
