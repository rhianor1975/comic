//! Comics Server for a computer without a screen of its own: read in any browser at home.
use engine::api::Api;
use std::path::PathBuf;

const HELP: &str = "Comics Server: your comics folders, in any browser at home.

  --folder PATH   a folder of comics (more than one is fine); remembered
  --lan           answer the whole home network, not only this computer; remembered
  --port NUMBER   7788 unless you say otherwise; remembered
  --data PATH     where covers and your place in each comic are kept

The comics themselves are never changed.";

fn data_folder() -> PathBuf {
    let var = |k| std::env::var_os(k).filter(|v| !v.is_empty()).map(PathBuf::from);
    let home = || var("HOME").unwrap_or_else(|| ".".into());
    if cfg!(windows) { var("LOCALAPPDATA").unwrap_or_else(|| ".".into()).join("ComicServer") }
    else if cfg!(target_os = "macos") { home().join("Library/Application Support/ComicServer") }
    else { var("XDG_DATA_HOME").unwrap_or_else(|| home().join(".local/share")).join("comics-server") }
}

fn fail(why: &str) -> ! { eprintln!("{why}"); std::process::exit(2) }

fn main() {
    let (mut data, mut folders, mut port, mut lan) = (data_folder(), vec![], None, false);
    let mut args = std::env::args().skip(1);
    while let Some(a) = args.next() {
        let mut value = || args.next().unwrap_or_else(|| fail(&format!("{a} needs something after it")));
        match a.as_str() {
            "--data" => data = value().into(),
            "--folder" => {
                let v = value();
                folders.push(std::fs::canonicalize(&v).unwrap_or_else(|_| fail(&format!("There is no folder {v}"))).to_string_lossy().trim_start_matches(r"\\?\").to_string())
            }
            "--port" => port = Some(value().parse().ok().filter(|p| *p > 0u16).unwrap_or_else(|| fail("--port needs a number from 1 to 65535"))),
            "--lan" => lan = true,
            "--help" | "-h" => return println!("{HELP}"),
            _ => fail(&format!("I don't know {a}\n\n{HELP}")),
        }
    }
    if let Err(e) = std::fs::create_dir_all(&data) { fail(&format!("Can't use {}: {e}", data.display())) }
    let mut c = Api::load_config(&data);
    if !folders.is_empty() { c.folders = folders }
    if let Some(p) = port { c.port = p }
    c.lan |= lan;
    if let Err(e) = engine::library::save(&c, &data.join("config.json"), true) { fail(&format!("Can't write in {}: {e}", data.display())) }
    engine::book::set_scratch(data.join("unpacked"));
    let api = Api::new(&data, c.clone());
    engine::http::serve(api, move || println!("Comics Server is ready: http://localhost:{}", c.port))
}
