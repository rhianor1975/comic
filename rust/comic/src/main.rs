//! Comic for Linux and Windows: a window around the shared engine. The screen is in ui/.
#![cfg_attr(not(debug_assertions), windows_subsystem = "windows")]
use engine::reader::{Answer, Reader};
use serde_json::Value;
use std::path::PathBuf;
use tauri::{Manager, State, WebviewWindow, ipc::Response};
use tauri_plugin_dialog::DialogExt;

/// Everything about comics goes through here. Runs beside the window, so a slow file never freezes it.
#[tauri::command(async)]
fn call(what: String, with: Value, reader: State<Reader>) -> Result<Response, String> {
    Ok(match reader.call(&what, &with)? { Answer::Json(v) => Response::new(v.to_string()), Answer::Bytes(_, d) => Response::new(d) })
}

/// The system's own window for choosing a comic, or a folder of pictures.
#[tauri::command(async)]
fn pick(window: WebviewWindow, folder: bool, from: Option<String>) -> Option<String> {
    let mut d = window.dialog().file().set_parent(&window);
    if let Some(f) = from.filter(|f| std::path::Path::new(f).is_dir()) { d = d.set_directory(f) }
    let chosen = if folder { d.blocking_pick_folder() } else {
        d.add_filter("Comics", &["cbz", "cbr", "cb7", "zip", "rar", "7z", "pdf"]).blocking_pick_file()
    };
    chosen.and_then(|p| p.into_path().ok()).map(|p| p.to_string_lossy().into_owned())
}

/// Turns full screen on or off, or only off. Says whether it was on.
#[tauri::command]
fn full(window: WebviewWindow, leave: bool) -> bool {
    let was = window.is_fullscreen().unwrap_or(false);
    if was || !leave { let _ = window.set_fullscreen(!was); }
    was
}

#[tauri::command]
fn title(window: WebviewWindow, text: String) { let _ = window.set_title(&text); }

/// The comic this was opened with, by double-click or on the command line.
fn first() -> Option<PathBuf> {
    let p = PathBuf::from(std::env::args_os().nth(1)?);
    // An AppImage may start in a folder of its own; it notes where the user was.
    let here = std::env::var_os("OWD").map(PathBuf::from).or_else(|| std::env::current_dir().ok())?;
    let p = here.join(p);
    p.exists().then_some(p)
}

fn main() {
    tauri::Builder::default()
        .plugin(tauri_plugin_dialog::init())
        .setup(|app| {
            // The window comes second: it asks for things as soon as it is there.
            app.manage(Reader::new(&app.path().app_data_dir()?, first()));
            tauri::WebviewWindowBuilder::from_config(app.handle(), &app.config().app.windows[0])?.build()?;
            Ok(())
        })
        .invoke_handler(tauri::generate_handler![call, pick, full, title])
        .run(tauri::generate_context!())
        .expect("Comic could not start");
}
