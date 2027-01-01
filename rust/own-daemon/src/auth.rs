use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use sha2::{Digest, Sha256};
use std::collections::{HashMap, HashSet};
use std::fs;
use std::os::unix::fs::PermissionsExt;
use std::path::{Path, PathBuf};
use std::time::{SystemTime, UNIX_EPOCH};

pub fn now_secs() -> f64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_secs_f64())
        .unwrap_or(0.0)
}

pub fn hex_encode(bytes: &[u8]) -> String {
    const HEX: &[u8; 16] = b"0123456789abcdef";
    let mut out = String::with_capacity(bytes.len() * 2);
    for &b in bytes {
        out.push(HEX[(b >> 4) as usize] as char);
        out.push(HEX[(b & 0x0f) as usize] as char);
    }
    out
}

/// Pure-Rust RFC 2104 HMAC-SHA256 (exact byte compatibility with Python `hmac.new(..., sha256)`).
pub fn hmac_sha256(key: &[u8], data: &[u8]) -> [u8; 32] {
    let mut k_block = [0u8; 64];
    if key.len() > 64 {
        let mut h = Sha256::new();
        h.update(key);
        let digest = h.finalize();
        k_block[..32].copy_from_slice(&digest);
    } else {
        k_block[..key.len()].copy_from_slice(key);
    }
    let mut o_key_pad = [0x5cu8; 64];
    let mut i_key_pad = [0x36u8; 64];
    for i in 0..64 {
        o_key_pad[i] ^= k_block[i];
        i_key_pad[i] ^= k_block[i];
    }
    let mut inner = Sha256::new();
    inner.update(i_key_pad);
    inner.update(data);
    let inner_hash = inner.finalize();

    let mut outer = Sha256::new();
    outer.update(o_key_pad);
    outer.update(inner_hash);
    let out = outer.finalize();
    let mut res = [0u8; 32];
    res.copy_from_slice(&out);
    res
}

pub fn sha256_hex(data: &[u8]) -> String {
    let mut h = Sha256::new();
    h.update(data);
    hex_encode(&h.finalize())
}

pub fn ct_eq(a: &[u8], b: &[u8]) -> bool {
    if a.len() != b.len() {
        return false;
    }
    let mut diff = 0u8;
    for (x, y) in a.iter().zip(b.iter()) {
        diff |= x ^ y;
    }
    diff == 0
}

/// Exact match with Python `bridge_activity.client_alias(static_key, b"oauth", raw_client_id)`.
pub fn client_alias(static_key: &[u8], kind: &[u8], raw_id: &[u8]) -> String {
    let prefix = b"bridge-activity/1/";
    let mut msg = Vec::with_capacity(prefix.len() + kind.len() + 1 + raw_id.len());
    msg.extend_from_slice(prefix);
    msg.extend_from_slice(kind);
    msg.push(b'/');
    msg.extend_from_slice(raw_id);
    let digest = hmac_sha256(static_key, &msg);
    hex_encode(&digest)[..24].to_string()
}

pub fn load_env_var(runtime_dir: &Path, key: &str) -> Option<String> {
    if let Ok(val) = std::env::var(key) {
        let trimmed = val.trim().to_string();
        if !trimmed.is_empty() {
            return Some(trimmed);
        }
    }
    let env_path = runtime_dir.join(".env");
    let raw = fs::read_to_string(env_path).ok()?;
    let prefix = format!("{key}=");
    for line in raw.lines() {
        let trimmed = line.trim();
        let body = trimmed.strip_prefix("export ").map(str::trim).unwrap_or(trimmed);
        if let Some(rest) = body.strip_prefix(&prefix) {
            let unquoted = rest.trim().trim_matches('"').trim_matches('\'').to_string();
            if !unquoted.is_empty() {
                return Some(unquoted);
            }
        }
    }
    None
}

pub fn load_env_token(runtime_dir: &Path) -> Option<String> {
    load_env_var(runtime_dir, "MCP_AUTH_TOKEN").filter(|v| v.len() >= 16)
}

#[derive(Debug, Clone)]
pub struct Principal {
    pub id: String,
    pub owner: bool,
    pub client_name: String,
    pub forbidden: Vec<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct EligibleClient {
    pub alias: String,
    pub name: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct HostIdentity {
    pub version: u64,
    pub device_id: String,
    pub board_id: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
struct SealedHostIdentity {
    version: u64,
    device_id: String,
    board_id: String,
    seal: String,
}

pub fn load_or_create_host_identity(state_dir: &Path, static_key: &[u8]) -> Result<HostIdentity, String> {
    let path = state_dir.join("own_host_identity.json");
    if path.exists() {
        let raw = fs::read_to_string(&path).map_err(|_| "Cannot read host identity".to_string())?;
        let sealed: SealedHostIdentity =
            serde_json::from_str(&raw).map_err(|_| "Invalid host identity JSON".to_string())?;
        let msg = format!("own-host-identity/1/{}/{}", sealed.device_id, sealed.board_id);
        let expected = hex_encode(&hmac_sha256(static_key, msg.as_bytes()));
        if !ct_eq(sealed.seal.as_bytes(), expected.as_bytes()) {
            return Err("Host identity seal mismatch".to_string());
        }
        return Ok(HostIdentity {
            version: sealed.version,
            device_id: sealed.device_id,
            board_id: sealed.board_id,
        });
    }

    let device_id = uuid::Uuid::new_v4().to_string();
    let mut board_id = uuid::Uuid::new_v4().to_string();
    while board_id == device_id {
        board_id = uuid::Uuid::new_v4().to_string();
    }
    let msg = format!("own-host-identity/1/{}/{}", device_id, board_id);
    let seal = hex_encode(&hmac_sha256(static_key, msg.as_bytes()));
    let sealed = SealedHostIdentity {
        version: 1,
        device_id: device_id.clone(),
        board_id: board_id.clone(),
        seal,
    };
    let bytes = serde_json::to_vec(&sealed).map_err(|_| "Encode identity failed".to_string())?;
    atomic_write_private(&path, &bytes)?;
    Ok(HostIdentity {
        version: 1,
        device_id,
        board_id,
    })
}

pub fn atomic_write_private(path: &Path, bytes: &[u8]) -> Result<(), String> {
    let parent = path.parent().ok_or_else(|| "Missing parent dir".to_string())?;
    fs::create_dir_all(parent).map_err(|e| format!("create_dir_all: {e}"))?;
    let tmp = parent.join(format!(".own-tmp-{}", uuid::Uuid::new_v4().simple()));
    fs::write(&tmp, bytes).map_err(|e| format!("write tmp: {e}"))?;
    let _ = fs::set_permissions(&tmp, fs::Permissions::from_mode(0o600));
    fs::rename(&tmp, path).map_err(|e| {
        let _ = fs::remove_file(&tmp);
        format!("rename: {e}")
    })?;
    Ok(())
}

/// Reads existing `oauth_state.json` (created by OAuth 2.1 proxy) to verify Bearer tokens
/// and enumerate approved eligible clients with ZERO re-auth required.
pub fn read_oauth_state(state_dir: &Path) -> Value {
    let path = state_dir.join("oauth_state.json");
    fs::read_to_string(path)
        .ok()
        .and_then(|s| serde_json::from_str(&s).ok())
        .unwrap_or_else(|| json!({"clients": {}, "access_tokens": {}, "refresh_tokens": {}}))
}

pub fn eligible_oauth_clients(state_dir: &Path, static_key: &[u8]) -> Vec<EligibleClient> {
    let state = read_oauth_state(state_dir);
    let mut out = Vec::new();
    let mut seen = HashSet::new();
    if let Some(clients) = state.get("clients").and_then(|v| v.as_object()) {
        for (cid, rec) in clients {
            let approved = rec.get("approved").and_then(|v| v.as_bool()).unwrap_or(false);
            if !approved {
                continue;
            }
            let alias = client_alias(static_key, b"oauth", cid.as_bytes());
            if seen.insert(alias.clone()) {
                let name = rec
                    .get("client_name")
                    .and_then(|v| v.as_str())
                    .filter(|s| !s.trim().is_empty())
                    .unwrap_or("OAuth client")
                    .to_string();
                out.push(EligibleClient { alias, name });
            }
        }
    }
    out.sort_by(|a, b| a.name.to_lowercase().cmp(&b.name.to_lowercase()).then(a.alias.cmp(&b.alias)));
    out
}

pub fn authenticate_bearer(
    bearer: &str,
    is_loopback: bool,
    static_token: &str,
    state_dir: &Path,
) -> Option<Principal> {
    if is_loopback && ct_eq(bearer.as_bytes(), static_token.as_bytes()) {
        return Some(Principal {
            id: "owner".to_string(),
            owner: true,
            client_name: "This Mac (owner)".to_string(),
            forbidden: vec![static_token.to_string()],
        });
    }
    let token_hash = sha256_hex(bearer.as_bytes());
    let state = read_oauth_state(state_dir);
    let now = now_secs();
    let tok = state.get("access_tokens")?.get(&token_hash)?;
    let exp = tok.get("exp").and_then(|v| v.as_f64()).unwrap_or(0.0);
    if exp <= now {
        return None;
    }
    let cid = tok.get("client_id").and_then(|v| v.as_str())?;
    let client_rec = state.get("clients")?.get(cid)?;
    if !client_rec.get("approved").and_then(|v| v.as_bool()).unwrap_or(false) {
        return None;
    }
    let alias = client_alias(static_token.as_bytes(), b"oauth", cid.as_bytes());
    let name = client_rec
        .get("client_name")
        .and_then(|v| v.as_str())
        .unwrap_or("OAuth client")
        .to_string();
    Some(Principal {
        id: alias,
        owner: false,
        client_name: name,
        forbidden: vec![bearer.to_string(), static_token.to_string(), cid.to_string()],
    })
}

#[allow(dead_code)]
pub fn read_allowed_roots(state_dir: &Path) -> Vec<PathBuf> {
    let settings_path = state_dir.join("runtime_settings.json");
    if let Ok(raw) = fs::read_to_string(settings_path) {
        if let Ok(val) = serde_json::from_str::<Value>(&raw) {
            if let Some(arr) = val.get("allowed_roots").and_then(|v| v.as_array()) {
                return arr
                    .iter()
                    .filter_map(|v| v.as_str().map(PathBuf::from))
                    .collect();
            }
        }
    }
    Vec::new()
}

pub struct ActivityTracker {
    state_dir: PathBuf,
    lock: std::sync::Mutex<()>,
}

impl ActivityTracker {
    pub fn new(state_dir: PathBuf) -> Self {
        Self {
            state_dir,
            lock: std::sync::Mutex::new(()),
        }
    }

    pub fn record_call(&self, principal: &Principal, tool: &str, ok: bool, duration_ms: u64) {
        let _guard = self.lock.lock();
        record_activity(&self.state_dir, &principal.id, &principal.client_name, tool, ok, duration_ms);
    }
}

pub fn record_activity(state_dir: &Path, client_id: &str, client_name: &str, tool: &str, ok: bool, duration_ms: u64) {
    let path = state_dir.join("bridge_activity.json");
    let now = now_secs();
    let mut doc: Value = fs::read_to_string(&path)
        .ok()
        .and_then(|s| serde_json::from_str(&s).ok())
        .unwrap_or_else(|| {
            json!({
                "version": 1,
                "server_started_at": now,
                "updated_at": now,
                "clients": [],
                "active": [],
                "recent": []
            })
        });
    doc["updated_at"] = json!(now);

    if let Some(clients) = doc.get_mut("clients").and_then(|v| v.as_array_mut()) {
        if let Some(existing) = clients.iter_mut().find(|c| c.get("id").and_then(|v| v.as_str()) == Some(client_id)) {
            existing["last_seen"] = json!(now);
            existing["name"] = json!(client_name);
        } else {
            clients.push(json!({
                "id": client_id,
                "name": client_name,
                "kind": if client_id == "owner" { "local" } else { "oauth" },
                "last_seen": now
            }));
        }
    }
    if let Some(recent) = doc.get_mut("recent").and_then(|v| v.as_array_mut()) {
        let started_at = (now - (duration_ms as f64 / 1000.0)).max(0.0);
        recent.insert(
            0,
            json!({
                "id": uuid::Uuid::new_v4().simple().to_string()[..24],
                "client_id": client_id,
                "tool": tool,
                "started_at": started_at,
                "finished_at": now,
                "duration_ms": duration_ms,
                "outcome": if ok { "success" } else { "failure" }
            }),
        );
        if recent.len() > 60 {
            recent.truncate(60);
        }
    }
    if let Ok(bytes) = serde_json::to_vec(&doc) {
        let _ = atomic_write_private(&path, &bytes);
    }
}

#[allow(dead_code)]
pub fn load_client_policy(state_dir: &Path) -> Value {
    let path = state_dir.join("own_client_policy.json");
    fs::read_to_string(path)
        .ok()
        .and_then(|s| serde_json::from_str(&s).ok())
        .unwrap_or_else(|| json!({"version": 1, "revision": 0, "grants": HashMap::<String, Value>::new()}))
}
