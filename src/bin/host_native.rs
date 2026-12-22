//! TailDesk native host-only binary.
//!
//! A single self-contained Windows x64 exe: no Flutter, no sibling DLLs, no
//! runtime extraction, no log files. It runs the controlled-side RustDesk
//! server in-process (tailcat is statically linked) and shows a minimal Win32
//! window with the connection address, the device ID, the one-time password
//! and two buttons: refresh password / exit.
//!
//! Disk footprint: nothing next to the exe. Because parts of the core config
//! and tailcat's Go tunnel insist on a file path, a throwaway state directory
//! `%TEMP%\taildesk_native_<pid>` is created for the lifetime of the process
//! and removed on exit (stale ones from crashed runs are removed at startup).
//! Every launch is therefore a brand-new device: new ID, new address/key, new
//! one-time password.

#![cfg_attr(windows, windows_subsystem = "windows")]

#[cfg(not(windows))]
fn main() {}

#[cfg(windows)]
fn main() {
    imp::main();
}

#[cfg(windows)]
mod imp {
    use std::ffi::c_void;
    use std::path::{Path, PathBuf};
    use std::sync::atomic::{AtomicBool, Ordering};
    use std::sync::{Mutex, OnceLock};
    use std::time::Duration;

    use hbb_common::config::Config;
    use hbb_common::log;
    use windows::core::{w, PCWSTR};
    use windows::Win32::Foundation::{CloseHandle, COLORREF, HINSTANCE, HWND, LPARAM, LRESULT, WPARAM};
    use windows::Win32::Graphics::Gdi::{
        CreateFontW, GetSysColor, GetSysColorBrush, SetBkColor, SetBkMode, SetTextColor, UpdateWindow,
        CLEARTYPE_QUALITY, CLIP_DEFAULT_PRECIS, COLOR_BTNFACE, COLOR_WINDOW, COLOR_WINDOWTEXT, DEFAULT_CHARSET,
        FF_DONTCARE, FW_BOLD, FW_NORMAL, FW_SEMIBOLD, HDC, HFONT, OPAQUE, OUT_DEFAULT_PRECIS, TRANSPARENT,
    };
    use windows::Win32::System::LibraryLoader::GetModuleHandleW;
    use windows::Win32::System::Threading::{OpenProcess, PROCESS_QUERY_LIMITED_INFORMATION};
    use windows::Win32::UI::WindowsAndMessaging::{
        CreateWindowExW, DefWindowProcW, DestroyWindow, DispatchMessageW, GetMessageW, KillTimer, LoadCursorW,
        LoadIconW, MessageBoxW, PostQuitMessage, RegisterClassExW, SendMessageW, SetTimer, SetWindowTextW,
        ShowWindow, TranslateMessage, BN_CLICKED, BS_DEFPUSHBUTTON, CS_HREDRAW, CS_VREDRAW, CW_USEDEFAULT,
        ES_AUTOHSCROLL, ES_AUTOVSCROLL, ES_CENTER,
        ES_MULTILINE, ES_READONLY, HMENU, IDC_ARROW, IDI_APPLICATION, MB_ICONERROR, MB_OK, MSG, SW_SHOW,
        WM_CLOSE, WM_COMMAND, WM_CREATE, WM_CTLCOLORSTATIC, WM_DESTROY, WM_TIMER, WNDCLASSEXW, WS_CAPTION,
        WS_CHILD, WS_EX_CLIENTEDGE, WS_MINIMIZEBOX, WS_SYSMENU, WS_TABSTOP, WS_VISIBLE, WINDOW_EX_STYLE,
        WINDOW_STYLE,
    };

    const TIMER_ID: usize = 1;
    const ID_REFRESH: usize = 101;
    const ID_EXIT: usize = 102;
    const CLASS_NAME: PCWSTR = w!("TailDeskHostNativeWindow");
    static EXITING: AtomicBool = AtomicBool::new(false);
    static DEVICE_ID: OnceLock<String> = OnceLock::new();

    #[derive(Clone, Copy)]
    struct Handles {
        addr: isize,
        id: isize,
        pass: isize,
        status: isize,
        hint: isize,
        title: isize,
        subtitle: isize,
        label_addr: isize,
        label_id: isize,
        label_pass: isize,
        note: isize,
    }

    impl Handles {
        const fn new() -> Self {
            Self {
                addr: 0,
                id: 0,
                pass: 0,
                status: 0,
                hint: 0,
                title: 0,
                subtitle: 0,
                label_addr: 0,
                label_id: 0,
                label_pass: 0,
                note: 0,
            }
        }
    }

    struct LastUi {
        addr: Option<String>,
        id: Option<String>,
        pass: Option<String>,
        status: Option<String>,
    }

    impl LastUi {
        const fn new() -> Self {
            Self {
                addr: None,
                id: None,
                pass: None,
                status: None,
            }
        }
    }

    static HANDLES: Mutex<Handles> = Mutex::new(Handles::new());
    static LAST_UI: Mutex<LastUi> = Mutex::new(LastUi::new());

    extern "C" {
        /// Go runtime entry point for `-buildmode=c-archive`. The Go linker
        /// normally wires this as a `.ctors` global constructor, which MSVC's
        /// linker ignores; calling it explicitly once starts the Go runtime so
        /// the statically linked tailcat functions become callable.
        fn _rt0_amd64_windows_lib();
    }

    fn go_runtime_init() {
        static ONCE: std::sync::Once = std::sync::Once::new();
        ONCE.call_once(|| unsafe { _rt0_amd64_windows_lib() });
    }

    // ------------------------------------------------------------------ state

    struct Ephemeral {
        root: PathBuf,
        owner: bool,
    }

    impl Ephemeral {
        fn cleanup(&self) {
            if !self.owner {
                return;
            }
            for _ in 0..15 {
                match std::fs::remove_dir_all(&self.root) {
                    Ok(()) => return,
                    Err(e) if e.kind() == std::io::ErrorKind::NotFound => return,
                    Err(_) => std::thread::sleep(Duration::from_millis(80)),
                }
            }
        }
    }

    fn process_alive(pid: u32) -> bool {
        unsafe {
            match OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, false, pid) {
                Ok(h) => {
                    let _ = CloseHandle(h);
                    true
                }
                // Access denied still means the PID exists (owned by someone else).
                Err(e) if e.code().0 as u32 == 0x8007_0005 => true,
                Err(_) => false,
            }
        }
    }

    fn cleanup_stale(base: &Path) {
        let Ok(rd) = std::fs::read_dir(base) else {
            return;
        };
        for entry in rd.flatten() {
            let name = entry.file_name();
            let Some(name) = name.to_str() else { continue };
            let Some(pid_str) = name.strip_prefix("taildesk_native_") else {
                continue;
            };
            let Ok(pid) = pid_str.parse::<u32>() else {
                continue;
            };
            if pid == std::process::id() || process_alive(pid) {
                continue;
            }
            let _ = std::fs::remove_dir_all(entry.path());
        }
    }

    /// Redirect config / keys / temp state to a throwaway directory under the
    /// system temp dir. Must run before any `Config` access.
    fn init_ephemeral_state() -> Result<Ephemeral, String> {
        let inherited = std::env::var_os("TAILDESK_NATIVE_STATE_DIR");
        let owner = inherited.is_none();
        let root = if let Some(dir) = inherited {
            PathBuf::from(dir)
        } else {
            let base = std::env::temp_dir();
            cleanup_stale(&base);
            let root = base.join(format!("taildesk_native_{}", std::process::id()));
            std::fs::create_dir_all(&root).map_err(|e| format!("无法创建临时状态目录 {}：{e}", root.display()))?;
            std::env::set_var("TAILDESK_NATIVE_STATE_DIR", &root);
            // Anything in the core that still asks for a temp path stays inside our folder.
            std::env::set_var("TMP", &root);
            std::env::set_var("TEMP", &root);
            root
        };
        std::fs::create_dir_all(&root).map_err(|e| format!("无法创建临时状态目录 {}：{e}", root.display()))?;
        *hbb_common::config::APP_NAME.write().unwrap() = taildesk::tailcat::APP_NAME.to_owned();
        Config::set_portable_dir(Some(root.clone()));
        Ok(Ephemeral { root, owner })
    }

    fn show_error(text: &str) {
        let t = wide(text);
        let c = wide("TailDesk 被控端");
        unsafe {
            let _ = MessageBoxW(None, PCWSTR(t.as_ptr()), PCWSTR(c.as_ptr()), MB_OK | MB_ICONERROR);
        }
    }

    // ------------------------------------------------------------------ entry

    pub fn main() {
        // Zero logging: no logger is installed and the global max level is Off,
        // so every `log::*!` in the core is a no-op and no log directory/file is
        // ever created. `hbb_common::init_log` is deliberately NOT called.
        log::set_max_level(log::LevelFilter::Off);
        let args: Vec<String> = std::env::args().collect();
        let is_cm = args.iter().skip(1).any(|a| a == "--cm");

        let state = match init_ephemeral_state() {
            Ok(s) => s,
            Err(e) => {
                show_error(&format!("TailDesk 被控端初始化失败：\n{e}"));
                return;
            }
        };

        // Bring up the statically linked Go runtime (tailcat) once per process.
        go_runtime_init();

        if is_cm {
            // Spawned by the server as `current_exe --cm`: act as the headless
            // connection manager (talks to the server over the `_cm` IPC pipe).
            // Never opens a window and never deletes the parent's state dir.
            taildesk::native_host::run_headless_cm();
            return;
        }

        let code = run_host();
        state.cleanup();
        std::process::exit(code);
    }

    fn run_host() -> i32 {
        if !taildesk::common::global_init() {
            show_error("核心初始化失败（global_init）。");
            return 1;
        }
        let _ = taildesk::platform::windows::bootstrap();

        // Force host mode for this run: fresh temp config has no stop-service,
        // and a persisted one from a previous session (if any) is cleared.
        Config::set_option(
            base::config::keys::OPTION_STOP_SERVICE.to_owned(),
            String::new(),
        );
        Config::set_option(
            base::config::keys::OPTION_TAILDESK_HOST_MODE.to_owned(),
            "host".to_owned(),
        );

        // Generate the one-time password / device ID deterministically early.
        let _ = DEVICE_ID.get_or_init(|| Config::get_id());

        if let Err(e) = std::thread::Builder::new()
            .name("taildesk-server".to_owned())
            .spawn(|| taildesk::native_host::run_host_server())
        {
            show_error(&format!("无法启动被控服务线程：{e}"));
            return 1;
        }

        match run_window() {
            Ok(()) => 0,
            Err(e) => {
                show_error(&format!("窗口创建失败：{e}"));
                1
            }
        }
    }

    // ------------------------------------------------------------------ window

    fn wide(s: &str) -> Vec<u16> {
        s.encode_utf16().chain(std::iter::once(0)).collect()
    }

    fn module_hinstance() -> HINSTANCE {
        unsafe { GetModuleHandleW(None).map(|m| HINSTANCE(m.0)).unwrap_or_default() }
    }

    fn hwnd_from(v: isize) -> HWND {
        HWND(v as *mut c_void)
    }

    unsafe fn make_font(px: i32, weight: i32, face: &str) -> HFONT {
        let face_w = wide(face);
        CreateFontW(
            -px,
            0,
            0,
            0,
            weight,
            0,
            0,
            0,
            DEFAULT_CHARSET,
            OUT_DEFAULT_PRECIS,
            CLIP_DEFAULT_PRECIS,
            CLEARTYPE_QUALITY,
            FF_DONTCARE.0 as u32,
            PCWSTR(face_w.as_ptr()),
        )
    }

    unsafe fn set_font(h: HWND, f: HFONT) {
        if !h.0.is_null() && !f.0.is_null() {
            SendMessageW(h, windows::Win32::UI::WindowsAndMessaging::WM_SETFONT, Some(WPARAM(f.0 as usize)), Some(LPARAM(1)));
        }
    }

    unsafe fn set_text(h: HWND, text: &str) {
        if h.0.is_null() {
            return;
        }
        let t = wide(text);
        let _ = SetWindowTextW(h, PCWSTR(t.as_ptr()));
    }

    fn create_control(
        parent: HWND,
        class: &str,
        text: &str,
        style: u32,
        ex_style: u32,
        x: i32,
        y: i32,
        w: i32,
        h: i32,
        id: usize,
    ) -> HWND {
        let class_w = wide(class);
        let text_w = wide(text);
        let hinst = module_hinstance();
        let menu = if id == 0 {
            None
        } else {
            Some(HMENU(id as *mut c_void))
        };
        unsafe {
            CreateWindowExW(
                WINDOW_EX_STYLE(ex_style),
                PCWSTR(class_w.as_ptr()),
                PCWSTR(text_w.as_ptr()),
                WINDOW_STYLE(style),
                x,
                y,
                w,
                h,
                Some(parent),
                menu,
                Some(hinst),
                None,
            )
            .unwrap_or_default()
        }
    }

    fn static_style() -> u32 {
        WS_CHILD.0 | WS_VISIBLE.0
    }

    fn edit_style(multiline: bool, center: bool, tab: bool) -> u32 {
        let mut s = WS_CHILD.0 | WS_VISIBLE.0 | ES_READONLY as u32;
        if multiline {
            s |= ES_MULTILINE as u32 | ES_AUTOVSCROLL as u32;
        } else {
            s |= ES_AUTOHSCROLL as u32;
        }
        if center {
            s |= ES_CENTER as u32;
        }
        if tab {
            s |= WS_TABSTOP.0;
        }
        s
    }

    fn button_style(default: bool) -> u32 {
        let bs: u32 = if default { BS_DEFPUSHBUTTON as u32 } else { 0 };
        WS_CHILD.0 | WS_VISIBLE.0 | WS_TABSTOP.0 | bs
    }

    unsafe fn on_create(hwnd: HWND) {
        let title_font = make_font(23, FW_BOLD.0 as i32, "Microsoft YaHei UI");
        let normal_font = make_font(14, FW_NORMAL.0 as i32, "Microsoft YaHei UI");
        let small_font = make_font(12, FW_NORMAL.0 as i32, "Microsoft YaHei UI");
        let id_font = make_font(15, FW_SEMIBOLD.0 as i32, "Consolas");
        let mono_font = make_font(13, FW_NORMAL.0 as i32, "Consolas");
        let big_font = make_font(28, FW_BOLD.0 as i32, "Consolas");
        let btn_font = make_font(14, FW_NORMAL.0 as i32, "Microsoft YaHei UI");

        let mut h = Handles::new();

        h.title = create_control(hwnd, "STATIC", "TailDesk 被控端", static_style(), 0, 24, 16, 616, 34, 0).0 as isize;
        h.subtitle = create_control(
            hwnd,
            "STATIC",
            "把下面的连接地址和一次性密码发给对方，对方即可远程控制这台电脑。",
            static_style(),
            0,
            24,
            52,
            616,
            22,
            0,
        )
        .0 as isize;
        h.label_addr = create_control(hwnd, "STATIC", "连接地址", static_style(), 0, 24, 86, 616, 20, 0).0 as isize;
        h.addr = create_control(
            hwnd,
            "EDIT",
            "正在生成连接地址…",
            edit_style(true, false, true),
            WS_EX_CLIENTEDGE.0,
            24,
            108,
            616,
            62,
            0,
        )
        .0 as isize;
        h.label_id = create_control(hwnd, "STATIC", "本机 ID", static_style(), 0, 24, 180, 616, 20, 0).0 as isize;
        h.id = create_control(
            hwnd,
            "EDIT",
            "",
            edit_style(false, false, true),
            WS_EX_CLIENTEDGE.0,
            24,
            200,
            616,
            26,
            0,
        )
        .0 as isize;
        h.label_pass = create_control(hwnd, "STATIC", "一次性密码", static_style(), 0, 24, 236, 616, 20, 0).0 as isize;
        h.pass = create_control(
            hwnd,
            "EDIT",
            "",
            edit_style(false, true, true),
            WS_EX_CLIENTEDGE.0,
            24,
            256,
            616,
            46,
            0,
        )
        .0 as isize;
        h.hint = create_control(
            hwnd,
            "STATIC",
            "以上内容可点击选中后按 Ctrl+C 复制。每次启动都是全新设备（新 ID、新地址、新密码）。",
            static_style(),
            0,
            24,
            310,
            616,
            20,
            0,
        )
        .0 as isize;
        h.status = create_control(hwnd, "STATIC", "状态：正在启动被控服务…", static_style(), 0, 24, 342, 616, 24, 0).0 as isize;

        let refresh = create_control(hwnd, "BUTTON", "刷新密码", button_style(true), 0, 24, 396, 140, 36, ID_REFRESH);
        let exit = create_control(hwnd, "BUTTON", "退出", button_style(false), 0, 176, 396, 100, 36, ID_EXIT);
        h.note = create_control(
            hwnd,
            "STATIC",
            "点击“退出”或关闭窗口即停止被控服务，并清除本次运行产生的临时数据。",
            static_style(),
            0,
            24,
            456,
            616,
            20,
            0,
        )
        .0 as isize;

        set_font(hwnd_from(h.title), title_font);
        set_font(hwnd_from(h.subtitle), normal_font);
        set_font(hwnd_from(h.label_addr), normal_font);
        set_font(hwnd_from(h.label_id), normal_font);
        set_font(hwnd_from(h.label_pass), normal_font);
        set_font(hwnd_from(h.addr), mono_font);
        set_font(hwnd_from(h.id), id_font);
        set_font(hwnd_from(h.pass), big_font);
        set_font(hwnd_from(h.hint), small_font);
        set_font(hwnd_from(h.status), normal_font);
        set_font(refresh, btn_font);
        set_font(exit, btn_font);
        set_font(hwnd_from(h.note), small_font);

        {
            let mut guard = HANDLES.lock().unwrap_or_else(|e| e.into_inner());
            *guard = h;
        }

        SetTimer(Some(hwnd), TIMER_ID, 500, None);
        refresh_ui();
        let _ = hwnd;
    }

    fn refresh_ui() {
        let addr = taildesk::native_host::host_address();
        let id = DEVICE_ID.get_or_init(|| Config::get_id()).clone();
        let pass = hbb_common::password_security::temporary_password();
        let connected = taildesk::native_host::remote_connection_count();
        let err = taildesk::native_host::host_start_error();
        let status = if connected > 0 {
            format!("状态：正在被控（{connected} 个远程连接）")
        } else if !err.is_empty() {
            format!("状态：被控服务异常 — {err}")
        } else if !addr.is_empty() {
            "状态：被控服务已就绪，等待对方连接".to_owned()
        } else {
            "状态：正在启动被控服务…（首次启动可能需要几秒）".to_owned()
        };
        let addr_text = if addr.is_empty() {
            "正在生成连接地址…".to_owned()
        } else {
            addr
        };

        let handles = *HANDLES.lock().unwrap_or_else(|e| e.into_inner());
        let mut last = LAST_UI.lock().unwrap_or_else(|e| e.into_inner());
        unsafe {
            if last.addr.as_deref() != Some(addr_text.as_str()) {
                set_text(hwnd_from(handles.addr), &addr_text);
                last.addr = Some(addr_text);
            }
            if last.id.as_deref() != Some(id.as_str()) {
                set_text(hwnd_from(handles.id), &id);
                last.id = Some(id);
            }
            if last.pass.as_deref() != Some(pass.as_str()) {
                set_text(hwnd_from(handles.pass), &pass);
                last.pass = Some(pass);
            }
            if last.status.as_deref() != Some(status.as_str()) {
                set_text(hwnd_from(handles.status), &status);
                last.status = Some(status);
            }
        }
    }

    unsafe fn request_exit(hwnd: HWND) {
        if EXITING.swap(true, Ordering::SeqCst) {
            return;
        }
        let _ = KillTimer(Some(hwnd), TIMER_ID);
        // Stop the controlled-side service, kill spawned `--cm` children.
        taildesk::native_host::stop_host_for_exit();
        let _ = DestroyWindow(hwnd);
    }

    unsafe extern "system" fn wnd_proc(hwnd: HWND, msg: u32, wparam: WPARAM, lparam: LPARAM) -> LRESULT {
        match msg {
            WM_CREATE => {
                on_create(hwnd);
                LRESULT(0)
            }
            WM_TIMER => {
                if wparam.0 == TIMER_ID {
                    refresh_ui();
                }
                LRESULT(0)
            }
            WM_COMMAND => {
                let id = (wparam.0 & 0xFFFF) as usize;
                let code = ((wparam.0 >> 16) & 0xFFFF) as u32;
                if code == BN_CLICKED {
                    if id == ID_REFRESH {
                        hbb_common::password_security::update_temporary_password();
                        refresh_ui();
                    } else if id == ID_EXIT {
                        request_exit(hwnd);
                    }
                }
                LRESULT(0)
            }
            WM_CTLCOLORSTATIC => {
                let hdc = HDC(wparam.0 as *mut c_void);
                let ctl = lparam.0 as isize;
                let handles = *HANDLES.lock().unwrap_or_else(|e| e.into_inner());
                if ctl == handles.addr || ctl == handles.id || ctl == handles.pass {
                    // White background for the read-only value fields.
                    let _ = SetBkMode(hdc, OPAQUE);
                    SetBkColor(hdc, COLORREF(GetSysColor(COLOR_WINDOW)));
                    SetTextColor(hdc, COLORREF(GetSysColor(COLOR_WINDOWTEXT)));
                    LRESULT(GetSysColorBrush(COLOR_WINDOW).0 as isize)
                } else {
                    let _ = SetBkMode(hdc, TRANSPARENT);
                    SetTextColor(hdc, COLORREF(GetSysColor(COLOR_WINDOWTEXT)));
                    LRESULT(GetSysColorBrush(COLOR_BTNFACE).0 as isize)
                }
            }
            WM_CLOSE => {
                request_exit(hwnd);
                LRESULT(0)
            }
            WM_DESTROY => {
                PostQuitMessage(0);
                LRESULT(0)
            }
            _ => DefWindowProcW(hwnd, msg, wparam, lparam),
        }
    }

    fn run_window() -> Result<(), String> {
        unsafe {
            let hinst = module_hinstance();
            let icon = LoadIconW(None, IDI_APPLICATION).unwrap_or_default();
            let cursor = LoadCursorW(None, IDC_ARROW).unwrap_or_default();
            let wc = WNDCLASSEXW {
                cbSize: std::mem::size_of::<WNDCLASSEXW>() as u32,
                style: CS_HREDRAW | CS_VREDRAW,
                lpfnWndProc: Some(wnd_proc),
                cbClsExtra: 0,
                cbWndExtra: 0,
                hInstance: hinst,
                hIcon: icon,
                hCursor: cursor,
                hbrBackground: GetSysColorBrush(COLOR_BTNFACE),
                lpszMenuName: PCWSTR::null(),
                lpszClassName: CLASS_NAME,
                hIconSm: icon,
            };
            if RegisterClassExW(&wc) == 0 {
                return Err(format!("RegisterClassExW: {}", std::io::Error::last_os_error()));
            }
            let title = wide("TailDesk 被控端");
            let hwnd = CreateWindowExW(
                WINDOW_EX_STYLE(0),
                CLASS_NAME,
                PCWSTR(title.as_ptr()),
                WS_CAPTION | WS_SYSMENU | WS_MINIMIZEBOX | WS_VISIBLE,
                CW_USEDEFAULT,
                CW_USEDEFAULT,
                680,
                580,
                None,
                None,
                Some(hinst),
                None,
            )
            .map_err(|e| format!("CreateWindowExW: {e}"))?;
            let _ = ShowWindow(hwnd, SW_SHOW);
            let _ = UpdateWindow(hwnd);
            let mut msg = MSG::default();
            while GetMessageW(&mut msg, None, 0, 0).as_bool() {
                let _ = TranslateMessage(&msg);
                DispatchMessageW(&msg);
            }
        }
        Ok(())
    }
}
