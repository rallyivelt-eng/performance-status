#![cfg_attr(all(windows, not(debug_assertions)), windows_subsystem = "windows")]
#[cfg(windows)]
mod client;
#[cfg(windows)]
mod native;
#[cfg(windows)]
mod probe;

#[cfg(windows)]
fn dispatch(code: i32, value: i32) {
    client::dispatch(code, value)
}
#[cfg(windows)]
fn main() {
    let mut args = std::env::args_os().skip(1);
    if args.next().is_some_and(|v| v == "--probe") {
        let Some(dest) = args.next() else {
            std::process::exit(2)
        };
        if probe::run(std::path::Path::new(&dest)).is_err() {
            std::process::exit(3);
        }
        return;
    }
    if let Err(e) = client::run() {
        native::alert(&format!("Performance Status 无法启动\n{e}"));
    }
}
#[cfg(not(windows))]
fn main() {
    eprintln!("Windows x64 client. See desktop/README.md for the isolated preview.");
}
