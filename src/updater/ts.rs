//! tsconnect build: remote update ordered from the admin page (Windows).
//!
//! The server answers a heartbeat with `ts_update` = {metadata, signature} when
//! the admin asked this PC to update. Nothing is installed unless the metadata
//! is signed by one of our keys (the private keys never touch the server), the
//! build is newer than this one, the file comes from rd.tsconnect.kr and its
//! size and SHA-256 match. Design: TS-AUTO-UPDATE-설계.md.

use hbb_common::{
    anyhow::{anyhow, Context},
    base64::{engine::general_purpose::STANDARD, Engine as _},
    bail,
    sodiumoxide::{
        self,
        crypto::sign::{verify_detached, PublicKey, Signature},
    },
    ResultType,
};
use serde_derive::Deserialize;

const SIGNATURE_CONTEXT: &[u8] = b"TSRemote update v1\n";
const SIGNATURE_ALGORITHM: &str = "ed25519";
const UPDATE_APP: &str = "tsremote";
const UPDATE_HOST: &str = "rd.tsconnect.kr";
const MAX_UPDATE_SIZE: u64 = 300 * 1024 * 1024;

/// Public halves of our update signing keys. The main key signs every release;
/// the backup key is kept offline and only used if the main key is lost.
/// An all-zero key never verifies, so a build made before the keys were filled
/// in accepts no update at all.
#[cfg_attr(not(windows), allow(dead_code))]
const TRUSTED_KEYS: &[(&str, [u8; 32])] = &[
    (
        "ts-main",
        [
            181, 62, 148, 188, 113, 51, 92, 60, 43, 244, 218, 243, 168, 57, 60, 2, 169, 95, 186,
            218, 112, 24, 107, 101, 186, 49, 151, 6, 196, 143, 87, 155,
        ],
    ),
    ("ts-backup", [0u8; 32]),
];

/// This build's TS number (the `TS_BUILD` file), 0 for a local build.
#[cfg_attr(not(windows), allow(dead_code))]
pub fn current_build() -> u32 {
    option_env!("TS_BUILD")
        .and_then(|s| s.trim().parse().ok())
        .unwrap_or(0)
}

#[derive(Deserialize, Debug)]
#[cfg_attr(not(windows), allow(dead_code))]
pub(super) struct UpdateMetadata {
    app: String,
    platform: String,
    arch: String,
    pub build: u32,
    pub url: String,
    pub size: u64,
    pub sha256: String,
}

#[derive(Deserialize)]
struct UpdateSignature {
    key_id: String,
    algorithm: String,
    signature: String,
}

pub(super) fn verify(
    metadata: &[u8],
    signature: &[u8],
    current_build: u32,
    keys: &[(&str, [u8; 32])],
) -> ResultType<UpdateMetadata> {
    let sig: UpdateSignature =
        serde_json::from_slice(signature).context("invalid update signature JSON")?;
    if sig.algorithm != SIGNATURE_ALGORITHM {
        bail!("unsupported update signature algorithm");
    }
    let key = keys
        .iter()
        .find(|(id, _)| *id == sig.key_id)
        .ok_or_else(|| anyhow!("unknown update signature key"))?;
    if key.1 == [0u8; 32] {
        bail!("update signature key is not set in this build");
    }
    let raw = STANDARD
        .decode(&sig.signature)
        .context("invalid update signature base64")?;
    let raw: [u8; 64] = raw
        .try_into()
        .map_err(|_| anyhow!("invalid update signature length"))?;
    let signature =
        Signature::from_bytes(&raw).map_err(|_| anyhow!("invalid update signature bytes"))?;
    sodiumoxide::init().map_err(|_| anyhow!("failed to initialize sodiumoxide"))?;
    let mut signed = SIGNATURE_CONTEXT.to_vec();
    signed.extend_from_slice(metadata);
    if !verify_detached(&signature, &signed, &PublicKey(key.1)) {
        bail!("invalid update signature");
    }

    let m: UpdateMetadata =
        serde_json::from_slice(metadata).context("invalid update metadata JSON")?;
    if m.app != UPDATE_APP || m.platform != "windows" || m.arch != std::env::consts::ARCH {
        bail!("update is for another app or platform");
    }
    if m.build <= current_build {
        bail!("update b{} is not newer than b{}", m.build, current_build);
    }
    let url = url::Url::parse(&m.url).context("invalid update url")?;
    if url.scheme() != "https"
        || url.host_str() != Some(UPDATE_HOST)
        || url.port().is_some()
        || !url.username().is_empty()
        || url.password().is_some()
    {
        bail!("update url is not on {}", UPDATE_HOST);
    }
    if m.size == 0 || m.size > MAX_UPDATE_SIZE {
        bail!("invalid update size");
    }
    if m.sha256.len() != 64 || !m.sha256.bytes().all(|b| matches!(b, b'0'..=b'9' | b'a'..=b'f')) {
        bail!("invalid update sha256");
    }
    Ok(m)
}

#[cfg(windows)]
mod run {
    use super::*;
    use hbb_common::log;
    use serde_json::Value;
    use std::{
        sync::{
            atomic::{AtomicBool, Ordering},
            Mutex,
        },
        time::{Duration, Instant},
    };

    static BUSY: AtomicBool = AtomicBool::new(false);
    /// After an install was launched, wait before trying again, so a failing
    /// install (e.g. blocked by antivirus) is not retried every heartbeat.
    static LAST_LAUNCH: Mutex<Option<Instant>> = Mutex::new(None);
    const RELAUNCH_AFTER: Duration = Duration::from_secs(30 * 60);
    const LOG_INTERVAL: Duration = Duration::from_secs(10 * 60);

    /// Heartbeat hook: `v` is the server's `ts_update` value.
    pub fn handle(v: Value) {
        if !(crate::platform::is_installed() && crate::is_server()) {
            return;
        }
        if let Some(t) = *LAST_LAUNCH.lock().unwrap() {
            if t.elapsed() < RELAUNCH_AFTER {
                return;
            }
        }
        if BUSY.swap(true, Ordering::SeqCst) {
            return;
        }
        std::thread::spawn(move || {
            if let Err(e) = update(&v) {
                hbb_common::throttled_log!(LOG_INTERVAL, warn, "tsconnect remote update: {e}");
            }
            BUSY.store(false, Ordering::SeqCst);
        });
    }

    fn update(v: &Value) -> ResultType<()> {
        let metadata = v
            .get("metadata")
            .and_then(Value::as_str)
            .ok_or_else(|| anyhow!("no update metadata"))?;
        let signature = v
            .get("signature")
            .and_then(Value::as_str)
            .ok_or_else(|| anyhow!("no update signature"))?;
        let m = verify(
            metadata.as_bytes(),
            signature.as_bytes(),
            current_build(),
            TRUSTED_KEYS,
        )?;
        // Wait for sessions to end before downloading: the server keeps
        // offering the update on every heartbeat until this PC reports the
        // new build.
        if !crate::updater::has_no_active_conns() {
            bail!("sessions active, update b{} waits", m.build);
        }
        let file_path = std::env::temp_dir().join(format!("TSRemote-b{}-update.exe", m.build));
        // Same download and silent install as the official updater: size and
        // SHA-256 checked while downloading, checked again on the protected
        // copy that is run with `--update` under the service account.
        crate::updater::download::ensure_verified_update_artifact(
            &m.url, &file_path, m.size, &m.sha256,
        )?;
        if !crate::updater::has_no_active_conns() {
            bail!("a session started during the download, update b{} waits", m.build);
        }
        log::info!("tsconnect remote update: installing b{}", m.build);
        *LAST_LAUNCH.lock().unwrap() = Some(Instant::now());
        crate::updater::update_new_version(false, &format!("b{}", m.build), &file_path, &m.sha256);
        Ok(())
    }
}

#[cfg(windows)]
pub use run::handle;

#[cfg(test)]
mod tests {
    use super::*;
    use hbb_common::{base64::Engine as _, sodiumoxide::crypto::sign};

    fn signed(meta: &str, sk: &sign::SecretKey, key_id: &str) -> (Vec<u8>, Vec<u8>) {
        let mut msg = SIGNATURE_CONTEXT.to_vec();
        msg.extend_from_slice(meta.as_bytes());
        let sig = sign::sign_detached(&msg, sk);
        let sig_json = format!(
            r#"{{"key_id":"{key_id}","algorithm":"ed25519","signature":"{}"}}"#,
            STANDARD.encode(sig.to_bytes())
        );
        (meta.as_bytes().to_vec(), sig_json.into_bytes())
    }

    fn meta(build: u32, url: &str) -> String {
        format!(
            r#"{{"app":"tsremote","platform":"windows","arch":"{}","build":{build},"url":"{url}","size":1000,"sha256":"{}","issued_at":"2026-12-01T00:00:00+09:00"}}"#,
            std::env::consts::ARCH,
            "a".repeat(64)
        )
    }

    const URL: &str = "https://rd.tsconnect.kr/api/ts-app/exe";

    #[test]
    fn accepts_newer_build_signed_by_a_trusted_key() {
        sodiumoxide::init().unwrap();
        let (pk, sk) = sign::gen_keypair();
        let keys = [("ts-main", [0u8; 32]), ("ts-backup", pk.0)];
        let (m, s) = signed(&meta(14, URL), &sk, "ts-backup");
        assert_eq!(verify(&m, &s, 13, &keys).unwrap().build, 14);
    }

    #[test]
    fn rejects_tampered_old_or_foreign_updates() {
        sodiumoxide::init().unwrap();
        let (pk, sk) = sign::gen_keypair();
        let (other_pk, _) = sign::gen_keypair();
        let keys = [("ts-main", pk.0)];
        // signature does not match the (changed) metadata
        let (_, s) = signed(&meta(14, URL), &sk, "ts-main");
        assert!(verify(meta(15, URL).as_bytes(), &s, 13, &keys).is_err());
        // same or older build
        let (m, s) = signed(&meta(13, URL), &sk, "ts-main");
        assert!(verify(&m, &s, 13, &keys).is_err());
        // another host
        let (m, s) = signed(&meta(14, "https://evil.example/a.exe"), &sk, "ts-main");
        assert!(verify(&m, &s, 13, &keys).is_err());
        // a key we do not trust
        let (m, s) = signed(&meta(14, URL), &sk, "ts-main");
        assert!(verify(&m, &s, 13, &[("ts-main", other_pk.0)]).is_err());
        // keys not filled in yet
        assert!(verify(&m, &s, 13, &[("ts-main", [0u8; 32])]).is_err());
    }
}
