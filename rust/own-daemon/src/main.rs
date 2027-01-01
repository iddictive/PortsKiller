mod auth;
mod board;
mod federation;

use crate::auth::{
    authenticate_bearer, eligible_oauth_clients, load_env_token, load_env_var,
    load_or_create_host_identity, now_secs, read_oauth_state, ActivityTracker, HostIdentity,
    Principal,
};
use crate::board::BoardStore;
use crate::federation::{build_federation_catalog, read_federated_skill};
use axum::extract::{ConnectInfo, State};
use axum::http::{HeaderMap, HeaderValue, StatusCode};
use axum::response::{IntoResponse, Response};
use axum::routing::{get, post};
use axum::{Json, Router};
use serde_json::{json, Value};
use std::collections::HashSet;
use std::fs;
use std::net::SocketAddr;
use std::path::{Path, PathBuf};
use std::process::Command;
use std::sync::Arc;
use tokio::net::TcpListener;

#[derive(Clone)]
struct AppState {
    runtime_dir: PathBuf,
    state_dir: PathBuf,
    static_token: String,
    public_base_url: String,
    board: Arc<BoardStore>,
    host_identity: HostIdentity,
    activity: Arc<ActivityTracker>,
}

fn default_app_support() -> PathBuf {
    let home = std::env::var("HOME").map(PathBuf::from).unwrap_or_else(|_| PathBuf::from("/tmp"));
    home.join("Library/Application Support/PortsKiller")
}

fn extract_bearer(headers: &HeaderMap) -> Option<String> {
    let raw = headers.get(axum::http::header::AUTHORIZATION)?.to_str().ok()?;
    let mut parts = raw.splitn(2, char::is_whitespace);
    let scheme = parts.next()?;
    let token = parts.next()?.trim();
    if scheme.eq_ignore_ascii_case("bearer") && !token.is_empty() {
        Some(token.to_string())
    } else {
        None
    }
}

fn request_is_direct_loopback(headers: &HeaderMap, addr: SocketAddr) -> bool {
    if !addr.ip().is_loopback() {
        return false;
    }
    for key in ["forwarded", "x-forwarded-for", "x-forwarded-host", "x-forwarded-proto"] {
        if headers.contains_key(key) {
            return false;
        }
    }
    true
}

fn request_base_url(headers: &HeaderMap, fallback: &str) -> String {
    if let Some(host) = headers.get("x-forwarded-host").or_else(|| headers.get("host")).and_then(|v| v.to_str().ok()) {
        let proto = headers
            .get("x-forwarded-proto")
            .and_then(|v| v.to_str().ok())
            .unwrap_or_else(|| if host.ends_with(".ts.net") { "https" } else { "http" });
        if host.starts_with("127.0.0.1") || host.starts_with("localhost") || host.ends_with(".ts.net") {
            return format!("{proto}://{host}");
        }
    }
    fallback.trim_end_matches('/').to_string()
}

fn unauthorized_response(base_url: &str, detail: &str) -> Response {
    let www = format!(
        "Bearer realm=\"gemini-mac-mcp\", resource_metadata=\"{base_url}/.well-known/oauth-protected-resource\""
    );
    let mut resp = (
        StatusCode::UNAUTHORIZED,
        Json(json!({"error": "unauthorized", "detail": detail})),
    )
        .into_response();
    if let Ok(hv) = HeaderValue::from_str(&www) {
        resp.headers_mut().insert(axum::http::header::WWW_AUTHENTICATE, hv);
    }
    resp.headers_mut().insert(axum::http::header::CACHE_CONTROL, HeaderValue::from_static("no-store"));
    resp
}

fn no_store_json(status: StatusCode, body: Value) -> Response {
    let mut resp = (status, Json(body)).into_response();
    resp.headers_mut().insert(axum::http::header::CACHE_CONTROL, HeaderValue::from_static("no-store"));
    resp
}

async fn health() -> impl IntoResponse {
    no_store_json(
        StatusCode::OK,
        json!({
            "ok": true,
            "engine": "own-daemon-rust",
            "version": "0.17.0",
            "ts": now_secs()
        }),
    )
}

async fn oauth_protected_resource(State(st): State<AppState>, headers: HeaderMap) -> Response {
    let base = request_base_url(&headers, &st.public_base_url);
    no_store_json(
        StatusCode::OK,
        json!({
            "resource": format!("{base}/mcp"),
            "authorization_servers": [base],
            "bearer_methods_supported": ["header"],
            "scopes_supported": ["mcp"]
        }),
    )
}

async fn oauth_authorization_server(State(st): State<AppState>, headers: HeaderMap) -> Response {
    let base = request_base_url(&headers, &st.public_base_url);
    no_store_json(
        StatusCode::OK,
        json!({
            "issuer": base,
            "authorization_endpoint": format!("{base}/authorize"),
            "token_endpoint": format!("{base}/token"),
            "registration_endpoint": format!("{base}/register"),
            "response_types_supported": ["code"],
            "grant_types_supported": ["authorization_code", "refresh_token"],
            "token_endpoint_auth_methods_supported": ["none", "client_secret_post"],
            "code_challenge_methods_supported": ["S256"],
            "scopes_supported": ["mcp"]
        }),
    )
}

fn authenticate_request(st: &AppState, headers: &HeaderMap, addr: SocketAddr) -> Result<Principal, Response> {
    let base = request_base_url(headers, &st.public_base_url);
    let Some(token) = extract_bearer(headers) else {
        return Err(unauthorized_response(&base, "Missing or malformed Bearer token"));
    };
    let is_loopback = request_is_direct_loopback(headers, addr);
    authenticate_bearer(&token, is_loopback, &st.static_token, &st.state_dir)
        .ok_or_else(|| unauthorized_response(&base, "Invalid or expired Bearer token"))
}

async fn get_owner_board(
    State(st): State<AppState>,
    ConnectInfo(addr): ConnectInfo<SocketAddr>,
    headers: HeaderMap,
) -> Response {
    let principal = match authenticate_request(&st, &headers, addr) {
        Ok(p) => p,
        Err(r) => return r,
    };
    if !principal.owner {
        return no_store_json(
            StatusCode::FORBIDDEN,
            json!({"ok": false, "code": "denied", "error": "Only the local owner can use this board endpoint."}),
        );
    }
    let clients = eligible_oauth_clients(&st.state_dir, st.static_token.as_bytes());
    match st.board.list(&principal) {
        Ok(board) => no_store_json(
            StatusCode::OK,
            json!({
                "ok": true,
                "engine": "own-daemon-rust",
                "identity": st.host_identity,
                "board": board,
                "eligible_clients": clients
            }),
        ),
        Err(err) => no_store_json(
            StatusCode::from_u16(err.http_status()).unwrap_or(StatusCode::BAD_REQUEST),
            json!({"ok": false, "code": err.code, "error": err.message}),
        ),
    }
}

async fn post_owner_board(
    State(st): State<AppState>,
    ConnectInfo(addr): ConnectInfo<SocketAddr>,
    headers: HeaderMap,
    Json(payload): Json<Value>,
) -> Response {
    let principal = match authenticate_request(&st, &headers, addr) {
        Ok(p) => p,
        Err(r) => return r,
    };
    if !principal.owner {
        return no_store_json(
            StatusCode::FORBIDDEN,
            json!({"ok": false, "code": "denied", "error": "Only the local owner can use this board endpoint."}),
        );
    }
    let clients = eligible_oauth_clients(&st.state_dir, st.static_token.as_bytes());
    let eligible: HashSet<String> = clients.iter().map(|c| c.alias.clone()).collect();
    match st.board.manage(&principal, &payload, &eligible) {
        Ok(board) => no_store_json(
            StatusCode::OK,
            json!({
                "ok": true,
                "engine": "own-daemon-rust",
                "identity": st.host_identity,
                "board": board,
                "eligible_clients": clients
            }),
        ),
        Err(err) => no_store_json(
            StatusCode::from_u16(err.http_status()).unwrap_or(StatusCode::BAD_REQUEST),
            json!({"ok": false, "code": err.code, "error": err.message}),
        ),
    }
}

fn read_runtime_allowed_roots(state_dir: &Path, runtime_dir: &Path) -> Vec<PathBuf> {
    let settings_path = state_dir.join("runtime_settings.json");
    if let Ok(raw) = fs::read_to_string(settings_path) {
        if let Ok(v) = serde_json::from_str::<Value>(&raw) {
            if let Some(arr) = v.get("allowed_roots").and_then(|x| x.as_array()) {
                let roots: Vec<PathBuf> = arr
                    .iter()
                    .filter_map(|x| x.as_str())
                    .map(PathBuf::from)
                    .filter(|p| p.is_dir())
                    .collect();
                if !roots.is_empty() {
                    return roots;
                }
            }
        }
    }
    if let Some(env_roots) = load_env_var(runtime_dir, "ALLOWED_ROOTS") {
        let roots: Vec<PathBuf> = env_roots
            .split(',')
            .map(str::trim)
            .filter(|s| !s.is_empty())
            .map(PathBuf::from)
            .filter(|p| p.is_dir())
            .collect();
        if !roots.is_empty() {
            return roots;
        }
    }
    Vec::new()
}

fn load_client_policy(state_dir: &Path) -> Value {
    let path = state_dir.join("own_client_policy.json");
    fs::read_to_string(path)
        .ok()
        .and_then(|s| serde_json::from_str(&s).ok())
        .unwrap_or_else(|| json!({"version": 1, "revision": 0, "updated_at": 0.0, "grants": {}}))
}

async fn get_owner_client_policy(
    State(st): State<AppState>,
    ConnectInfo(addr): ConnectInfo<SocketAddr>,
    headers: HeaderMap,
) -> Response {
    let principal = match authenticate_request(&st, &headers, addr) {
        Ok(p) => p,
        Err(r) => return r,
    };
    if !principal.owner {
        return no_store_json(StatusCode::FORBIDDEN, json!({"ok": false, "code": "denied"}));
    }
    let policy = load_client_policy(&st.state_dir);
    let board_state = st.board.list(&principal).ok();
    let oauth = read_oauth_state(&st.state_dir);
    let now = now_secs();
    let mut live_cids: HashSet<String> = HashSet::new();
    for bucket in ["access_tokens", "refresh_tokens"] {
        if let Some(map) = oauth.get(bucket).and_then(|v| v.as_object()) {
            for rec in map.values() {
                if rec.get("exp").and_then(|v| v.as_f64()).unwrap_or(0.0) > now {
                    if let Some(cid) = rec.get("client_id").and_then(|v| v.as_str()) {
                        live_cids.insert(cid.to_string());
                    }
                }
            }
        }
    }
    let live_aliases: HashSet<String> = live_cids
        .iter()
        .map(|cid| auth::client_alias(st.static_token.as_bytes(), b"oauth", cid.as_bytes()))
        .collect();
    let clients: Vec<Value> = eligible_oauth_clients(&st.state_dir, st.static_token.as_bytes())
        .into_iter()
        .map(|c| {
            let connected = live_aliases.contains(&c.alias);
            json!({"alias": c.alias, "name": c.name, "connected": connected})
        })
        .collect();
    let host_roots: Vec<String> = read_runtime_allowed_roots(&st.state_dir, &st.runtime_dir)
        .into_iter()
        .map(|p| p.to_string_lossy().to_string())
        .collect();

    no_store_json(
        StatusCode::OK,
        json!({
            "ok": true,
            "policy": policy,
            "eligible_clients": clients,
            "legacy_client_alias": null,
            "supported_capabilities": ["file_read", "file_write", "metadata", "trash"],
            "host_roots": host_roots,
            "board_revision": board_state.as_ref().and_then(|b| b.get("revision").and_then(|v| v.as_u64())),
            "board_members": board_state.as_ref().and_then(|b| b.get("client_aliases").cloned()).unwrap_or_else(|| json!([])),
            "board_enabled": board_state.as_ref().and_then(|b| b.get("enabled").and_then(|v| v.as_bool())).unwrap_or(false)
        }),
    )
}

async fn post_owner_client_policy(
    State(st): State<AppState>,
    ConnectInfo(addr): ConnectInfo<SocketAddr>,
    headers: HeaderMap,
    Json(payload): Json<Value>,
) -> Response {
    let principal = match authenticate_request(&st, &headers, addr) {
        Ok(p) => p,
        Err(r) => return r,
    };
    if !principal.owner {
        return no_store_json(StatusCode::FORBIDDEN, json!({"ok": false, "code": "denied"}));
    }
    let action = payload.get("action").and_then(|v| v.as_str()).unwrap_or("");
    let alias = payload.get("alias").and_then(|v| v.as_str()).unwrap_or("");
    let clients = eligible_oauth_clients(&st.state_dir, st.static_token.as_bytes());
    let eligible: HashSet<String> = clients.iter().map(|c| c.alias.clone()).collect();

    if action == "board_access" {
        let enabled = payload.get("enabled").and_then(|v| v.as_bool()).unwrap_or(false);
        let board_rev = payload.get("board_revision").and_then(|v| v.as_u64()).unwrap_or(0);
        let req = json!({
            "action": if enabled { "invite" } else { "remove_invite" },
            "expected_revision": board_rev,
            "client_alias": alias
        });
        if let Err(err) = st.board.manage(&principal, &req, &eligible) {
            return no_store_json(
                StatusCode::from_u16(err.http_status()).unwrap_or(StatusCode::BAD_REQUEST),
                json!({"ok": false, "code": err.code, "error": err.message}),
            );
        }
    } else if action == "set" || action == "revoke" {
        let mut policy = load_client_policy(&st.state_dir);
        let rev = policy.get("revision").and_then(|v| v.as_u64()).unwrap_or(0);
        if payload.get("expected_revision").and_then(|v| v.as_u64()) != Some(rev) {
            return no_store_json(StatusCode::CONFLICT, json!({"ok": false, "code": "conflict"}));
        }
        if action == "set" {
            policy["grants"].as_object_mut().unwrap().insert(
                alias.to_string(),
                json!({
                    "capabilities": payload.get("capabilities").cloned().unwrap_or_else(|| json!([])),
                    "roots": payload.get("roots").cloned().unwrap_or_else(|| json!([])),
                    "expires_at": payload.get("expires_at").cloned().unwrap_or(Value::Null),
                    "updated_at": now_secs()
                }),
            );
        } else {
            policy["grants"].as_object_mut().unwrap().remove(alias);
        }
        policy.as_object_mut().unwrap().insert("revision".into(), json!(rev + 1));
        policy.as_object_mut().unwrap().insert("updated_at".into(), json!(now_secs()));
        if let Ok(bytes) = serde_json::to_vec(&policy) {
            let _ = auth::atomic_write_private(&st.state_dir.join("own_client_policy.json"), &bytes);
        }
    }
    get_owner_client_policy(State(st), ConnectInfo(addr), headers).await
}

async fn owner_device_authorization(
    State(st): State<AppState>,
    ConnectInfo(addr): ConnectInfo<SocketAddr>,
    headers: HeaderMap,
) -> Response {
    let principal = match authenticate_request(&st, &headers, addr) {
        Ok(p) => p,
        Err(r) => return r,
    };
    if !principal.owner {
        return no_store_json(StatusCode::FORBIDDEN, json!({"ok": false, "code": "denied"}));
    }
    no_store_json(
        StatusCode::OK,
        json!({
            "ok": true,
            "enabled": false,
            "pairing_open_until": null,
            "requests": []
        }),
    )
}

fn mcp_tools_list() -> Value {
    json!([
        {
            "name": "own_context",
            "description": "One-call meta-harness bootstrap: active OWN Kanban tasks, board revision, and federated Codex/Antigravity MCP server inventory.",
            "inputSchema": {"type": "object", "properties": {}, "additionalProperties": false}
        },
        {
            "name": "own_catalog",
            "description": "List all federated MCP servers across Codex and Antigravity plus unified ~/.ai-core/skills catalog.",
            "inputSchema": {"type": "object", "properties": {}, "additionalProperties": false}
        },
        {
            "name": "own_skill_read",
            "description": "Read a shared ~/.ai-core skill SKILL.md by slug (secret-redacted).",
            "inputSchema": {
                "type": "object",
                "properties": {"slug": {"type": "string", "description": "Skill folder slug, e.g. page-structure-p"}},
                "required": ["slug"]
            }
        },
        {
            "name": "board_list",
            "description": "Read the cooperative OWN Kanban task board (tasks, stages, dependencies, sessions, comments).",
            "inputSchema": {"type": "object", "properties": {}, "additionalProperties": false}
        },
        {
            "name": "board_manage",
            "description": "Mutate the OWN Kanban board (create, update, claim, release, complete, handoff, block, comment, move_stage, set_meta, bulk_create, approve, request_changes).",
            "inputSchema": {
                "type": "object",
                "properties": {
                    "action": {"type": "string"},
                    "expected_revision": {"type": "integer"},
                    "task_id": {"type": "string"},
                    "title": {"type": "string"},
                    "detail": {"type": "string"},
                    "stage": {"type": "string"},
                    "priority": {"type": "string"},
                    "target_provider": {"type": "string"},
                    "note": {"type": "string"},
                    "text": {"type": "string"},
                    "nonce": {"type": "string"},
                    "lease_seconds": {"type": "integer"}
                },
                "required": ["action"]
            }
        },
        {
            "name": "system_status",
            "description": "Return local OWN Rust daemon status, uptime, and host architecture.",
            "inputSchema": {"type": "object", "properties": {}, "additionalProperties": false}
        },
        {
            "name": "list_dir",
            "description": "List files in an authorized workspace directory.",
            "inputSchema": {
                "type": "object",
                "properties": {"path": {"type": "string"}},
                "required": ["path"]
            }
        },
        {
            "name": "read_file",
            "description": "Read a text file inside an authorized workspace root (capped at 128 KiB).",
            "inputSchema": {
                "type": "object",
                "properties": {"path": {"type": "string"}},
                "required": ["path"]
            }
        },
        {
            "name": "agy_conversations",
            "description": "List recent local Antigravity conversations via agy CLI.",
            "inputSchema": {"type": "object", "properties": {}, "additionalProperties": false}
        }
    ])
}

fn path_in_allowed_roots(candidate: &Path, roots: &[PathBuf]) -> Option<PathBuf> {
    let resolved = fs::canonicalize(candidate).ok()?;
    for root in roots {
        if let Ok(canon_root) = fs::canonicalize(root) {
            if resolved == canon_root || resolved.starts_with(&canon_root) {
                return Some(resolved);
            }
        }
    }
    None
}

fn execute_mcp_tool(st: &AppState, principal: &Principal, name: &str, args: &Value) -> Value {
    match name {
        "own_catalog" => build_federation_catalog(None),
        "own_skill_read" => {
            let slug = args.get("slug").and_then(|v| v.as_str()).unwrap_or("");
            read_federated_skill(slug, None)
        }
        "own_context" => {
            let catalog = build_federation_catalog(None);
            match st.board.build_own_context(principal, &catalog) {
                Ok(ctx) => ctx,
                Err(err) => json!({"ok": false, "code": err.code, "error": err.message}),
            }
        }
        "board_list" => match st.board.list(principal) {
            Ok(board) => json!({"ok": true, "board": board}),
            Err(err) => json!({"ok": false, "code": err.code, "error": err.message}),
        },
        "board_manage" => {
            let eligible: HashSet<String> = eligible_oauth_clients(&st.state_dir, st.static_token.as_bytes())
                .into_iter()
                .map(|c| c.alias)
                .collect();
            match st.board.manage(principal, args, &eligible) {
                Ok(board) => json!({"ok": true, "board": board}),
                Err(err) => json!({"ok": false, "code": err.code, "error": err.message}),
            }
        }
        "system_status" => json!({
            "ok": true,
            "engine": "own-daemon-rust",
            "version": "0.17.0",
            "os": std::env::consts::OS,
            "arch": std::env::consts::ARCH,
            "pid": std::process::id(),
            "ts": now_secs()
        }),
        "list_dir" => {
            if !principal.owner {
                return json!({"ok": false, "code": "denied", "error": "Directory listing requires owner or scoped file grant."});
            }
            let raw = args.get("path").and_then(|v| v.as_str()).unwrap_or("");
            let roots = read_runtime_allowed_roots(&st.state_dir, &st.runtime_dir);
            let Some(resolved) = path_in_allowed_roots(Path::new(raw), &roots) else {
                return json!({"ok": false, "code": "denied", "error": "Path is outside allowed workspace roots."});
            };
            let Ok(entries) = fs::read_dir(&resolved) else {
                return json!({"ok": false, "code": "invalid", "error": "Cannot read directory."});
            };
            let mut items: Vec<Value> = entries
                .flatten()
                .take(200)
                .filter_map(|e| {
                    let name = e.file_name().into_string().ok()?;
                    let is_dir = e.file_type().map(|t| t.is_dir()).unwrap_or(false);
                    Some(json!({"name": name, "type": if is_dir { "dir" } else { "file" }}))
                })
                .collect();
            items.sort_by(|a, b| a["name"].as_str().cmp(&b["name"].as_str()));
            json!({"ok": true, "entries": items})
        }
        "read_file" => {
            if !principal.owner {
                return json!({"ok": false, "code": "denied", "error": "File read requires owner or scoped file grant."});
            }
            let raw = args.get("path").and_then(|v| v.as_str()).unwrap_or("");
            let roots = read_runtime_allowed_roots(&st.state_dir, &st.runtime_dir);
            let Some(resolved) = path_in_allowed_roots(Path::new(raw), &roots) else {
                return json!({"ok": false, "code": "denied", "error": "Path is outside allowed workspace roots."});
            };
            let Ok(bytes) = fs::read(&resolved) else {
                return json!({"ok": false, "code": "invalid", "error": "Cannot read file."});
            };
            let limit = 128 * 1024;
            let truncated = bytes.len() > limit;
            let content = String::from_utf8_lossy(&bytes[..bytes.len().min(limit)]).to_string();
            json!({"ok": true, "content": content, "truncated": truncated})
        }
        "agy_conversations" => {
            if !principal.owner {
                return json!({"ok": false, "code": "denied", "error": "Owner-only tool."});
            }
            let home = std::env::var("HOME").unwrap_or_default();
            let agy = PathBuf::from(&home).join(".local/bin/agy");
            let out = Command::new(agy)
                .args(["conversations", "list"])
                .output();
            match out {
                Ok(o) if o.status.success() => json!({
                    "ok": true,
                    "output": String::from_utf8_lossy(&o.stdout).chars().take(16000).collect::<String>()
                }),
                _ => json!({"ok": false, "error": "agy CLI unavailable."}),
            }
        }
        _ => json!({"ok": false, "code": "not_found", "error": format!("Unknown tool '{name}'.")}),
    }
}

async fn handle_mcp_post(
    State(st): State<AppState>,
    ConnectInfo(addr): ConnectInfo<SocketAddr>,
    headers: HeaderMap,
    Json(rpc): Json<Value>,
) -> Response {
    let principal = match authenticate_request(&st, &headers, addr) {
        Ok(p) => p,
        Err(r) => return r,
    };
    let id = rpc.get("id").cloned();
    let method = rpc.get("method").and_then(|v| v.as_str()).unwrap_or("");
    let params = rpc.get("params").cloned().unwrap_or_else(|| json!({}));

    if method == "notifications/initialized" || id.is_none() {
        return StatusCode::ACCEPTED.into_response();
    }
    let req_id = id.unwrap();
    let started = std::time::Instant::now();

    let result = match method {
        "initialize" => json!({
            "protocolVersion": "2025-03-26",
            "capabilities": {
                "tools": {"listChanged": false}
            },
            "serverInfo": {
                "name": "own-daemon",
                "version": "0.17.0"
            }
        }),
        "ping" => json!({}),
        "tools/list" => json!({"tools": mcp_tools_list()}),
        "tools/call" => {
            let tool_name = params.get("name").and_then(|v| v.as_str()).unwrap_or("");
            let args = params.get("arguments").cloned().unwrap_or_else(|| json!({}));
            let payload = execute_mcp_tool(&st, &principal, tool_name, &args);
            let ok = payload.get("ok").and_then(|v| v.as_bool()).unwrap_or(true);
            let elapsed_ms = started.elapsed().as_millis() as u64;
            st.activity.record_call(&principal, tool_name, ok, elapsed_ms);
            let text = serde_json::to_string(&payload).unwrap_or_else(|_| "{}".to_string());
            json!({
                "content": [{"type": "text", "text": text}],
                "structuredContent": payload,
                "isError": !ok
            })
        }
        _ => {
            return no_store_json(
                StatusCode::OK,
                json!({
                    "jsonrpc": "2.0",
                    "id": req_id,
                    "error": {"code": -32601, "message": format!("Method not found: {method}")}
                }),
            );
        }
    };

    no_store_json(
        StatusCode::OK,
        json!({
            "jsonrpc": "2.0",
            "id": req_id,
            "result": result
        }),
    )
}

async fn handle_mcp_get_or_delete(
    State(st): State<AppState>,
    ConnectInfo(addr): ConnectInfo<SocketAddr>,
    headers: HeaderMap,
) -> Response {
    if let Err(r) = authenticate_request(&st, &headers, addr) {
        return r;
    }
    no_store_json(
        StatusCode::OK,
        json!({"ok": true, "engine": "own-daemon-rust", "transport": "streamable-http"}),
    )
}

fn build_router(state: AppState) -> Router {
    Router::new()
        .route("/health", get(health))
        .route("/.well-known/oauth-protected-resource", get(oauth_protected_resource))
        .route("/.well-known/oauth-authorization-server", get(oauth_authorization_server))
        .route("/own/board", get(get_owner_board).post(post_owner_board))
        .route("/own/client-policy", get(get_owner_client_policy).post(post_owner_client_policy))
        .route(
            "/own/device-authorization",
            get(owner_device_authorization).post(owner_device_authorization),
        )
        .route("/mcp", post(handle_mcp_post).get(handle_mcp_get_or_delete).delete(handle_mcp_get_or_delete))
        .with_state(state)
}

#[tokio::main]
async fn main() {
    let support = default_app_support();
    let runtime_dir = std::env::var("OWN_RUNTIME_DIR")
        .map(PathBuf::from)
        .unwrap_or_else(|_| support.join("gemini-mac-mcp"));
    let state_dir = std::env::var("OWN_STATE_DIR")
        .or_else(|_| std::env::var("GEMINI_STATE_DIR"))
        .map(PathBuf::from)
        .unwrap_or_else(|_| support.join("MacMCPState"));

    let Some(static_token) = load_env_token(&runtime_dir) else {
        eprintln!("own-daemon: MCP_AUTH_TOKEN missing from env or {}/.env", runtime_dir.display());
        std::process::exit(2);
    };

    let host_identity = match load_or_create_host_identity(&state_dir, static_token.as_bytes()) {
        Ok(id) => id,
        Err(err) => {
            eprintln!("own-daemon: host identity verification failed: {err}");
            std::process::exit(3);
        }
    };

    let host = load_env_var(&runtime_dir, "MCP_HOST").unwrap_or_else(|| "127.0.0.1".to_string());
    let port: u16 = load_env_var(&runtime_dir, "MCP_PORT")
        .and_then(|p| p.parse().ok())
        .unwrap_or(8787);
    let public_base_url = load_env_var(&runtime_dir, "PUBLIC_BASE_URL")
        .unwrap_or_else(|| format!("http://{host}:{port}"));

    let board = Arc::new(BoardStore::new(state_dir.join("own_board.json")));
    let activity = Arc::new(ActivityTracker::new(state_dir.clone()));

    let state = AppState {
        runtime_dir,
        state_dir,
        static_token,
        public_base_url,
        board,
        host_identity,
        activity,
    };

    let app = build_router(state);
    let bind_addr = format!("{host}:{port}");
    let listener = match TcpListener::bind(&bind_addr).await {
        Ok(l) => l,
        Err(err) => {
            eprintln!("own-daemon: failed to bind {bind_addr}: {err}");
            std::process::exit(1);
        }
    };
    eprintln!("own-daemon-rust listening on http://{bind_addr}");
    if let Err(err) = axum::serve(
        listener,
        app.into_make_service_with_connect_info::<SocketAddr>(),
    )
    .await
    {
        eprintln!("own-daemon: server exited with error: {err}");
        std::process::exit(1);
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::collections::HashSet;

    #[test]
    fn hmac_alias_matches_python_contract() {
        let alias = auth::client_alias(b"test-static-key-0123456789abcdef", b"oauth", b"client-1");
        assert_eq!(alias.len(), 24);
        assert!(board::is_valid_alias(&alias));
    }

    #[test]
    fn board_v3_dag_sessions_and_cas_work() {
        let dir = std::env::temp_dir().join(format!("own-daemon-test-{}", uuid::Uuid::new_v4().simple()));
        fs::create_dir_all(&dir).unwrap();
        let store = BoardStore::new(dir.join("own_board.json"));
        let owner = Principal {
            id: "owner".into(),
            owner: true,
            client_name: "owner".into(),
            forbidden: vec!["sk-supersecretvalue123456789".into()],
        };
        let eligible = HashSet::new();

        let b0 = store.list(&owner).unwrap();
        assert_eq!(b0["revision"], 0);

        let b1 = store
            .manage(
                &owner,
                &json!({"action": "configure", "expected_revision": 0, "project_name": "OWN", "enabled": false}),
                &eligible,
            )
            .unwrap();
        assert_eq!(b1["revision"], 1);

        let b2 = store
            .manage(
                &owner,
                &json!({
                    "action": "bulk_create",
                    "expected_revision": 1,
                    "tasks": [
                        {"temp_id": "a", "title": "Build Rust daemon", "priority": "urgent", "target_provider": "codex"},
                        {"temp_id": "b", "title": "Verify MCP", "depends_on": ["a"], "target_provider": "antigravity"}
                    ]
                }),
                &eligible,
            )
            .unwrap();
        assert_eq!(b2["tasks"].as_array().unwrap().len(), 2);
        let id_a = b2["tasks"][0]["id"].as_str().unwrap().to_string();
        let id_b = b2["tasks"][1]["id"].as_str().unwrap().to_string();
        assert_eq!(b2["tasks"][1]["depends_on"][0], id_a);

        // Cycle must be rejected
        let cyc = store.manage(
            &owner,
            &json!({"action": "set_meta", "expected_revision": 1, "task_id": id_a, "depends_on": [id_b]}),
            &eligible,
        );
        assert!(cyc.is_err());

        // Secret redaction must reject forbidden text
        let sec = store.manage(
            &owner,
            &json!({"action": "create", "expected_revision": 2, "title": "Leak sk-supersecretvalue123456789"}),
            &eligible,
        );
        assert!(sec.is_err());

        // Session upsert & approve
        let b3 = store
            .manage(
                &owner,
                &json!({
                    "action": "upsert_session",
                    "task_id": id_a,
                    "provider": "codex",
                    "external_session_id": "sess-01",
                    "state": "completed",
                    "summary": "Rust daemon built"
                }),
                &eligible,
            )
            .unwrap();
        assert_eq!(b3["tasks"][0]["sessions"].as_array().unwrap().len(), 1);

        let b4 = store
            .manage(&owner, &json!({"action": "approve", "expected_revision": 1, "task_id": id_a}), &eligible)
            .unwrap();
        assert_eq!(b4["tasks"][0]["stage"], "done");
        assert_eq!(b4["tasks"][0]["status"], "done");

        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn federation_scans_mcps_and_redacts_skills() {
        let dir = std::env::temp_dir().join(format!("own-fed-test-{}", uuid::Uuid::new_v4().simple()));
        fs::create_dir_all(dir.join(".codex")).unwrap();
        fs::write(
            dir.join(".codex/config.toml"),
            "[mcp_servers.own_board]\nurl = \"http://127.0.0.1:8787/mcp\"\n",
        )
        .unwrap();
        fs::create_dir_all(dir.join(".ai-core/skills/demo-skill")).unwrap();
        fs::write(
            dir.join(".ai-core/skills/demo-skill/SKILL.md"),
            "---\nname: demo-skill\ndescription: Demo with sk-1234567890abcdefghij\n---\nBody text\n",
        )
        .unwrap();
        let cat = build_federation_catalog(Some(&dir));
        assert_eq!(cat["counts"]["codex_mcps"], 1);
        assert_eq!(cat["counts"]["skills"], 1);
        let desc = cat["skills"][0]["description"].as_str().unwrap();
        assert!(!desc.contains("sk-1234567890"));
        assert!(desc.contains("[redacted]"));

        let skill = read_federated_skill("demo-skill", Some(&dir));
        assert_eq!(skill["ok"], true);
        assert!(!skill["content"].as_str().unwrap().contains("sk-1234567890"));
        let _ = fs::remove_dir_all(&dir);
    }

    #[tokio::test]
    async fn http_server_enforces_401_and_serves_board_and_mcp() {
        let dir = std::env::temp_dir().join(format!("own-http-test-{}", uuid::Uuid::new_v4().simple()));
        fs::create_dir_all(&dir).unwrap();
        let token = "test_static_token_abcdefghijklmnopqrstuvwxyz1234";
        let identity = load_or_create_host_identity(&dir, token.as_bytes()).unwrap();
        let state = AppState {
            runtime_dir: dir.clone(),
            state_dir: dir.clone(),
            static_token: token.to_string(),
            public_base_url: "http://127.0.0.1:8787".to_string(),
            board: Arc::new(BoardStore::new(dir.join("own_board.json"))),
            host_identity: identity,
            activity: Arc::new(ActivityTracker::new(dir.clone())),
        };
        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = listener.local_addr().unwrap();
        let server = tokio::spawn(async move {
            let _ = axum::serve(
                listener,
                build_router(state).into_make_service_with_connect_info::<SocketAddr>(),
            )
            .await;
        });

        async fn raw_http(addr: SocketAddr, req: String) -> String {
            tokio::task::spawn_blocking(move || {
                use std::io::{Read, Write};
                let mut stream = std::net::TcpStream::connect(addr).unwrap();
                stream.write_all(req.as_bytes()).unwrap();
                let mut buf = Vec::new();
                stream.read_to_end(&mut buf).unwrap();
                String::from_utf8_lossy(&buf).to_string()
            })
            .await
            .unwrap()
        }

        // 1. /health returns 200 own-daemon-rust
        let h = raw_http(addr, "GET /health HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: close\r\n\r\n".into()).await;
        assert!(h.starts_with("HTTP/1.1 200"), "health failed: {h}");
        assert!(h.contains("own-daemon-rust"));

        // 2. Unauth /mcp returns 401 with exact WWW-Authenticate header
        let unauth = raw_http(
            addr,
            "POST /mcp HTTP/1.1\r\nHost: 127.0.0.1\r\nContent-Type: application/json\r\nContent-Length: 2\r\nConnection: close\r\n\r\n{}".into(),
        )
        .await;
        assert!(unauth.starts_with("HTTP/1.1 401"), "unauth failed: {unauth}");
        assert!(unauth.to_ascii_lowercase().contains("bearer realm=\"gemini-mac-mcp\""));

        // 3. Auth /own/board returns 200 + identity + board
        let board_resp = raw_http(
            addr,
            format!("GET /own/board HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {token}\r\nConnection: close\r\n\r\n"),
        )
        .await;
        assert!(board_resp.starts_with("HTTP/1.1 200"), "board failed: {board_resp}");
        assert!(board_resp.contains("\"ok\":true") && board_resp.contains("\"board_id\""));

        // 4. Auth /mcp tools/call own_context returns 200 JSON-RPC
        let body = r#"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"own_context","arguments":{}}}"#;
        let mcp_resp = raw_http(
            addr,
            format!(
                "POST /mcp HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {token}\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{body}",
                body.len()
            ),
        )
        .await;
        assert!(mcp_resp.starts_with("HTTP/1.1 200"), "mcp failed: {mcp_resp}");
        assert!(mcp_resp.contains("own-daemon-rust") && mcp_resp.contains("active_tasks"));

        server.abort();
        let _ = fs::remove_dir_all(&dir);
    }
}
