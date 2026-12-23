// tsconnect build: grab a screenshot of every display of a peer without opening a window.
// A short view-only connection: log in with the saved password, ask for one PNG per
// display, then close. A locked PC just gives its lock screen.
use std::{
    collections::HashMap,
    sync::{Arc, Mutex, RwLock},
};

use crate::client::*;
use base::message_proto::*;
use hbb_common::{
    bail,
    config::LocalConfig,
    log,
    protobuf::Message as _,
    rendezvous_proto::ConnType,
    tokio::{
        self,
        time::{timeout, Duration, Instant},
    },
    ResultType, Stream,
};

const TOTAL_TIMEOUT: Duration = Duration::from_secs(25);

#[derive(Clone)]
struct Capture {
    lc: Arc<RwLock<LoginConfigHandler>>,
    error: Arc<Mutex<String>>,
}

#[async_trait::async_trait]
impl Interface for Capture {
    fn send(&self, _data: Data) {}
    fn msgbox(&self, msgtype: &str, title: &str, text: &str, _link: &str) {
        let mut e = self.error.lock().unwrap();
        if e.is_empty() {
            *e = match msgtype {
                "input-password" | "re-input-password" => "비밀번호 필요".to_owned(),
                "wait-remote-accept-nook" => "원격 PC에서 수락 필요".to_owned(),
                _ if !text.is_empty() => text.to_owned(),
                _ => title.to_owned(),
            };
        }
    }
    fn handle_login_error(&self, err: &str) -> bool {
        self.msgbox("error", "", err, "");
        false
    }
    fn handle_peer_info(&self, _pi: PeerInfo) {}
    fn set_multiple_windows_session(&self, _sessions: Vec<WindowsSession>) {}
    async fn handle_hash(
        &self,
        pass: &str,
        hash: Hash,
        trust: &mut crate::trusted_devices::client::Session,
        peer: &mut Stream,
    ) -> bool {
        crate::client::handle_hash(self.lc.clone(), pass, hash, self, trust, peer).await
    }
    async fn handle_login_from_ui(
        &self,
        _os_username: String,
        _os_password: String,
        _password: String,
        _remember: bool,
        _trust: &mut crate::trusted_devices::client::Session,
        _peer: &mut Stream,
    ) {
    }
    async fn handle_test_delay(&self, _t: TestDelay, _peer: &mut Stream) {}
    fn get_lch(&self) -> Arc<RwLock<LoginConfigHandler>> {
        self.lc.clone()
    }
}

/// Default longest-side limit: enough to see a PC's state, small files.
pub const DEFAULT_WIDTH: u32 = 1280;
const JPEG_QUALITY: u8 = 70;

/// Saves `<prefix>_<n>.jpg` per display into `dir` (scaled down to `max_width`).
/// Returns the written paths, or an error text for the user.
#[tokio::main(flavor = "current_thread")]
pub async fn capture(
    id: String,
    dir: String,
    prefix: String,
    max_width: u32,
) -> Result<Vec<String>, String> {
    if LocalConfig::get_option("access_token").is_empty() {
        return Err("TS원격 로그인 필요".to_owned());
    }
    let iface = new_capture(&id);
    let shots = match timeout(TOTAL_TIMEOUT, run(&id, &iface)).await {
        Ok(Ok(shots)) => shots,
        Ok(Err(e)) => {
            let ui = iface.error.lock().unwrap().clone();
            return Err(if ui.is_empty() { e.to_string() } else { ui });
        }
        Err(_) => return Err("시간 초과".to_owned()),
    };
    if shots.is_empty() {
        return Err("화면을 받지 못함".to_owned());
    }
    std::fs::create_dir_all(&dir).map_err(|e| e.to_string())?;
    let mut paths = Vec::new();
    let mut keys: Vec<_> = shots.keys().copied().collect();
    keys.sort();
    for i in keys {
        let jpg = to_small_jpeg(&shots[&i], max_width).map_err(|e| e.to_string())?;
        let p = std::path::Path::new(&dir).join(format!("{prefix}_{}.jpg", i + 1));
        // Write then rename, so a program reading the file never sees half of it.
        let tmp = p.with_extension("jpg.tmp");
        std::fs::write(&tmp, &jpg).map_err(|e| e.to_string())?;
        std::fs::rename(&tmp, &p).map_err(|e| e.to_string())?;
        paths.push(p.to_string_lossy().to_string());
    }
    Ok(paths)
}

fn to_small_jpeg(png: &[u8], max_width: u32) -> ResultType<Vec<u8>> {
    use image::{codecs::jpeg::JpegEncoder, imageops::FilterType, ColorType, ImageFormat};
    let mut img = image::load_from_memory_with_format(png, ImageFormat::Png)?;
    let max_width = max_width.max(160);
    if img.width() > max_width {
        let h = (img.height() as u64 * max_width as u64 / img.width() as u64).max(1) as u32;
        img = img.resize_exact(max_width, h, FilterType::Triangle);
    }
    let rgb = img.to_rgb8();
    let mut out = Vec::new();
    JpegEncoder::new_with_quality(&mut out, JPEG_QUALITY).encode(
        rgb.as_raw(),
        rgb.width(),
        rgb.height(),
        ColorType::Rgb8,
    )?;
    Ok(out)
}

/// `--ts-capture --out <dir> [--width <px>] <ID> [<ID> ...]`
/// For other programs (e.g. a status monitor): files are `<ID>_<monitor>.jpg`,
/// overwritten each run; the result is printed as JSON and saved as `result.json`.
pub fn run_cli(args: &[String]) {
    let mut out = String::new();
    let mut width = DEFAULT_WIDTH;
    let mut ids = Vec::new();
    let mut it = args.iter().skip(1);
    while let Some(a) = it.next() {
        match a.as_str() {
            "--out" => out = it.next().cloned().unwrap_or_default(),
            "--width" => {
                width = it
                    .next()
                    .and_then(|v| v.parse().ok())
                    .unwrap_or(DEFAULT_WIDTH)
            }
            _ => ids.push(a.replace(' ', "")),
        }
    }
    if out.is_empty() || ids.is_empty() {
        println!(
            "{}",
            hbb_common::serde_json::json!({
                "error": "usage: --ts-capture --out <dir> [--width <px>] <ID> [<ID> ...]"
            })
        );
        return;
    }
    let handles: Vec<_> = ids
        .into_iter()
        .map(|id| {
            let out = out.clone();
            std::thread::spawn(move || {
                let r = capture(id.clone(), out, id.clone(), width);
                (id, r)
            })
        })
        .collect();
    let results: Vec<_> = handles
        .into_iter()
        .filter_map(|h| h.join().ok())
        .map(|(id, r)| match r {
            Ok(files) => hbb_common::serde_json::json!({ "id": id, "ok": true, "files": files }),
            Err(e) => hbb_common::serde_json::json!({ "id": id, "ok": false, "error": e }),
        })
        .collect();
    let json = hbb_common::serde_json::json!({
        "time": hbb_common::chrono::Local::now().to_rfc3339(),
        "results": results,
    })
    .to_string();
    if std::fs::create_dir_all(&out).is_ok() {
        let p = std::path::Path::new(&out).join("result.json");
        let tmp = p.with_extension("json.tmp");
        if std::fs::write(&tmp, &json).is_ok() {
            std::fs::rename(&tmp, &p).ok();
        }
    }
    println!("{json}");
}

fn new_capture(id: &str) -> Capture {
    let mut lc = LoginConfigHandler::default();
    lc.initialize(
        id.to_owned(),
        ConnType::DEFAULT_CONN,
        None,
        false,
        None,
        None,
        None,
        "",
    );
    // In memory only (never saved): look, don't touch; no sound; never lock the
    // PC or turn on privacy mode when this short connection ends.
    lc.get_config().view_only.v = true;
    lc.get_config().disable_audio.v = true;
    lc.get_config().lock_after_session_end.v = false;
    lc.get_config().privacy_mode.v = false;
    Capture {
        lc: Arc::new(RwLock::new(lc)),
        error: Default::default(),
    }
}

async fn run(id: &str, iface: &Capture) -> ResultType<HashMap<i32, Vec<u8>>> {
    let token = LocalConfig::get_option("access_token");
    let key = crate::get_key(false).await;
    let ((mut stream, _direct, pk, _kcp, _stream_type), (feedback, rendezvous_server)) =
        Client::start(id, &key, &token, ConnType::DEFAULT_CONN, iface.clone()).await?;
    let mut trust = crate::trusted_devices::client::Session::new(
        &iface.lc.read().unwrap(),
        stream.is_secured(),
        pk.as_deref(),
    )?;
    if !stream.is_secured() && !crate::common::is_direct_ip_access(id) {
        bail!("암호화되지 않은 연결");
    }
    let _keep_it = hc_connection(feedback, rendezvous_server, &token).await;
    let mut want = 0usize;
    let mut shots = HashMap::new();
    let mut failed = String::new();
    let start = Instant::now();
    loop {
        let left = TOTAL_TIMEOUT.saturating_sub(start.elapsed());
        let bytes = match timeout(left, stream.next()).await {
            Ok(Some(Ok(b))) => b,
            Ok(Some(Err(e))) => bail!("연결 끊김: {}", e),
            Ok(None) => bail!("연결 끊김"),
            Err(_) => break,
        };
        let msg_in = Message::parse_from_bytes(&bytes)?;
        match msg_in.union {
            Some(message::Union::Hash(hash)) => {
                if !iface.handle_hash("", hash, &mut trust, &mut stream).await {
                    bail!("로그인 실패");
                }
                // No saved password: leave at once rather than waiting on the
                // remote side's accept prompt.
                if !iface.error.lock().unwrap().is_empty() {
                    bail!("비밀번호 필요");
                }
            }
            Some(message::Union::LoginResponse(lr)) => match trust.respond(lr, iface).await.union {
                Some(login_response::Union::Error(err)) => {
                    iface.handle_login_error(&err);
                    bail!("{}", err);
                }
                Some(login_response::Union::PeerInfo(pi)) => {
                    want = pi.displays.len().max(1);
                    let all: Vec<i32> = (0..want as i32).collect();
                    if want > 1 {
                        let mut misc = Misc::new();
                        misc.set_capture_displays(CaptureDisplays {
                            set: all.clone(),
                            ..Default::default()
                        });
                        let mut m = Message::new();
                        m.set_misc(misc);
                        stream.send(&trust.outgoing(m)).await?;
                    }
                    for d in all {
                        let mut m = Message::new();
                        m.set_screenshot_request(ScreenshotRequest {
                            display: d,
                            sid: format!("ts-cap-{d}"),
                            ..Default::default()
                        });
                        stream.send(&trust.outgoing(m)).await?;
                    }
                }
                _ => {}
            },
            Some(message::Union::ScreenshotResponse(r)) => {
                if let Some(d) = r.sid.strip_prefix("ts-cap-").and_then(|s| s.parse::<i32>().ok()) {
                    if r.msg.is_empty() && !r.data.is_empty() {
                        shots.insert(d, r.data.to_vec());
                    } else {
                        log::warn!("ts capture {id} display {d}: {}", r.msg);
                        failed = r.msg.clone();
                        shots.entry(d).or_insert_with(Vec::new);
                    }
                    if want > 0 && shots.len() >= want {
                        break;
                    }
                }
            }
            Some(message::Union::Misc(m)) => {
                if let Some(misc::Union::CloseReason(c)) = m.union {
                    bail!("{}", c);
                }
            }
            _ => {}
        }
    }
    let mut misc = Misc::new();
    misc.set_close_reason("".to_owned());
    let mut m = Message::new();
    m.set_misc(misc);
    stream.send(&trust.outgoing(m)).await.ok();
    shots.retain(|_, v| !v.is_empty());
    if shots.is_empty() && !failed.is_empty() {
        bail!("{}", failed);
    }
    Ok(shots)
}
