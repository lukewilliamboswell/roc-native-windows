//! Windows counters. This state belongs to the sampling thread for its
//! entire lifetime, including destruction of the DXGI and PDH objects.

use super::{Gpu, MAX_PROCESSES, Process, System};
use std::collections::HashMap;
use std::ptr::{null, null_mut};
use std::time::{Duration, Instant};
use windows::Win32::Graphics::Dxgi::{
    CreateDXGIFactory1, DXGI_ADAPTER_FLAG_SOFTWARE, DXGI_MEMORY_SEGMENT_GROUP_LOCAL,
    DXGI_QUERY_VIDEO_MEMORY_INFO, IDXGIAdapter3, IDXGIFactory1,
};
use windows::core::Interface;
use windows_sys::Wdk::System::SystemInformation::{
    NtQuerySystemInformation, SystemProcessorPerformanceInformation,
};
use windows_sys::Win32::Foundation::{CloseHandle, FILETIME, INVALID_HANDLE_VALUE};
use windows_sys::Win32::NetworkManagement::IpHelper::{
    FreeMibTable, GetIfTable2, IF_TYPE_SOFTWARE_LOOPBACK,
};
use windows_sys::Win32::System::{
    Diagnostics::ToolHelp::*, Performance::*, ProcessStatus::*, SystemInformation::*, Threading::*,
    WindowsProgramming::SYSTEM_PROCESSOR_PERFORMANCE_INFORMATION,
};

#[derive(Default)]
pub(super) struct Counters {
    last: Option<Snapshot>,
    processes_at: Option<Instant>,
    // Creation time disambiguates process IDs reused between samples.
    process_times: HashMap<(u32, u64), u64>,
    hardware: Option<Hardware>,
}

struct Snapshot {
    at: Instant,
    total: Cpu,
    cores: Vec<Cpu>,
    disk: [Option<u64>; 2],
    network: HashMap<u64, [u64; 2]>,
}

#[derive(Clone, Copy)]
struct Cpu {
    idle: u64,
    total: u64,
}

impl Cpu {
    fn percent(self, old: Self) -> f32 {
        let total = self.total.saturating_sub(old.total);
        let idle = self.idle.saturating_sub(old.idle);
        if total == 0 || self.idle < old.idle {
            return 0.0;
        }
        (total.saturating_sub(idle) as f32 / total as f32) * 100.0
    }
}

fn ticks(time: FILETIME) -> u64 {
    (u64::from(time.dwHighDateTime) << 32) | u64::from(time.dwLowDateTime)
}

fn rate(current: Option<u64>, old: Option<u64>, elapsed: Duration) -> u64 {
    match (current, old) {
        (Some(n), Some(p)) if !elapsed.is_zero() => {
            (n.saturating_sub(p) as f64 / elapsed.as_secs_f64()).round() as u64
        }
        _ => 0,
    }
}

fn cores() -> Vec<Cpu> {
    // SAFETY: Windows writes at most the supplied byte count. Only use
    // whole returned entries, and retry on the next tick after hotplug.
    unsafe {
        let count = GetActiveProcessorCount(ALL_PROCESSOR_GROUPS);
        let mut data = vec![SYSTEM_PROCESSOR_PERFORMANCE_INFORMATION::default(); count as usize];
        let mut written = 0;
        if NtQuerySystemInformation(
            SystemProcessorPerformanceInformation,
            data.as_mut_ptr().cast(),
            size_of_val(data.as_slice()) as u32,
            &mut written,
        ) < 0
        {
            return Vec::new();
        }
        data.truncate(written as usize / size_of::<SYSTEM_PROCESSOR_PERFORMANCE_INFORMATION>());
        data.into_iter()
            .map(|row| Cpu {
                idle: row.IdleTime as u64,
                total: (row.KernelTime + row.UserTime) as u64,
            })
            .collect()
    }
}

fn network() -> HashMap<u64, [u64; 2]> {
    let mut table = null_mut();
    // SAFETY: GetIfTable2 allocates a flexible array of NumEntries rows.
    // Copy the counters and release the table before returning.
    unsafe {
        if GetIfTable2(&mut table) != 0 {
            return HashMap::new();
        }
        let rows = std::slice::from_raw_parts(
            (&raw const (*table).Table)
                .cast::<windows_sys::Win32::NetworkManagement::IpHelper::MIB_IF_ROW2>(),
            (*table).NumEntries as usize,
        );
        let values = rows
            .iter()
            .filter(|row| row.Type != IF_TYPE_SOFTWARE_LOOPBACK)
            .map(|row| (row.InterfaceLuid.Value, [row.InOctets, row.OutOctets]))
            .collect();
        FreeMibTable(table.cast());
        values
    }
}

struct Adapter {
    name: String,
    adapter: IDXGIAdapter3,
    usage: PDH_HCOUNTER,
}

struct Hardware {
    query: PDH_HQUERY,
    disk: [PDH_HCOUNTER; 2],
    factory: Option<IDXGIFactory1>,
    adapters: Vec<Adapter>,
}

impl Drop for Hardware {
    fn drop(&mut self) {
        if !self.query.is_null() {
            // SAFETY: This query owns all counter handles.
            unsafe { PdhCloseQuery(self.query) };
        }
    }
}

fn add(query: PDH_HQUERY, path: &str) -> PDH_HCOUNTER {
    if query.is_null() {
        return null_mut();
    }
    let wide: Vec<u16> = path.encode_utf16().chain([0]).collect();
    let mut counter = null_mut();
    // SAFETY: PDH copies the terminated path into the open query.
    if unsafe { PdhAddEnglishCounterW(query, wide.as_ptr(), 0, &mut counter) } == 0 {
        counter
    } else {
        null_mut()
    }
}

fn raw(counter: PDH_HCOUNTER) -> Option<u64> {
    let mut value = PDH_RAW_COUNTER::default();
    // SAFETY: All non-null handles belong to the sampler's current query.
    if !counter.is_null()
        && unsafe { PdhGetRawCounterValue(counter, null_mut(), &mut value) } == 0
        && matches!(value.CStatus, PDH_CSTATUS_VALID_DATA | PDH_CSTATUS_NEW_DATA)
    {
        u64::try_from(value.FirstValue).ok()
    } else {
        None
    }
}

impl Hardware {
    fn new() -> Self {
        let mut query = null_mut();
        // SAFETY: A null data source selects live system counters.
        if unsafe { PdhOpenQueryW(null(), 0, &mut query) } != 0 {
            query = null_mut();
        }
        let disk = [
            add(query, r"\PhysicalDisk(_Total)\Disk Read Bytes/sec"),
            add(query, r"\PhysicalDisk(_Total)\Disk Write Bytes/sec"),
        ];
        let mut adapters = Vec::new();
        // SAFETY: All interfaces and their output storage stay on this thread.
        let factory = unsafe { CreateDXGIFactory1::<IDXGIFactory1>() }.ok();
        if let Some(factory) = &factory {
            for index in 0..64 {
                let Ok(adapter) = (unsafe { factory.EnumAdapters1(index) }) else {
                    break;
                };
                let Ok(desc) = (unsafe { adapter.GetDesc1() }) else {
                    continue;
                };
                if desc.Flags & DXGI_ADAPTER_FLAG_SOFTWARE.0 as u32 != 0 {
                    continue;
                }
                let Ok(adapter) = adapter.cast::<IDXGIAdapter3>() else {
                    continue;
                };
                let id = desc.AdapterLuid;
                let path = format!(
                    r"\GPU Adapter Memory(luid_0x{:08x}_0x{:08x}_phys_0)\Dedicated Usage",
                    id.HighPart, id.LowPart
                );
                adapters.push(Adapter {
                    name: text(&desc.Description),
                    adapter,
                    usage: add(query, &path),
                });
            }
        }
        Self {
            query,
            disk,
            factory,
            adapters,
        }
    }

    fn sample(&mut self) -> Option<(Snapshot, Vec<Gpu>)> {
        // SAFETY: IsCurrent and QueryVideoMemoryInfo use the interfaces
        // retained by this Hardware. Refresh the query on adapter changes.
        if self
            .factory
            .as_ref()
            .is_some_and(|f| !unsafe { f.IsCurrent() }.as_bool())
        {
            *self = Self::new();
        }
        let collected = !self.query.is_null() && unsafe { PdhCollectQueryData(self.query) } == 0;
        let mut idle = FILETIME::default();
        let mut kernel = FILETIME::default();
        let mut user = FILETIME::default();
        if unsafe { GetSystemTimes(&mut idle, &mut kernel, &mut user) } == 0 {
            return None;
        }
        let snapshot = Snapshot {
            at: Instant::now(),
            total: Cpu {
                idle: ticks(idle),
                total: ticks(kernel) + ticks(user),
            },
            cores: cores(),
            disk: if collected {
                self.disk.map(raw)
            } else {
                [None; 2]
            },
            network: network(),
        };
        let mut gpus = Vec::new();
        for gpu in &self.adapters {
            let mut info = DXGI_QUERY_VIDEO_MEMORY_INFO::default();
            if unsafe {
                gpu.adapter
                    .QueryVideoMemoryInfo(0, DXGI_MEMORY_SEGMENT_GROUP_LOCAL, &mut info)
            }
            .is_ok()
            {
                // CurrentUsage only counts the caller. The performance counter
                // covers the entire adapter, including other applications.
                gpus.push(Gpu {
                    name: gpu.name.clone(),
                    used: if collected {
                        raw(gpu.usage).unwrap_or(0)
                    } else {
                        0
                    },
                    budget: info.Budget,
                });
            }
        }
        Some((snapshot, gpus))
    }
}

fn text(wide: &[u16]) -> String {
    String::from_utf16_lossy(wide.split(|&unit| unit == 0).next().unwrap_or_default())
}

impl Counters {
    pub(super) fn system(&mut self) -> Option<System> {
        let hardware = self.hardware.get_or_insert_with(Hardware::new);
        if self.last.is_none() {
            // Even a single request gets a useful CPU and throughput sample.
            self.last = Some(hardware.sample()?.0);
            std::thread::sleep(Duration::from_millis(100));
        }
        let (new, gpus) = hardware.sample()?;
        let old = self.last.as_ref()?;
        let elapsed = new.at.saturating_duration_since(old.at);
        let mut memory = MEMORYSTATUSEX {
            dwLength: size_of::<MEMORYSTATUSEX>() as u32,
            ..Default::default()
        };
        let mut info = PERFORMANCE_INFORMATION::default();
        // SAFETY: Both APIs receive the correct size of their output record.
        if unsafe { GlobalMemoryStatusEx(&mut memory) } == 0
            || unsafe {
                K32GetPerformanceInfo(&mut info, size_of::<PERFORMANCE_INFORMATION>() as u32)
            } == 0
        {
            return None;
        }
        let network_rate = |direction: usize| {
            new.network
                .iter()
                .map(|(key, bytes)| {
                    rate(
                        Some(bytes[direction]),
                        old.network.get(key).map(|previous| previous[direction]),
                        elapsed,
                    )
                })
                .fold(0_u64, u64::saturating_add)
        };
        let system = System {
            cpu: new.total.percent(old.total),
            cores: new
                .cores
                .iter()
                .enumerate()
                .map(|(index, cpu)| {
                    old.cores
                        .get(index)
                        .map_or(0.0, |&previous| cpu.percent(previous))
                })
                .collect(),
            used: memory.ullTotalPhys.saturating_sub(memory.ullAvailPhys),
            total: memory.ullTotalPhys,
            commit: (info.CommitTotal * info.PageSize) as u64,
            limit: (info.CommitLimit * info.PageSize) as u64,
            uptime: unsafe { GetTickCount64() },
            read: rate(new.disk[0], old.disk[0], elapsed),
            write: rate(new.disk[1], old.disk[1], elapsed),
            received: network_rate(0),
            sent: network_rate(1),
            gpus,
        };
        self.last = Some(new);
        Some(system)
    }

    pub(super) fn processes(&mut self) -> Option<Vec<Process>> {
        let now = Instant::now();
        // SAFETY: Each valid snapshot or process handle is closed once
        // before leaving its scope. All Win32 outputs are stack records.
        unsafe {
            let snapshot = CreateToolhelp32Snapshot(TH32CS_SNAPPROCESS, 0);
            if snapshot == INVALID_HANDLE_VALUE {
                return None;
            }
            let mut entry = PROCESSENTRY32W {
                dwSize: size_of::<PROCESSENTRY32W>() as u32,
                ..Default::default()
            };
            let mut more = Process32FirstW(snapshot, &mut entry);
            if more == 0 {
                CloseHandle(snapshot);
                return None;
            }
            let elapsed = self
                .processes_at
                .map_or(0.0, |at| now.saturating_duration_since(at).as_secs_f64());
            let capacity =
                elapsed * 10_000_000.0 * f64::from(GetActiveProcessorCount(ALL_PROCESSOR_GROUPS));
            let mut times = HashMap::new();
            let mut processes = Vec::new();
            while more != 0 && processes.len() < MAX_PROCESSES {
                let mut row = Process {
                    id: entry.th32ProcessID,
                    parent: entry.th32ParentProcessID,
                    name: text(&entry.szExeFile),
                    threads: entry.cntThreads,
                    ..Default::default()
                };
                let handle = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, 0, row.id);
                if !handle.is_null() {
                    let mut created = FILETIME::default();
                    let mut exited = FILETIME::default();
                    let mut kernel = FILETIME::default();
                    let mut user = FILETIME::default();
                    if GetProcessTimes(handle, &mut created, &mut exited, &mut kernel, &mut user)
                        != 0
                    {
                        let identity = (row.id, ticks(created));
                        let used = ticks(kernel) + ticks(user);
                        if capacity > 0.0
                            && let Some(previous) = self.process_times.get(&identity)
                        {
                            row.cpu = (used.saturating_sub(*previous) as f64 * 100.0 / capacity)
                                .min(100.0) as f32;
                        }
                        times.insert(identity, used);
                    }
                    let mut memory = PROCESS_MEMORY_COUNTERS_EX::default();
                    if K32GetProcessMemoryInfo(
                        handle,
                        (&raw mut memory).cast(),
                        size_of::<PROCESS_MEMORY_COUNTERS_EX>() as u32,
                    ) != 0
                    {
                        row.working = memory.WorkingSetSize as u64;
                        row.private = memory.PrivateUsage as u64;
                    }
                    GetProcessHandleCount(handle, &mut row.handles);
                    CloseHandle(handle);
                }
                processes.push(row);
                more = Process32NextW(snapshot, &mut entry);
            }
            CloseHandle(snapshot);
            self.processes_at = Some(now);
            self.process_times = times;
            Some(processes)
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn rates_handle_reset_and_missing_counters() {
        let elapsed = Duration::from_millis(250);
        assert_eq!(rate(Some(10), Some(6), elapsed), 16);
        assert_eq!(rate(Some(10), None, elapsed), 0);
        assert_eq!(rate(Some(10), Some(17), elapsed), 0);
        assert_eq!(rate(Some(10), Some(6), Duration::ZERO), 0);
        assert_eq!(
            Cpu {
                idle: 20,
                total: 140
            }
            .percent(Cpu {
                idle: 10,
                total: 100
            }),
            75.0
        );
    }

    #[test]
    fn samples_local_cpu_memory_and_own_process_without_elevation() {
        let mut counters = Counters::default();
        let system = counters.system().unwrap();
        assert!(system.total > 0 && system.used <= system.total);
        assert!(system.commit <= system.limit);
        assert!(!system.cores.is_empty());
        assert!(
            system
                .cores
                .iter()
                .chain([&system.cpu])
                .all(|p| (0.0..=100.0).contains(p))
        );
        assert!(system.gpus.iter().all(|gpu| !gpu.name.is_empty()));
        let processes = counters.processes().unwrap();
        assert!(processes.len() <= MAX_PROCESSES);
        if processes.len() < MAX_PROCESSES {
            let own = processes
                .iter()
                .find(|p| p.id == std::process::id())
                .unwrap();
            assert!(own.working > 0 && own.private > 0 && own.threads > 0 && own.handles > 0);
        }
    }
}
