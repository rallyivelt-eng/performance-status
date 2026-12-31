use metrics_core::{Capacity, Interfaces, Reading, Ticks};
use std::{
    mem::{offset_of, size_of, size_of_val},
    ptr::{null, null_mut},
    slice,
};
use windows_sys::Win32::{
    Foundation::*,
    NetworkManagement::{IpHelper::*, Ndis::*},
    Storage::FileSystem::*,
    System::{IO::DeviceIoControl, Ioctl::*, Performance::*, SystemInformation::*, Threading::*},
};

fn wide(s: &str) -> Vec<u16> {
    s.encode_utf16().chain([0]).collect()
}

pub fn cpu() -> Option<Ticks> {
    let mut idle = FILETIME::default();
    let mut kernel = FILETIME::default();
    let mut user = FILETIME::default();
    // GetSystemTimes only covers the caller's primary group on large machines.
    if unsafe { GetActiveProcessorGroupCount() } != 1
        || unsafe { GetSystemTimes(&mut idle, &mut kernel, &mut user) } == 0
    {
        return None;
    }
    let value = |v: FILETIME| (u64::from(v.dwHighDateTime) << 32) | u64::from(v.dwLowDateTime);
    Some(Ticks {
        kernel: value(kernel),
        user: value(user),
        idle: value(idle),
    })
}
pub fn memory() -> Option<Capacity> {
    let mut s = MEMORYSTATUSEX {
        dwLength: size_of::<MEMORYSTATUSEX>() as u32,
        ..Default::default()
    };
    if unsafe { GlobalMemoryStatusEx(&mut s) } == 0 {
        return None;
    }
    Some(Capacity {
        total: s.ullTotalPhys,
        free: s.ullAvailPhys,
    })
    .filter(|v| v.valid())
}
struct Table(*mut MIB_IF_TABLE2);
impl Drop for Table {
    fn drop(&mut self) {
        unsafe { FreeMibTable(self.0.cast()) }
    }
}
pub fn network() -> Option<Interfaces> {
    let mut p = null_mut();
    if unsafe { GetIfTable2(&mut p) } != NO_ERROR || p.is_null() {
        return None;
    }
    let table = Table(p);
    // The OS allocates NumEntries rows in the flexible array at Table.
    let rows = unsafe {
        slice::from_raw_parts(
            std::ptr::addr_of!((*table.0).Table).cast::<MIB_IF_ROW2>(),
            (*table.0).NumEntries as usize,
        )
    };
    let mut active = Interfaces::new();
    for r in rows {
        if !matches!(r.Type, IF_TYPE_ETHERNET_CSMACD | IF_TYPE_IEEE80211)
            || r.InterfaceAndOperStatusFlags._bitfield & 1 == 0
            || r.OperStatus != IfOperStatusUp
            || r.MediaConnectState != MediaConnectStateConnected
        {
            continue;
        }
        active.insert(unsafe { r.InterfaceLuid.Value }, [r.InOctets, r.OutOctets]);
    }
    Some(active)
}
pub fn volume() -> Option<String> {
    let mut path = [0u16; 1024];
    let n = unsafe { GetSystemWindowsDirectoryW(path.as_mut_ptr(), path.len() as u32) } as usize;
    if n == 0 || n >= path.len() {
        return None;
    }
    let mut root = [0u16; 1024];
    if unsafe { GetVolumePathNameW(path.as_ptr(), root.as_mut_ptr(), root.len() as u32) } == 0 {
        return None;
    }
    let len = root.iter().position(|x| *x == 0)?;
    String::from_utf16(&root[..len]).ok()
}
pub fn capacity() -> Option<(String, Capacity)> {
    let path = volume()?;
    let (mut total, mut free) = (0, 0);
    if unsafe { GetDiskFreeSpaceExW(wide(&path).as_ptr(), &mut free, &mut total, null_mut()) } == 0
    {
        return None;
    }
    let cap = Capacity { total, free };
    cap.valid().then_some((path, cap))
}
struct Device(HANDLE);
impl Drop for Device {
    fn drop(&mut self) {
        unsafe {
            CloseHandle(self.0);
        }
    }
}
impl Device {
    fn open(path: &str) -> Option<Self> {
        let h = unsafe {
            CreateFileW(
                wide(path).as_ptr(),
                0,
                FILE_SHARE_READ | FILE_SHARE_WRITE,
                null(),
                OPEN_EXISTING,
                0,
                null_mut(),
            )
        };
        (h != INVALID_HANDLE_VALUE).then(|| Self(h))
    }
    fn ioctl(
        &self,
        code: u32,
        input: Option<&STORAGE_PROPERTY_QUERY>,
        out: &mut [u64],
    ) -> Option<usize> {
        let (p, n) = input.map_or((null(), 0), |i| {
            (std::ptr::from_ref(i).cast(), size_of_val(i) as u32)
        });
        let mut bytes = 0;
        let ok = unsafe {
            DeviceIoControl(
                self.0,
                code,
                p,
                n,
                out.as_mut_ptr().cast(),
                size_of_val(out) as u32,
                &mut bytes,
                null_mut(),
            )
        };
        (ok != 0 && bytes as usize <= size_of_val(out)).then_some(bytes as usize)
    }
}
fn disk_number() -> Option<u32> {
    let root = volume()?;
    if root.len() != 3 || !root.ends_with(":\\") {
        return None;
    }
    let device = Device::open(&format!("\\\\.\\{}", &root[..2]))?;
    let mut buffer = [0u64; 1024];
    let bytes = device.ioctl(IOCTL_VOLUME_GET_VOLUME_DISK_EXTENTS, None, &mut buffer)?;
    let ptr = buffer.as_ptr().cast::<VOLUME_DISK_EXTENTS>();
    let offset = offset_of!(VOLUME_DISK_EXTENTS, Extents);
    if bytes < size_of::<VOLUME_DISK_EXTENTS>() {
        return None;
    }
    let count = unsafe { (*ptr).NumberOfDiskExtents } as usize;
    if count == 0 || count > (bytes - offset) / size_of::<DISK_EXTENT>() {
        return None;
    }
    let extents = unsafe {
        slice::from_raw_parts(
            std::ptr::addr_of!((*ptr).Extents).cast::<DISK_EXTENT>(),
            count,
        )
    };
    let id = extents[0].DiskNumber;
    if id == u32::MAX || extents.iter().any(|x| x.DiskNumber != id) {
        return None;
    }
    let whole = Device::open(&format!("\\\\.\\PhysicalDrive{id}"))?;
    let req = STORAGE_PROPERTY_QUERY {
        PropertyId: StorageDeviceProperty,
        QueryType: PropertyStandardQuery,
        ..Default::default()
    };
    let bytes = whole.ioctl(IOCTL_STORAGE_QUERY_PROPERTY, Some(&req), &mut buffer)?;
    let offset = offset_of!(STORAGE_DEVICE_DESCRIPTOR, BusType);
    if bytes < offset + size_of::<i32>() {
        return None;
    }
    let bus = unsafe {
        buffer
            .as_ptr()
            .cast::<u8>()
            .add(offset)
            .cast::<i32>()
            .read_unaligned()
    };
    if [
        BusTypeUnknown,
        BusTypeRAID,
        BusTypeSpaces,
        BusTypeVirtual,
        BusTypeFileBackedVirtual,
    ]
    .contains(&bus)
    {
        return None;
    }
    Some(id)
}

struct Query(PDH_HQUERY);
impl Drop for Query {
    fn drop(&mut self) {
        unsafe {
            PdhCloseQuery(self.0);
        }
    }
}
impl Query {
    fn new() -> Option<Self> {
        let mut q = null_mut();
        (unsafe { PdhOpenQueryW(null(), 0, &mut q) } == 0).then(|| Self(q))
    }
    fn counter(&self, instance: &str, dir: &str) -> Option<PDH_HCOUNTER> {
        let path = wide(&format!("\\PhysicalDisk({instance})\\Disk {dir} Bytes/sec"));
        let mut c = null_mut();
        (unsafe { PdhAddEnglishCounterW(self.0, path.as_ptr(), 0, &mut c) } == 0).then_some(c)
    }
    fn instance(id: u32) -> Option<String> {
        // Translate the wildcard path first so enumeration works on localized Windows.
        let q = Self::new()?;
        let c = q.counter("*", "Read")?;
        let mut size = 0;
        if unsafe { PdhGetCounterInfoW(c, false, &mut size, null_mut()) } != PDH_MORE_DATA
            || size as usize > 1_048_576
            || (size as usize) < size_of::<PDH_COUNTER_INFO_W>()
        {
            return None;
        }
        let mut buf = vec![0u64; (size as usize).div_ceil(8)];
        let info = buf.as_mut_ptr().cast::<PDH_COUNTER_INFO_W>();
        if unsafe { PdhGetCounterInfoW(c, false, &mut size, info) } != 0 {
            return None;
        }
        let local = unsafe { (*info).szFullPath };
        if local.is_null() {
            return None;
        }
        let mut chars = 0;
        if unsafe { PdhExpandWildCardPathW(null(), local, null_mut(), &mut chars, 0) }
            != PDH_MORE_DATA
            || !(2..=1_048_576).contains(&chars)
        {
            return None;
        }
        let mut list = vec![0u16; chars as usize];
        if unsafe { PdhExpandWildCardPathW(null(), local, list.as_mut_ptr(), &mut chars, 0) } != 0 {
            return None;
        }
        super::disk_instance(&String::from_utf16_lossy(&list), id)
    }
}
pub struct Disk {
    id: u32,
    query: Query,
    counters: [PDH_HCOUNTER; 2],
    primed: bool,
}
impl Disk {
    fn open(id: u32) -> Option<Self> {
        let name = Query::instance(id)?;
        let query = Query::new()?;
        let counters = [
            query.counter(&name, "Read")?,
            query.counter(&name, "Write")?,
        ];
        Some(Self {
            id,
            query,
            counters,
            primed: false,
        })
    }
    pub fn sample(state: &mut Option<Self>, recheck: bool) -> Option<(u32, [Reading; 2])> {
        if recheck || state.is_none() {
            let id = disk_number();
            if state.as_ref().map(|s| s.id) != id {
                *state = None;
            }
            if state.is_none() {
                *state = Self::open(id?);
            }
        }
        let disk = state.as_mut()?;
        if unsafe { PdhCollectQueryData(disk.query.0) } != 0 {
            *state = None;
            return None;
        }
        let id = disk.id;
        if !disk.primed {
            disk.primed = true;
            return Some((id, [Reading::Warming; 2]));
        }
        let values = disk.counters.map(|counter| {
            let mut val = PDH_FMT_COUNTERVALUE::default();
            let status = unsafe {
                PdhGetFormattedCounterValue(counter, PDH_FMT_DOUBLE, null_mut(), &mut val)
            };
            if status != 0 || !matches!(val.CStatus, PDH_CSTATUS_VALID_DATA | PDH_CSTATUS_NEW_DATA)
            {
                return Reading::Failed;
            }
            // PDH has already computed a per-second rate. Never differentiate it again.
            let n = unsafe { val.Anonymous.doubleValue };
            if n.is_finite() && n >= 0.0 {
                Reading::Value(n)
            } else {
                Reading::Failed
            }
        });
        if values == [Reading::Failed; 2] {
            *state = None;
        }
        Some((id, values))
    }
}
