slint::include_modules!();
use metrics_core::{ALL, Frame, Metric, Settings, rate, space};
use slint::{Color, ComponentHandle, ModelRc, SharedString};
use std::{fmt::Write, time::Duration};

pub const QUIT: i32 = 0;
pub const PIN: i32 = 1;
pub const HIDE: i32 = 2;
pub const RESET_POSITION: i32 = 10;
pub const SHOW: i32 = 11;
pub const SHOW_SETTINGS: i32 = 12;
pub const RESUME: i32 = 13;
pub const ABOUT: i32 = 14;
pub const DISPLAY_CHANGE: i32 = 15;
pub const FOLD: i32 = 16;
pub const TRAY_READY: i32 = 17;
pub fn change(s: &mut Settings, code: i32, arg: usize) {
    match code {
        PIN => {
            s.floating = !s.floating;
            s.folded = false
        }
        3 => {
            if let Some(item) = ALL.get(arg) {
                s.toggle(*item)
            }
        }
        4 => s.columns = arg,
        5 => s.theme = arg,
        6 => s.zoom = arg,
        7 => s.accent = arg,
        8 => s.eco = !s.eco,
        9 => s.charts = !s.charts,
        RESET_POSITION => s.position = None,
        FOLD => s.folded = !s.folded,
        _ => {}
    }
    s.validate()
}
fn colors(dark: bool) -> Vec<Color> {
    let rgb = if dark {
        [0x78baff, 0x42e5cb, 0xc6a3ff, 0xffc270, 0xff96bd, 0x81daa3]
    } else {
        [0x155ed1, 0x03796f, 0x7743c0, 0xae510e, 0xb02165, 0x167344]
    };
    rgb.into_iter()
        .map(|n| Color::from_argb_encoded(0xff000000 | n))
        .collect()
}
pub fn configure(d: &Dashboard, strip: &Strip, s: &Settings, system_dark: bool) {
    let night = s.theme == 2 || (s.theme == 0 && system_dark);
    let accents = colors(night);
    for palette in [d.global::<Palette>(), strip.global::<Palette>()] {
        palette.set_night(night);
        palette.set_accent(accents[s.accent]);
    }
    d.set_accents(accents.as_slice().into());
    d.set_accent_index(s.accent as i32);
    d.set_pin(s.floating);
    d.set_graphs(s.charts);
    d.set_eco(s.eco);
    d.set_mode(s.theme as i32);
    d.set_cols(s.columns as i32);
    d.set_zoom(s.zoom as i32);
    strip.set_cols(s.columns as i32);
    strip.set_point_size([12., 14., 16.][s.zoom]);
    strip.set_folded(s.folded);
    strip.set_graphs(s.charts);
}
fn peak(f: &Frame, m: Metric, paired: bool) -> f64 {
    if m.percent() {
        return 100.;
    }
    let idx = m as usize;
    let first = if paired { idx & !1 } else { idx };
    let last = if paired { idx | 1 } else { idx };
    f.history
        .iter()
        .flat_map(|(_, r)| r[first..=last].iter())
        .filter_map(|r| r.number())
        .fold(1., f64::max)
}
fn path(f: &Frame, m: Metric, max: f64) -> SharedString {
    let mut out = String::with_capacity(950);
    let mut prev = None;
    for &(time, values) in &f.history {
        let age = f.at.saturating_sub(time).as_secs_f64();
        if age > 60.0 {
            continue;
        }
        let Some(v) = values[m as usize].number() else {
            prev = None;
            continue;
        };
        let connected = prev.is_some_and(|p| time.saturating_sub(p) <= Duration::from_millis(1600));
        let x = 360. - age * 6.;
        let y = 77. - (v / max).clamp(0., 1.) * 74.;
        let _ = write!(out, "{}{x:.1} {y:.1} ", if connected { 'L' } else { 'M' });
        prev = Some(time);
    }
    out.into()
}
fn tile(f: &Frame, m: Metric, s: &Settings, mini: bool) -> Tile {
    let idx = m as usize;
    let value = f.values[idx];
    let max = peak(f, m, !mini);
    let title = if mini {
        ["CPU", "内存", "读", "写", "收", "发"][idx]
    } else {
        m.name()
    };
    let note = if m == Metric::Memory {
        f.memory
            .map(|c| {
                format!(
                    "{:.2} / {:.2} GiB",
                    c.used() as f64 / 1073741824.,
                    c.total as f64 / 1073741824.
                )
            })
            .unwrap_or_default()
    } else if m == Metric::Cpu {
        "全部逻辑处理器".to_string()
    } else {
        String::new()
    };
    let scale = if m.percent() {
        "0 – 100%".into()
    } else {
        format!("0 – {}", rate(max))
    };
    Tile {
        index: idx as i32,
        title: title.into(),
        value: value.text(m).into(),
        valid: value.number().is_some(),
        note: note.into(),
        line: if !mini || s.charts {
            path(f, m, max)
        } else {
            Default::default()
        },
        scale: scale.into(),
        selected: s.items.contains(&m),
    }
}
pub fn dashboard(d: &Dashboard, s: &Settings, f: &Frame, stamp: &str) {
    let tiles: Vec<_> = ALL.into_iter().map(|m| tile(f, m, s, false)).collect();
    let chosen: Vec<_> = s.items.iter().map(|&m| tiles[m as usize].clone()).collect();
    d.set_tiles(ModelRc::from(tiles.as_slice()));
    d.set_chosen(chosen.as_slice().into());
    d.set_stamp(stamp.into());
    d.set_volume(if f.volume.is_empty() {
        "系统卷".into()
    } else {
        format!("系统卷 {}", f.volume.trim_end_matches('\\')).into()
    });
    if let Some((_, cap)) = f.capacity {
        d.set_space(format!("已用 {}   可用 {}", space(cap.used()), space(cap.free)).into());
        d.set_fraction((cap.percent() / 100.) as f32);
    } else {
        d.set_space(if f.seq < 3 {
            "正在读取空间…".into()
        } else {
            "空间不可用".into()
        });
        d.set_fraction(0.);
    }
    d.set_drive(f.drive.map_or_else(
        || "所在整盘 · 暂未确认物理设备".into(),
        |id| format!("所在整盘 · 磁盘 {id}").into(),
    ));
}
pub fn floating(strip: &Strip, s: &Settings, f: &Frame) {
    let cells: Vec<_> = s.items.iter().map(|&m| tile(f, m, s, true)).collect();
    strip.set_cells(cells.as_slice().into());
}

#[cfg(test)]
mod tests {
    use super::*;
    use metrics_core::Reading;

    #[test]
    fn plot_does_not_bridge_missing_or_delayed_samples() {
        let mut f = Frame::default();
        for i in [0, 1, 2, 3, 7, 8] {
            f.values[0] = if i == 2 {
                Reading::Failed
            } else {
                Reading::Value(35.)
            };
            f.append(Duration::from_secs(i));
        }
        let commands = path(&f, Metric::Cpu, 100.);
        assert_eq!(commands.matches('M').count(), 3);
        assert_eq!(commands.matches('L').count(), 2);
    }

    #[test]
    fn speed_axes_share_a_scale_only_in_the_main_panel() {
        let mut f = Frame::default();
        f.values[2] = Reading::Value(150.);
        f.values[3] = Reading::Value(2500.);
        f.append(Duration::ZERO);
        assert_eq!(peak(&f, Metric::Read, true), 2500.);
        assert_eq!(peak(&f, Metric::Read, false), 150.);
        assert_eq!(peak(&f, Metric::Cpu, true), 100.);
    }

    #[test]
    fn folding_does_not_remove_user_choices() {
        let mut s = Settings::default();
        change(&mut s, PIN, 0);
        change(&mut s, 3, 5);
        change(&mut s, FOLD, 0);
        assert!(s.floating && s.folded);
        assert_eq!(s.items, [Metric::Cpu, Metric::Memory, Metric::Send]);
        change(&mut s, PIN, 0);
        change(&mut s, PIN, 0);
        assert!(s.floating && !s.folded && s.eco);
    }
}
