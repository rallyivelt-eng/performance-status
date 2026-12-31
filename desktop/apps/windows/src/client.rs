use super::native::{self, Tray};
use desktop_ui::{self as ui, Dashboard, Strip};
use metrics_core::{Frame, Metric, Settings};
use slint::ComponentHandle;
use std::{
    cell::RefCell,
    fs,
    os::windows::ffi::OsStrExt,
    path::PathBuf,
    rc::{Rc, Weak},
    time::Duration,
};
use windows_source::Monitor;
use windows_sys::Win32::Storage::FileSystem::{
    MOVEFILE_REPLACE_EXISTING, MOVEFILE_WRITE_THROUGH, MoveFileExW,
};
const NORMAL: &str = "仅在此设备上采样   ·   最近 60 秒   ·   关闭窗口后仍在托盘运行";
const NO_TRAY: &str = "托盘不可用，已保留主窗口。点击「收至托盘」重试。";

fn load() -> (Settings, Option<PathBuf>) {
    let Some(base) = std::env::var_os("LOCALAPPDATA") else {
        return (Settings::default(), None);
    };
    let path = PathBuf::from(base)
        .join("PerformanceStatus")
        .join("settings.json");
    match fs::read(&path) {
        Ok(data) => {
            if let Ok(mut s) = serde_json::from_slice::<Settings>(&data)
                && s.version == 1
            {
                s.validate();
                (s, Some(path))
            } else {
                (Settings::default(), None)
            }
        }
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => (Settings::default(), Some(path)),
        Err(_) => (Settings::default(), None),
    }
}
fn save(path: &std::path::Path, s: &Settings) -> std::io::Result<()> {
    fs::create_dir_all(path.parent().unwrap())?;
    let tmp = path.with_extension("tmp");
    fs::write(&tmp, serde_json::to_vec_pretty(s)?)?;
    let wide = |p: &std::path::Path| p.as_os_str().encode_wide().chain([0]).collect::<Vec<u16>>();
    if unsafe {
        MoveFileExW(
            wide(&tmp).as_ptr(),
            wide(path).as_ptr(),
            MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH,
        )
    } == 0
    {
        return Err(std::io::Error::last_os_error());
    }
    Ok(())
}
thread_local! {static APP:RefCell<Weak<Controller>>=const {RefCell::new(Weak::new())};}
struct State {
    prefs: Settings,
    path: Option<PathBuf>,
    tray: Tray,
    monitor: Monitor,
    latest: Option<Frame>,
    dark: bool,
    live: bool,
    dirty: bool,
}
struct Controller {
    main: Dashboard,
    strip: Strip,
    state: RefCell<State>,
}
pub fn dispatch(code: i32, arg: i32) {
    if let Some(app) = APP.with(|a| a.borrow().upgrade()) {
        app.act(code, arg);
    }
}
impl Controller {
    fn restore(&self, settings: bool) {
        self.main.set_about(false);
        self.main.set_settings(settings);
        if let Err(e) = self.main.show() {
            native::alert(&e.to_string());
            return;
        }
        native::front(&self.main);
        self.tick(true);
    }
    fn store(&self) {
        let mut s = self.state.borrow_mut();
        if !s.dirty {
            return;
        }
        if !s.path.as_ref().is_some_and(|p| save(p, &s.prefs).is_ok()) {
            self.main.set_notice("未保存设置，已有文件将保留。".into());
        }
        s.dirty = false;
    }
    fn apply(&self, place: bool) {
        let (p, dark) = {
            let s = self.state.borrow();
            (s.prefs.clone(), s.dark)
        };
        ui::configure(&self.main, &self.strip, &p, dark);
        if p.floating {
            if !self.strip.window().is_visible()
                && let Err(e) = self.strip.show()
            {
                self.main.set_notice(format!("无法打开浮条 · {e}").into());
                return;
            }
            if place {
                let weak = self.strip.as_weak();
                slint::Timer::single_shot(Duration::from_millis(60), move || {
                    if let Some(strip) = weak.upgrade() {
                        native::place(&strip, p.position);
                    }
                });
            }
        } else if self.strip.window().is_visible() {
            let _ = self.strip.hide();
        }
        self.tick(true);
        self.store();
    }
    fn act(&self, code: i32, arg: i32) {
        match code {
            ui::QUIT => {
                self.store();
                let _ = slint::quit_event_loop();
            }
            ui::ABOUT => {
                self.restore(false);
                self.main.set_about(true);
            }
            ui::SHOW | ui::SHOW_SETTINGS => self.restore(code == ui::SHOW_SETTINGS),
            ui::HIDE => {
                let notify = {
                    let mut s = self.state.borrow_mut();
                    if !s.tray.ready {
                        s.tray.register();
                    }
                    if !s.tray.ready {
                        self.main.set_notice(NO_TRAY.into());
                        return;
                    }
                    !s.prefs.notified
                };
                if notify {
                    native::alert(
                        "主窗口将收至系统托盘，继续监控。\n点击托盘图标或再次启动可恢复。右击图标可完全退出。",
                    );
                    let mut s = self.state.borrow_mut();
                    s.prefs.notified = true;
                    s.dirty = true;
                }
                if self.state.borrow().tray.ready {
                    let _ = self.main.hide();
                    self.tick(true);
                    self.store();
                }
            }
            ui::RESUME => {
                self.state.borrow().monitor.reset();
                self.tick(true);
            }
            ui::TRAY_READY => {
                self.state.borrow_mut().tray.register();
                if !self.state.borrow().tray.ready {
                    self.main.set_notice(NO_TRAY.into());
                    self.restore(false);
                } else {
                    self.main.set_notice(NORMAL.into());
                }
            }
            ui::DISPLAY_CHANGE => {
                self.state.borrow_mut().dark = native::dark();
                self.apply(true);
            }
            _ => {
                let mut s = self.state.borrow_mut();
                ui::change(&mut s.prefs, code, arg as usize);
                s.dirty = true;
                drop(s);
                self.apply(true);
            }
        }
    }
    fn tick(&self, forced: bool) {
        let live = native::dashboard_live(&self.main);
        let mut s = self.state.borrow_mut();
        let force = forced || live != s.live;
        s.live = live;
        s.monitor
            .set_capacity(live && !self.main.get_settings() && !self.main.get_about());
        let visible = s.prefs.floating && !s.prefs.folded;
        if !forced && s.prefs.floating && self.strip.window().is_visible() {
            let pos = self.strip.window().position();
            let pair = Some((pos.x, pos.y));
            if pair != s.prefs.position {
                s.prefs.position = pair;
                s.dirty = true;
            } else if s.dirty {
                drop(s);
                self.store();
                s = self.state.borrow_mut();
            }
        }
        if !live && !visible && s.prefs.eco {
            s.tray.set_tip("Performance Status · 点击打开，右键操作");
        } else {
            let f = s.monitor.latest();
            let skip = !force
                && !live
                && s.latest
                    .as_ref()
                    .is_some_and(|prev| !f.needs_refresh(prev, s.prefs.eco, &s.prefs.items));
            if skip {
                return;
            }
            if live && ((!self.main.get_settings() && !self.main.get_about()) || force) {
                ui::dashboard(&self.main, &s.prefs, &f, &native::clock());
            }
            if visible {
                ui::floating(&self.strip, &s.prefs, &f);
            }
            if !s.prefs.eco {
                let tip = format!(
                    "CPU {} · 内存 {}",
                    f.values[0].text(Metric::Cpu),
                    f.values[1].text(Metric::Memory)
                );
                s.tray.set_tip(&tip);
            } else {
                s.tray.set_tip("Performance Status · 点击打开，右键操作");
            }
            s.latest = Some(f);
        }
        if !s.tray.ready && !self.main.window().is_visible() {
            drop(s);
            self.main.set_notice(NO_TRAY.into());
            self.restore(false);
        }
    }
}

pub fn run() -> Result<(), Box<dyn std::error::Error>> {
    let Some(_guard) = native::Instance::acquire()? else {
        return Ok(());
    };
    let main = Dashboard::new()?;
    let strip = Strip::new()?;
    let (prefs, path) = load();
    let tray = Tray::create()?;
    main.set_notice(
        if !tray.ready {
            NO_TRAY
        } else if path.is_none() {
            "设置文件不可读或版本不支持，保留原文件。"
        } else {
            NORMAL
        }
        .into(),
    );
    let app = Rc::new(Controller {
        main,
        strip,
        state: RefCell::new(State {
            prefs,
            path,
            tray,
            monitor: Monitor::start(),
            latest: None,
            dark: native::dark(),
            live: true,
            dirty: false,
        }),
    });
    APP.with(|a| *a.borrow_mut() = Rc::downgrade(&app));
    app.main.on_action(dispatch);
    let weak = Rc::downgrade(&app);
    app.main.on_swap(move |i, j| {
        if let Some(app) = weak.upgrade() {
            let mut s = app.state.borrow_mut();
            s.prefs.swap(i as usize, j as usize);
            s.dirty = true;
            drop(s);
            app.apply(false);
        }
    });
    app.main.window().on_close_requested(|| {
        let _ = slint::invoke_from_event_loop(|| dispatch(ui::HIDE, 0));
        slint::CloseRequestResponse::KeepWindowShown
    });
    app.strip.window().on_close_requested(|| {
        let _ = slint::invoke_from_event_loop(|| dispatch(ui::PIN, 0));
        slint::CloseRequestResponse::KeepWindowShown
    });
    app.strip.on_fold(|| dispatch(ui::FOLD, 0));
    app.strip.on_open(|| dispatch(ui::SHOW, 0));
    app.main.show()?;
    app.apply(true);
    let timer = slint::Timer::default();
    timer.start(slint::TimerMode::Repeated, Duration::from_secs(1), {
        let weak = Rc::downgrade(&app);
        move || {
            if let Some(app) = weak.upgrade() {
                app.tick(false)
            }
        }
    });
    slint::run_event_loop_until_quit()?;
    timer.stop();
    app.store();
    Ok(())
}
