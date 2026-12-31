//! Isolated layout preview. Synthetic inputs are never linked to the Windows collector.
use desktop_ui::*;
use metrics_core::*;
use slint::ComponentHandle;
use std::{io::Write, time::Duration};
fn capture(w: &slint::Window, name: &str) {
    let img = w.take_snapshot().expect("software renderer snapshot");
    let mut out = std::fs::File::create(format!("{name}.ppm")).unwrap();
    write!(out, "P6\n{} {}\n255\n", img.width(), img.height()).unwrap();
    let rgb: Vec<_> = img
        .as_bytes()
        .as_chunks::<4>()
        .0
        .iter()
        .flat_map(|px| px[..3].iter().copied())
        .collect();
    out.write_all(&rgb).unwrap();
}
fn main() -> Result<(), slint::PlatformError> {
    let d = Dashboard::new()?;
    let strip = Strip::new()?;
    let mut f = Frame::default();
    for i in 0..61 {
        let a = (i as f64 * 0.42).sin();
        let b = (i as f64 * 0.17).cos();
        f.values = [
            25. + a * 9. + b * 6. + (i % 5) as f64,
            68.75 + (b - (60_f64 * 0.17).cos()) * 3.,
            2e6 * (1. + a) + 5e5,
            1e6 * (1. + b),
            20000. + 1000. * (i % 13) as f64,
            4000. + a * 1500.,
        ]
        .map(Reading::Value);
        f.append(Duration::from_secs(i));
    }
    f.memory = Some(Capacity {
        total: 16 << 30,
        free: 5 << 30,
    });
    f.capacity = Some((
        f.at,
        Capacity {
            total: 512_000_000_000,
            free: 185_000_000_000,
        },
    ));
    f.volume = "C:\\".into();
    f.drive = Some(0);
    let mut s = Settings {
        items: ALL.to_vec(),
        columns: 3,
        ..Default::default()
    };
    d.set_notice("界面测试 · 示例数据".into());
    configure(&d, &strip, &s, false);
    dashboard(&d, &s, &f, "界面测试 · 示例数据");
    floating(&strip, &s, &f);
    d.show()?;
    strip.show()?;
    let a = d.as_weak();
    let b = strip.as_weak();
    slint::Timer::single_shot(Duration::from_millis(420), move || {
        let d = a.unwrap();
        let strip = b.unwrap();
        capture(d.window(), "main");
        capture(strip.window(), "strip");
        d.set_settings(true);
        capture(d.window(), "settings");
        d.set_settings(false);
        s.theme = 2;
        configure(&d, &strip, &s, false);
        capture(d.window(), "night");
        d.set_about(true);
        capture(d.window(), "about");
        slint::quit_event_loop().unwrap();
    });
    slint::run_event_loop()
}
