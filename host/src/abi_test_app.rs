//! Host unit tests link without a Roc application. Reaching an entry point
//! means a test must use a real app scenario instead.

use crate::roc_platform_abi::{
    AskForHost, InitForHost, RocBox, RocList, RocListWith, WorkerRuntimeKept,
};

type Bytes = RocListWith<u8, false>;
type Files = RocList<*mut u64>;
type Step = InitForHost;
type Answer = AskForHost;

macro_rules! absent_app {
    ($(fn $name:ident($($arg:ident: $kind:ty),*) $(-> $out:ty)?;)*) => {
        $(
            #[unsafe(no_mangle)]
            extern "C" fn $name($($arg: $kind),*) $(-> $out)? {
                panic!("host unit test reached {}", stringify!($name));
            }
        )*
    };
}

absent_app! {
    fn roc_engine_ask(_state: *mut WorkerRuntimeKept, _task: Bytes, _files: Files) -> Answer;
    fn roc_engine_collect(_state: RocBox, _id: u64, _record: Bytes, _handles: Files) -> RocBox;
    fn roc_engine_drop(_state: RocBox, _buffers: Bytes, _work: Bytes);
    fn roc_engine_event(_state: RocBox, _buffers: Bytes, _work: Bytes, _node: u32, _handler: u32, _payload: Bytes) -> Step;
    fn roc_engine_forget(_state: *mut WorkerRuntimeKept);
    fn roc_engine_handles(_state: RocBox, _buffers: Bytes, _work: Bytes, _node: u32, _handler: u32, _payload: Bytes, _handles: Files) -> Step;
    fn roc_engine_init(_boot: Bytes, _handles: Files) -> Step;
    fn roc_engine_keys() -> Bytes;
    fn roc_engine_prepare(_task: Bytes, _files: Files) -> *mut WorkerRuntimeKept;
    fn roc_engine_register() -> Bytes;
    fn roc_engine_settle(_state: RocBox, _buffers: Bytes, _work: Bytes) -> Step;
    fn roc_engine_version() -> u32;
    fn roc_engine_work(_task: Bytes, _files: Files) -> Bytes;
}
