//! Explicit, local diagnostic mode. No device names, addresses, process list or persistent log.
use metrics_core::Reading;
use std::{fs::OpenOptions, io::Write, path::Path, thread, time::Duration};
use windows_source::Monitor;
pub fn run(target: &Path) -> std::io::Result<()> {
    let mut file = OpenOptions::new()
        .create_new(true)
        .write(true)
        .open(target)?;
    let monitor = Monitor::start();
    for _ in 0..15 {
        thread::sleep(Duration::from_secs(1));
        let frame = monitor.latest();
        let readings = frame.values.map(|v| match v {
            Reading::Value(value) => serde_json::json!(value),
            Reading::Failed => serde_json::json!("failed"),
            Reading::Offline => serde_json::json!("offline"),
            Reading::Stale => serde_json::json!("stale"),
            Reading::Warming => serde_json::json!("warming"),
        });
        let value = serde_json::json!({"seq":frame.seq,"time_ms":frame.at.as_millis() as u64,
            "cpu_pct":readings[0],"memory_pct":readings[1],"read_bps":readings[2],"write_bps":readings[3],
            "receive_bps":readings[4],"send_bps":readings[5],
            "total_bytes":frame.capacity.map(|(_,v)|v.total),"free_bytes":frame.capacity.map(|(_,v)|v.free),
            "mapped":frame.drive.is_some()});
        writeln!(file, "{value}")?;
    }
    Ok(())
}
