//! Only the Slint UI thread owns the hidden Win32 window and the notification icon.
//! Winit dispatches its messages. Defer actions to avoid borrowing UI state from a nested menu loop.
use desktop_ui::{self as ui, Dashboard, Strip};
use raw_window_handle::{HasWindowHandle, RawWindowHandle};
use slint::ComponentHandle;
use std::{
    mem::size_of,
    ptr::{null, null_mut},
    sync::OnceLock,
    thread,
    time::Duration,
};
use windows_sys::{
    Win32::{
        Foundation::*,
        Graphics::Gdi::*,
        System::{
            LibraryLoader::GetModuleHandleW, Registry::*, SystemInformation::GetLocalTime,
            Threading::CreateMutexW,
        },
        UI::{Shell::*, WindowsAndMessaging::*},
    },
    core::w,
};
const CLASS: *const u16 = w!("PerformanceStatus.Win32.Shell.1");
const CALLBACK: u32 = WM_APP + 71;
const RESTORE: u32 = WM_APP + 72;
static TASKBAR: OnceLock<u32> = OnceLock::new();

fn wide(s: &str) -> Vec<u16> {
    s.encode_utf16().chain([0]).collect()
}
pub fn alert(msg: &str) {
    unsafe {
        MessageBoxW(
            null_mut(),
            wide(msg).as_ptr(),
            w!("Performance Status"),
            MB_OK | MB_ICONINFORMATION,
        );
    }
}
pub struct Instance(HANDLE);
impl Drop for Instance {
    fn drop(&mut self) {
        unsafe {
            CloseHandle(self.0);
        }
    }
}
impl Instance {
    pub fn acquire() -> Result<Option<Self>, String> {
        unsafe {
            let m = CreateMutexW(null(), 0, w!("Local\\PerformanceStatus.Windows.1"));
            if m.is_null() {
                return Err("无法创建当前会话的应用锁".into());
            }
            let result = GetLastError();
            let guard = Self(m);
            if result != ERROR_ALREADY_EXISTS {
                return Ok(Some(guard));
            }
            for _ in 0..40 {
                let existing = FindWindowW(CLASS, null());
                if !existing.is_null() {
                    if PostMessageW(existing, RESTORE, 0, 0) != 0 {
                        return Ok(None);
                    }
                    break;
                }
                thread::sleep(Duration::from_millis(50));
            }
            Err("已有实例正在启动或退出，请稍后再试。".into())
        }
    }
}
fn post(action: i32) {
    let _ = slint::invoke_from_event_loop(move || super::dispatch(action, 0));
}
fn menu(owner: HWND) {
    unsafe {
        let popup = CreatePopupMenu();
        if popup.is_null() {
            post(ui::SHOW);
            return;
        }
        for (id, name) in [
            (1, "打开本机性能"),
            (2, "显示或隐藏浮条"),
            (3, "显示设置"),
            (5, "关于 Performance Status"),
            (4, "完全退出"),
        ] {
            if id == 4 {
                AppendMenuW(popup, MF_SEPARATOR, 0, null());
            }
            AppendMenuW(popup, MF_STRING, id, wide(name).as_ptr());
        }
        let mut point = POINT::default();
        GetCursorPos(&mut point);
        SetForegroundWindow(owner);
        let command = TrackPopupMenu(
            popup,
            TPM_RETURNCMD | TPM_RIGHTBUTTON,
            point.x,
            point.y,
            0,
            owner,
            null(),
        );
        PostMessageW(owner, WM_NULL, 0, 0);
        DestroyMenu(popup);
        match command {
            1 => post(ui::SHOW),
            2 => post(ui::PIN),
            3 => post(ui::SHOW_SETTINGS),
            4 => post(ui::QUIT),
            5 => post(ui::ABOUT),
            _ => {}
        }
    }
}
unsafe extern "system" fn proc(hwnd: HWND, msg: u32, wp: WPARAM, lp: LPARAM) -> LRESULT {
    if msg != 0 && TASKBAR.get() == Some(&msg) {
        post(ui::TRAY_READY);
        return 0;
    }
    match msg {
        CALLBACK => match lp as u32 {
            WM_LBUTTONUP | WM_LBUTTONDBLCLK => post(ui::SHOW),
            WM_RBUTTONUP | WM_CONTEXTMENU => menu(hwnd),
            _ => {}
        },
        RESTORE => post(ui::SHOW),
        WM_DISPLAYCHANGE | WM_SETTINGCHANGE => post(ui::DISPLAY_CHANGE),
        WM_POWERBROADCAST => {
            if matches!(
                wp as u32,
                PBT_APMRESUMEAUTOMATIC | PBT_APMRESUMESUSPEND | PBT_APMSUSPEND
            ) {
                post(ui::RESUME)
            }
            return 1;
        }
        WM_ENDSESSION if wp != 0 => post(ui::QUIT),
        WM_CLOSE => post(ui::QUIT),
        _ => return unsafe { DefWindowProcW(hwnd, msg, wp, lp) },
    }
    0
}
pub struct Tray {
    data: NOTIFYICONDATAW,
    pub ready: bool,
}
impl Tray {
    pub fn create() -> Result<Self, String> {
        unsafe {
            let module = GetModuleHandleW(null());
            let class = WNDCLASSW {
                lpfnWndProc: Some(proc),
                hInstance: module,
                lpszClassName: CLASS,
                ..Default::default()
            };
            if RegisterClassW(&class) == 0 {
                return Err("无法注册系统事件窗口".into());
            }
            TASKBAR.get_or_init(|| RegisterWindowMessageW(w!("TaskbarCreated")));
            // A top-level window receives Explorer and power broadcasts. HWND_MESSAGE would not.
            let hwnd = CreateWindowExW(
                WS_EX_TOOLWINDOW,
                CLASS,
                null(),
                WS_POPUP,
                0,
                0,
                0,
                0,
                null_mut(),
                null_mut(),
                module,
                null(),
            );
            if hwnd.is_null() {
                return Err("无法创建系统事件窗口".into());
            }
            let icon = LoadIconW(module, 1usize as _);
            let mut tray = Self {
                data: NOTIFYICONDATAW {
                    cbSize: size_of::<NOTIFYICONDATAW>() as u32,
                    hWnd: hwnd,
                    uID: 1,
                    uFlags: NIF_MESSAGE | NIF_TIP | NIF_ICON,
                    uCallbackMessage: CALLBACK,
                    hIcon: if icon.is_null() {
                        LoadIconW(null_mut(), IDI_APPLICATION)
                    } else {
                        icon
                    },
                    ..Default::default()
                },
                ready: false,
            };
            tray.set_tip("Performance Status · 点击打开，右键操作");
            tray.register();
            Ok(tray)
        }
    }
    pub fn register(&mut self) {
        self.ready = unsafe {
            Shell_NotifyIconW(NIM_ADD, &self.data) != 0
                || Shell_NotifyIconW(NIM_MODIFY, &self.data) != 0
        };
    }
    pub fn set_tip(&mut self, text: &str) {
        let mut tip = [0; 128];
        for (out, c) in tip[..127].iter_mut().zip(text.encode_utf16()) {
            *out = c
        }
        if self.data.szTip == tip {
            return;
        }
        self.data.szTip = tip;
        if self.ready {
            let mut diff = self.data;
            diff.uFlags = NIF_TIP;
            if unsafe { Shell_NotifyIconW(NIM_MODIFY, &diff) } == 0 {
                self.register();
            }
        }
    }
}
impl Drop for Tray {
    fn drop(&mut self) {
        unsafe {
            Shell_NotifyIconW(NIM_DELETE, &self.data);
            DestroyWindow(self.data.hWnd);
        }
    }
}
pub fn dark() -> bool {
    let mut light = 1u32;
    let mut len = 4;
    unsafe {
        RegGetValueW(
            HKEY_CURRENT_USER,
            w!("Software\\Microsoft\\Windows\\CurrentVersion\\Themes\\Personalize"),
            w!("AppsUseLightTheme"),
            RRF_RT_REG_DWORD,
            null_mut(),
            std::ptr::from_mut(&mut light).cast(),
            &mut len,
        );
    }
    light == 0
}
pub fn clock() -> String {
    let mut t = SYSTEMTIME::default();
    unsafe {
        GetLocalTime(&mut t);
    }
    format!(
        "更新于 {:02}:{:02}:{:02}   ·   约 1 秒刷新",
        t.wHour, t.wMinute, t.wSecond
    )
}
fn handle(window: &slint::Window) -> Option<HWND> {
    let handle = window.window_handle();
    if let RawWindowHandle::Win32(raw) = handle.window_handle().ok()?.as_raw() {
        Some(raw.hwnd.get() as HWND)
    } else {
        None
    }
}
pub fn front(d: &Dashboard) {
    d.window().set_minimized(false);
    if let Some(h) = handle(d.window()) {
        unsafe {
            SetForegroundWindow(h);
        }
    }
}
pub fn dashboard_live(d: &Dashboard) -> bool {
    if !d.window().is_visible() || d.window().is_minimized() {
        return false;
    }
    // Only skip when a maximized opaque foreground window fully contains ours.
    // Unknown cases keep drawing (multiple monitors, translucent windows).
    let Some(h) = handle(d.window()) else {
        return true;
    };
    unsafe {
        let fg = GetForegroundWindow();
        if fg.is_null()
            || fg == h
            || IsZoomed(fg) == 0
            || IsWindowVisible(fg) == 0
            || GetWindowLongW(fg, GWL_EXSTYLE) as u32 & (WS_EX_LAYERED | WS_EX_TRANSPARENT) != 0
        {
            return true;
        }
        let (mut a, mut b) = (RECT::default(), RECT::default());
        if GetWindowRect(h, &mut a) == 0 || GetWindowRect(fg, &mut b) == 0 {
            return true;
        }
        !(a.left >= b.left && a.top >= b.top && a.bottom <= b.bottom && a.right <= b.right)
    }
}
pub fn place(s: &Strip, desired: Option<(i32, i32)>) {
    let (x, y) = desired.unwrap_or((0, 0));
    let mut info = MONITORINFO {
        cbSize: size_of::<MONITORINFO>() as u32,
        ..Default::default()
    };
    unsafe {
        if GetMonitorInfoW(
            MonitorFromPoint(POINT { x, y }, MONITOR_DEFAULTTONEAREST),
            &mut info,
        ) == 0
        {
            return;
        }
        if let Some(h) = handle(s.window()) {
            let style = GetWindowLongW(h, GWL_EXSTYLE) as u32;
            SetWindowLongW(
                h,
                GWL_EXSTYLE,
                ((style | WS_EX_TOOLWINDOW) & !WS_EX_APPWINDOW) as i32,
            );
        }
    }
    let rect = info.rcWork;
    let size = s.window().size();
    let right = (rect.right - size.width as i32).max(rect.left);
    let bottom = (rect.bottom - size.height as i32).max(rect.top);
    let (x, y) = desired.unwrap_or((right - 16, rect.top + 16));
    s.window().set_position(slint::PhysicalPosition::new(
        x.clamp(rect.left, right),
        y.clamp(rect.top, bottom),
    ));
}
