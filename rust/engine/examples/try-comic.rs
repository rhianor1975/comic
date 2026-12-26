//! Comic's screen in an ordinary browser, for trying changes: cargo run --release --example try-comic -- [comic]
//! The app's own window does the same through Tauri (see comic/src/main.rs).
use engine::reader::{Answer, Reader};
use std::sync::Arc;
use tiny_http::{Header, Response, Server};

const BRIDGE: &str = "window.__TAURI__={event:{listen(){}},core:{async invoke(c,a){if(c!=='call')return false;const r=await fetch('/'+c,{method:'POST',body:JSON.stringify(a)});\
if(!r.ok)throw await r.text();return r.headers.get('content-type')==='application/json'?r.json():r.arrayBuffer()}}}";

fn main() {
    let ui = std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join("../comic/ui");
    let reader = Arc::new(Reader::new(&std::env::temp_dir().join("try-comic"), std::env::args().nth(1).map(Into::into)));
    let server = Server::http("127.0.0.1:7796").expect("port 7796 is free");
    println!("http://127.0.0.1:7796");
    for mut r in server.incoming_requests() {
        let (ui, reader) = (ui.clone(), reader.clone());
        std::thread::spawn(move || {
            let (status, kind, body) = if r.url() == "/call" {
                let a: serde_json::Value = serde_json::from_reader(r.as_reader()).unwrap_or_default();
                match reader.call(a["what"].as_str().unwrap_or(""), &a["with"]) {
                    Ok(Answer::Json(v)) => (200, "application/json", v.to_string().into_bytes()),
                    Ok(Answer::Bytes(k, d)) => (200, k, d),
                    Err(e) => (422, "text/plain", e.into_bytes()),
                }
            } else if r.url() == "/bridge.js" { (200, "text/javascript", BRIDGE.into()) }
            else {
                let name = match r.url() { "/app.js" => "app.js", "/style.css" => "style.css", _ => "index.html" };
                let kind = match name { "app.js" => "text/javascript", "style.css" => "text/css", _ => "text/html; charset=utf-8" };
                let text = std::fs::read_to_string(ui.join(name)).expect("the screen's files").replace("<script src=\"app.js\"", "<script src=\"bridge.js\"></script><script src=\"app.js\"");
                (200, kind, text.into_bytes())
            };
            let _ = r.respond(Response::from_data(body).with_status_code(status).with_header(Header::from_bytes("Content-Type", kind).expect("a plain header")));
        });
    }
}
