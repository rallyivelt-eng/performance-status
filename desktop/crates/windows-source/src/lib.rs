//! Windows collectors. Handle-owning PDH objects stay on one worker thread.
#[cfg(windows)]
mod scheduler;
#[cfg(windows)]
mod win;
#[cfg(windows)]
pub use scheduler::Monitor;

#[cfg(any(windows, test))]
fn disk_instance(paths: &str, disk: u32) -> Option<String> {
    let mut names = paths.split('\0').filter_map(|path| {
        let name = path.rsplit_once('(')?.1.split_once(')')?.0;
        let index = name.split_ascii_whitespace().next()?.parse::<u32>().ok()?;
        (index == disk && !name.contains('#')).then_some(name)
    });
    let first = names.next()?;
    names.next().is_none().then(|| first.to_owned())
}
#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn localized_counters_need_one_exact_disk() {
        let list = "磁盘(_Total)\\读取\0磁盘(10 D:)\\读取\0磁盘(1 C: E:)\\读取\0";
        assert_eq!(disk_instance(list, 1).as_deref(), Some("1 C: E:"));
        assert_eq!(disk_instance(list, 0), None);
        assert_eq!(disk_instance(&list.repeat(2), 1), None);
    }
}
