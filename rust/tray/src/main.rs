//! Comics Server with an icon by the clock, for Windows: the same menu as the Mac app. The library itself opens in the browser.
#![cfg_attr(not(debug_assertions), windows_subsystem = "windows")]
use engine::{api::Api, http};
use std::sync::{Arc, Mutex};
use std::time::Duration;
use tauri::menu::{CheckMenuItem, Menu, MenuItem, PredefinedMenuItem, Submenu};
use tauri::tray::{MouseButton, MouseButtonState, TrayIconBuilder, TrayIconEvent};
use tauri::{AppHandle, Manager, State, Wry};
use tauri_plugin_dialog::{DialogExt, MessageDialogKind};
use tauri_plugin_opener::OpenerExt;

const NAME: &str = "Comics Server";

struct App { api: Arc<Api>, web: Mutex<Option<http::Running>>, shown: Mutex<String> }

fn say(app: &AppHandle, title: &str, text: &str) { app.dialog().message(text).title(title).kind(MessageDialogKind::Warning).show(|_| {}) }
fn told(app: &AppHandle, r: engine::Result<()>) { if let Err(e) = r { say(app, NAME, &e) } refresh_menu(app) }

fn open_library(app: &AppHandle) {
    let port = app.state::<App>().api.config().port;
    if let Err(e) = app.opener().open_url(format!("http://127.0.0.1:{port}/"), None::<&str>) { say(app, NAME, &e.to_string()) }
}

fn add_folder(app: &AppHandle, then: impl FnOnce(&AppHandle) + Send + 'static) {
    let app2 = app.clone();
    app.dialog().file().set_title("Choose a folder that holds comics. Nothing in it is ever changed.").pick_folder(move |f| {
        if let Some(p) = f.and_then(|f| f.into_path().ok()) { told(&app2, app2.state::<App>().api.add_folder(&p.to_string_lossy())) }
        then(&app2);
    });
}

/// Starts the web server, or starts it again after a change. Straight after a restart the port can still be held for a
/// moment, so a refusal is tried again: for ten seconds, or for as long as it takes when nobody is there to ask.
fn listen(app: &AppHandle, quiet: bool) -> bool {
    let s: State<App> = app.state();
    let mut web = s.web.lock().unwrap_or_else(|e| e.into_inner());
    drop(web.take());
    let mut tries = 0;
    loop {
        match http::start(&s.api) {
            Ok(r) => { *web = Some(r); return true }
            Err(e) if tries == 5 && !quiet => {
                let port = s.api.config().port;
                app.dialog().message(format!("Port {port} is not available. Is another program using it?\n\n{e}"))
                    .title(format!("{NAME} could not start")).kind(MessageDialogKind::Error).blocking_show();
                return false
            }
            Err(_) => { tries += 1; std::thread::sleep(Duration::from_secs(2)) }
        }
    }
}

/// This computer's address at home. Nothing is sent: it only asks which way the network lies.
fn address() -> Option<String> {
    let s = std::net::UdpSocket::bind("0.0.0.0:0").ok()?;
    s.connect("192.168.0.1:9").ok()?;
    s.local_addr().ok().map(|a| a.ip().to_string()).filter(|a| !a.starts_with("127.") && a != "0.0.0.0")
}

fn menu(app: &AppHandle, s: &App) -> tauri::Result<Menu<Wry>> {
    let (c, m) = (s.api.config(), Menu::new(app)?);
    let item = |id: &str, text: &str, on: bool| MenuItem::with_id(app, id, text.replace('&', "&&"), on, None::<&str>);
    let line = || PredefinedMenuItem::separator(app);
    m.append(&item("open", "Open Library", true)?)?;
    m.append(&line()?)?;
    m.append(&item("-", if c.folders.is_empty() { "No comics folders yet" } else { "Comics folders:" }, false)?)?;
    for f in &c.folders {
        let sub = Submenu::new(app, format!("    {}", f.replace('&', "&&")), true)?;
        sub.append(&item(&format!("remove:{f}"), "Remove from Library", true)?)?;
        m.append(&sub)?;
    }
    m.append(&item("add", "Add Comics Folder…", true)?)?;
    m.append(&item("look", "Look for New Comics", true)?)?;
    m.append(&line()?)?;
    m.append(&CheckMenuItem::with_id(app, "lan", "Allow Other Devices on My Network", true, c.lan, None::<&str>)?)?;
    if c.lan { if let Some(a) = address() { m.append(&item("-", &format!("On other devices: http://{a}:{}", c.port), false)?)? } }
    if c.password.is_some() { m.append(&item("password", "Remove Password", true)?)? }
    #[cfg(windows)]
    m.append(&CheckMenuItem::with_id(app, "startup", "Start with Windows", true, startup::is_on(), None::<&str>)?)?;
    m.append(&line()?)?;
    m.append(&item("quit", &format!("Quit {NAME}"), true)?)?;
    Ok(m)
}

/// Folders and the password can also change in the browser, so this is called whenever the pointer reaches the icon.
fn refresh_menu(app: &AppHandle) {
    let s: State<App> = app.state();
    let c = s.api.config();
    let now = format!("{:?} {} {} {:?}", c.folders, c.lan, c.password.is_some(), c.lan.then(address));
    let mut shown = s.shown.lock().unwrap_or_else(|e| e.into_inner());
    if *shown == now { return }
    if let (Some(t), Ok(m)) = (app.tray_by_id("main"), menu(app, &s)) { if t.set_menu(Some(m)).is_ok() { *shown = now } }
}

fn chosen(app: &AppHandle, id: &str) {
    let api = app.state::<App>().api.clone();
    match id {
        "open" => open_library(app),
        "add" => add_folder(app, |_| {}),
        "look" => { std::thread::spawn(move || if let Some(l) = api.library() { l.scan(true) }); }
        "lan" => {
            let app = app.clone();
            std::thread::spawn(move || { told(&app, api.set_lan(!api.config().lan)); listen(&app, true); });
        }
        "password" => told(app, api.remove_password()),
        #[cfg(windows)]
        "startup" => if let Err(e) = startup::set(!startup::is_on()) { say(app, NAME, &e.to_string()) },
        "quit" => { api.stop(); app.exit(0) }
        _ => if let Some(f) = id.strip_prefix("remove:") { told(app, api.remove_folder(f)) },
    }
}

#[cfg(windows)]
mod startup {
    use winreg::{RegKey, enums::HKEY_CURRENT_USER};
    // Under the app's own name, which is the entry its uninstaller removes.
    const RUN: &str = r"Software\Microsoft\Windows\CurrentVersion\Run";
    pub fn is_on() -> bool { RegKey::predef(HKEY_CURRENT_USER).open_subkey(RUN).and_then(|k| k.get_value::<String, _>(super::NAME)).is_ok() }
    pub fn set(on: bool) -> std::io::Result<()> {
        let (k, _) = RegKey::predef(HKEY_CURRENT_USER).create_subkey(RUN)?;
        if on { k.set_value(super::NAME, &format!("\"{}\" --quiet", std::env::current_exe()?.display())) } else { k.delete_value(super::NAME) }
    }
}

fn main() {
    let quiet = std::env::args().any(|a| a == "--quiet");
    tauri::Builder::default()
        // Started a second time, the one already running shows the library.
        .plugin(tauri_plugin_single_instance::init(|app, _, _| open_library(app)))
        .plugin(tauri_plugin_dialog::init())
        .plugin(tauri_plugin_opener::init())
        .setup(move |app| {
            // The same place as comics-server.exe, so either can carry on where the other stopped.
            let data = app.path().local_data_dir()?.join("ComicServer");
            std::fs::create_dir_all(&data)?;
            let new = !data.join("config.json").exists();
            let config = Api::load_config(&data);
            engine::library::save(&config, &data.join("config.json"), true)?;
            engine::book::set_scratch(data.join("unpacked"));
            let state = App { api: Api::new(&data, config), web: Mutex::new(None), shown: Mutex::default() };
            #[cfg(windows)]
            if new { let _ = startup::set(true); }
            let _ = new;
            let m = menu(app.handle(), &state)?;
            app.manage(state);
            TrayIconBuilder::with_id("main").icon(app.default_window_icon().ok_or("no icon")?.clone()).tooltip(NAME)
                .menu(&m).show_menu_on_left_click(false)
                .on_menu_event(|app, e| chosen(app, &e.id().0))
                .on_tray_icon_event(|t, e| match e {
                    TrayIconEvent::Enter { .. } => refresh_menu(t.app_handle()),
                    TrayIconEvent::Click { button: MouseButton::Left, button_state: MouseButtonState::Up, .. } => open_library(t.app_handle()),
                    _ => {}
                })
                .build(app)?;
            let app = app.handle().clone();
            std::thread::spawn(move || {
                if !listen(&app, quiet) { return app.exit(1) }
                if quiet { return }
                if app.state::<App>().api.config().folders.is_empty() { add_folder(&app, open_library) } else { open_library(&app) }
            });
            Ok(())
        })
        .run(tauri::generate_context!())
        .expect("Comics Server could not start");
}
