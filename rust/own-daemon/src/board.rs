use crate::auth::{atomic_write_private, now_secs, Principal};
use serde_json::{json, Map, Value};
use std::collections::{HashMap, HashSet};
use std::fs;
use std::path::{Path, PathBuf};
use std::sync::Mutex;

const MAX_BOARD_BYTES: usize = 512 * 1024;
const MAX_TASKS: usize = 100;
const MAX_INVITED_CLIENTS: usize = 16;
const MAX_COMMENTS_PER_TASK: usize = 32;
const MAX_BOARD_COMMENTS: usize = 128;
const MAX_COMMENT_BYTES: usize = 1200;
const MAX_DEPENDS_PER_TASK: usize = 16;
const MAX_SESSIONS_PER_TASK: usize = 16;

const STAGES: &[&str] = &["backlog", "in_progress", "review", "blocked", "done"];
const PRIORITIES: &[&str] = &["low", "normal", "high", "urgent"];
const SESSION_PROVIDERS: &[&str] = &["codex", "antigravity", "claude", "cloud", "owner", "deepseek", "openai", "gemini", "ollama", "custom"];
const SESSION_STATES: &[&str] = &["running", "idle", "completed", "failed", "cancelled"];
const VERIFY_STATUSES: &[&str] = &["unknown", "passed", "failed", "skipped"];

#[derive(Debug, Clone)]
pub struct BoardError {
    pub code: &'static str,
    pub message: String,
}

impl BoardError {
    pub fn invalid(msg: impl Into<String>) -> Self {
        Self { code: "invalid", message: msg.into() }
    }
    pub fn denied(msg: impl Into<String>) -> Self {
        Self { code: "denied", message: msg.into() }
    }
    pub fn conflict() -> Self {
        Self { code: "conflict", message: "Board or task changed. Refresh and try again.".to_string() }
    }
    pub fn storage(msg: impl Into<String>) -> Self {
        Self { code: "storage", message: msg.into() }
    }
    pub fn http_status(&self) -> u16 {
        match self.code {
            "denied" => 403,
            "conflict" => 409,
            "storage" => 503,
            _ => 400,
        }
    }
}

pub fn is_hex_len(s: &str, expected: usize) -> bool {
    s.len() == expected && s.bytes().all(|b| matches!(b, b'0'..=b'9' | b'a'..=b'f'))
}

pub fn is_valid_alias(s: &str) -> bool {
    is_hex_len(s, 24)
}

pub fn is_valid_task_id(s: &str) -> bool {
    is_hex_len(s, 32)
}

pub fn is_valid_actor(s: &str) -> bool {
    s == "owner" || is_valid_alias(s)
}

pub fn is_valid_nonce(s: &str) -> bool {
    is_valid_task_id(s) || uuid::Uuid::parse_str(s).is_ok()
}

pub fn is_valid_target_provider(s: &str) -> bool {
    if matches!(s, "auto" | "codex" | "antigravity" | "claude" | "owner") {
        return true;
    }
    if let Some(rest) = s.strip_prefix("cloud:") {
        return is_valid_alias(rest);
    }
    false
}

fn contains_credential_or_private_path(s: &str, forbidden: &[String]) -> bool {
    for secret in forbidden {
        if !secret.is_empty() && s.contains(secret.as_str()) {
            return true;
        }
    }
    let lower = s.to_ascii_lowercase();
    for marker in ["bearer ", "authorization:", "password=", "password:", "api_key=", "api-key=", "secret=", "token="] {
        if lower.contains(marker) {
            return true;
        }
    }
    for prefix in ["gma_", "gmr_", "gmc_", "ghp_", "sk-"] {
        if let Some(idx) = lower.find(prefix) {
            let tail = &s[idx + prefix.len()..];
            let token_len = tail
                .bytes()
                .take_while(|b| b.is_ascii_alphanumeric() || *b == b'_' || *b == b'-')
                .count();
            if token_len >= 16 {
                return true;
            }
        }
    }
    for bad in ["/Users/", "/home/", "/private/", "/etc/", "/var/", "/tmp/", "/Library/", "/Volumes/", "~/.", "~/Library/"] {
        if s.contains(bad) {
            return true;
        }
    }
    false
}

pub fn validate_text(raw: Option<&Value>, limit: usize, forbidden: &[String], required: bool) -> Result<String, BoardError> {
    let text = raw
        .and_then(|v| v.as_str())
        .ok_or_else(|| BoardError::invalid("Task text must be plain text."))?
        .trim()
        .to_string();
    if (required && text.is_empty()) || text.len() > limit {
        return Err(BoardError::invalid("Task text is empty or exceeds its size budget."));
    }
    if text.bytes().any(|b| (b < 32 && b != b'\n' && b != b'\t') || b == 127) {
        return Err(BoardError::invalid("Task text contains unsupported characters."));
    }
    if contains_credential_or_private_path(&text, forbidden) {
        return Err(BoardError::invalid("Board text cannot contain credentials or private absolute paths."));
    }
    Ok(text)
}

fn new_hex_id() -> String {
    uuid::Uuid::new_v4().simple().to_string()
}

fn initial_board() -> Value {
    json!({
        "version": 2,
        "revision": 0,
        "updated_at": 0.0,
        "project_name": null,
        "enabled": false,
        "client_alias": null,
        "client_aliases": [],
        "tasks": []
    })
}

fn board_members(board: &Value) -> Vec<String> {
    if board.get("version").and_then(|v| v.as_u64()) == Some(1) {
        return board
            .get("client_alias")
            .and_then(|v| v.as_str())
            .map(|s| vec![s.to_string()])
            .unwrap_or_default();
    }
    board
        .get("client_aliases")
        .and_then(|v| v.as_array())
        .map(|arr| {
            arr.iter()
                .filter_map(|x| x.as_str().map(String::from))
                .collect()
        })
        .unwrap_or_default()
}

fn task_is_active(task: &Value, now: f64) -> bool {
    task.get("status").and_then(|v| v.as_str()) == Some("claimed")
        && task.get("lease_until").and_then(|v| v.as_f64()).map(|l| l > now).unwrap_or(false)
}

fn clear_claim(task: &mut Map<String, Value>) {
    task.insert("claimed_by".into(), Value::Null);
    task.insert("lease_until".into(), Value::Null);
}

fn derived_stage(task: &Value, now: f64) -> &'static str {
    if let Some(s) = task.get("stage").and_then(|v| v.as_str()) {
        if let Some(&found) = STAGES.iter().find(|&&x| x == s) {
            return found;
        }
    }
    match task.get("status").and_then(|v| v.as_str()) {
        Some("done") => "done",
        Some("blocked") => "blocked",
        Some("claimed") if task_is_active(task, now) => "in_progress",
        Some("todo") if task.get("handoff_note").and_then(|v| v.as_str()).map(|s| !s.is_empty()).unwrap_or(false) => "review",
        _ => "backlog",
    }
}

fn has_dependency_cycle(tasks: &[Value]) -> bool {
    let mut graph: HashMap<String, Vec<String>> = HashMap::new();
    for t in tasks {
        if let Some(id) = t.get("id").and_then(|v| v.as_str()) {
            let deps = t
                .get("depends_on")
                .and_then(|v| v.as_array())
                .map(|arr| arr.iter().filter_map(|x| x.as_str().map(String::from)).collect())
                .unwrap_or_default();
            graph.insert(id.to_string(), deps);
        }
    }
    let mut state: HashMap<String, u8> = HashMap::new();
    fn dfs(node: &str, graph: &HashMap<String, Vec<String>>, state: &mut HashMap<String, u8>) -> bool {
        state.insert(node.to_string(), 1);
        if let Some(deps) = graph.get(node) {
            for dep in deps {
                if !graph.contains_key(dep) {
                    continue;
                }
                match state.get(dep).copied().unwrap_or(0) {
                    1 => return true,
                    0 if dfs(dep, graph, state) => return true,
                    _ => {}
                }
            }
        }
        state.insert(node.to_string(), 2);
        false
    }
    for tid in graph.keys() {
        if state.get(tid).copied().unwrap_or(0) == 0 && dfs(tid, &graph, &mut state) {
            return true;
        }
    }
    false
}

fn replace_members(board: &mut Value, members: Vec<String>, enabled: bool, now: f64) {
    let old_set: HashSet<String> = board_members(board).into_iter().collect();
    let new_set: HashSet<String> = members.iter().cloned().collect();
    let removed: HashSet<String> = old_set.difference(&new_set).cloned().collect();

    if let Some(tasks) = board.get_mut("tasks").and_then(|v| v.as_array_mut()) {
        for task_val in tasks.iter_mut() {
            let Some(task) = task_val.as_object_mut() else { continue };
            let mut changed = false;
            if let Some(assigned) = task.get("assigned_to").and_then(|v| v.as_str()) {
                if removed.contains(assigned) {
                    task.insert("assigned_to".into(), Value::Null);
                    changed = true;
                }
            }
            if let Some(claimed) = task.get("claimed_by").and_then(|v| v.as_str()) {
                if removed.contains(claimed) {
                    task.insert("status".into(), Value::String("todo".into()));
                    clear_claim(task);
                    changed = true;
                }
            }
            if changed {
                let rev = task.get("revision").and_then(|v| v.as_u64()).unwrap_or(1);
                task.insert("revision".into(), json!(rev + 1));
                task.insert("updated_at".into(), json!(now));
            }
        }
    }
    let first = members.first().cloned().map(Value::String).unwrap_or(Value::Null);
    if let Some(obj) = board.as_object_mut() {
        obj.insert("version".into(), json!(2));
        obj.insert("enabled".into(), json!(enabled));
        obj.insert("client_alias".into(), first);
        obj.insert("client_aliases".into(), json!(members));
    }
}

pub struct BoardStore {
    path: PathBuf,
    lock: Mutex<()>,
}

impl BoardStore {
    pub fn new(path: PathBuf) -> Self {
        Self {
            path,
            lock: Mutex::new(()),
        }
    }

    fn read_unlocked(&self) -> Result<Value, BoardError> {
        if !self.path.exists() {
            return Ok(initial_board());
        }
        let raw = fs::read(&self.path).map_err(|_| BoardError::storage("Cannot read own_board.json"))?;
        if raw.len() > MAX_BOARD_BYTES {
            return Err(BoardError::storage("Board exceeds 512 KiB budget."));
        }
        let mut board: Value = serde_json::from_slice(&raw)
            .map_err(|_| BoardError::storage("Invalid own_board.json."))?;
        if board.get("version").and_then(|v| v.as_u64()) == Some(1) {
            let members = board_members(&board);
            if let Some(obj) = board.as_object_mut() {
                obj.insert("version".into(), json!(2));
                obj.insert("client_aliases".into(), json!(members));
            }
        }
        if let Some(tasks) = board.get_mut("tasks").and_then(|v| v.as_array_mut()) {
            for t in tasks.iter_mut() {
                if let Some(obj) = t.as_object_mut() {
                    obj.entry("comments".to_string()).or_insert_with(|| json!([]));
                }
            }
        }
        Ok(board)
    }

    fn write_unlocked(&self, board: &Value) -> Result<(), BoardError> {
        let bytes = serde_json::to_vec(board).map_err(|_| BoardError::storage("Serialize failed"))?;
        if bytes.len() > MAX_BOARD_BYTES {
            return Err(BoardError::invalid("Board storage budget reached."));
        }
        atomic_write_private(&self.path, &bytes).map_err(BoardError::storage)
    }

    fn check_permission(board: &Value, principal: &Principal, owner_read: bool) -> Result<(), BoardError> {
        if !is_valid_actor(&principal.id) || principal.owner != (principal.id == "owner") {
            return Err(BoardError::denied("Board access is not enabled for this client."));
        }
        if principal.owner && (owner_read || board.get("project_name").and_then(|v| v.as_str()).is_some()) {
            return Ok(());
        }
        let enabled = board.get("enabled").and_then(|v| v.as_bool()).unwrap_or(false);
        let members = board_members(board);
        if !enabled || !members.iter().any(|m| m == &principal.id) {
            return Err(BoardError::denied("Board access is not enabled for this client."));
        }
        Ok(())
    }

    fn project_response(board: &Value, principal: &Principal, now: f64) -> Value {
        let mut out = board.clone();
        if !principal.owner {
            if let Some(obj) = out.as_object_mut() {
                obj.remove("project_registry");
            }
        }
        if let Some(tasks) = out.get_mut("tasks").and_then(|v| v.as_array_mut()) {
            for t in tasks.iter_mut() {
                let expired = t.get("status").and_then(|v| v.as_str()) == Some("claimed") && !task_is_active(t, now);
                if let Some(obj) = t.as_object_mut() {
                    if expired {
                        obj.insert("status".into(), Value::String("todo".into()));
                        clear_claim(obj);
                    }
                    let stage = derived_stage(&Value::Object(obj.clone()), now);
                    obj.insert("stage".into(), Value::String(stage.into()));
                    obj.entry("priority".to_string()).or_insert_with(|| Value::String("normal".into()));
                    obj.entry("target_provider".to_string()).or_insert_with(|| Value::String("auto".into()));
                    obj.entry("depends_on".to_string()).or_insert_with(|| json!([]));
                    obj.entry("sessions".to_string()).or_insert_with(|| json!([]));
                    obj.entry("comments".to_string()).or_insert_with(|| json!([]));
                }
            }
        }
        out
    }

    pub fn list(&self, principal: &Principal) -> Result<Value, BoardError> {
        let _guard = self.lock.lock().map_err(|_| BoardError::storage("Lock poisoned"))?;
        let board = self.read_unlocked()?;
        Self::check_permission(&board, principal, true)?;
        Ok(Self::project_response(&board, principal, now_secs()))
    }

    pub fn manage(
        &self,
        principal: &Principal,
        request: &Value,
        eligible_aliases: &HashSet<String>,
    ) -> Result<Value, BoardError> {
        let req = request.as_object().ok_or_else(|| BoardError::invalid("Invalid board request."))?;
        let action = req.get("action").and_then(|v| v.as_str()).ok_or_else(|| BoardError::invalid("Missing action."))?;

        let owner_only = matches!(
            action,
            "configure"
                | "invite"
                | "remove_invite"
                | "assign"
                | "reopen"
                | "bulk_create"
                | "move_stage"
                | "set_meta"
                | "approve"
                | "request_changes"
                | "upsert_session"
                | "register_project"
                | "register_checkout"
                | "attach_checkout"
                | "unlink_checkout"
        );
        if owner_only && !principal.owner {
            return Err(BoardError::denied("Only the local owner can perform this board operation."));
        }

        let _guard = self.lock.lock().map_err(|_| BoardError::storage("Lock poisoned"))?;
        let mut board = self.read_unlocked()?;
        let now = now_secs();
        let owner_read = matches!(
            action,
            "configure" | "invite" | "remove_invite" | "register_project" | "register_checkout" | "attach_checkout" | "unlink_checkout"
        );
        Self::check_permission(&board, principal, owner_read)?;

        let board_rev = board.get("revision").and_then(|v| v.as_u64()).unwrap_or(0);
        let expected = req.get("expected_revision").and_then(|v| v.as_u64());

        let needs_board_rev = matches!(
            action,
            "configure" | "invite" | "remove_invite" | "create" | "bulk_create" | "register_project" | "register_checkout" | "attach_checkout" | "unlink_checkout"
        );
        if needs_board_rev {
            match expected {
                Some(e) if e == board_rev => {}
                Some(_) => return Err(BoardError::conflict()),
                None => return Err(BoardError::invalid("An exact current revision is required.")),
            }
        }

        let mut mutated = true;
        match action {
            "configure" => {
                let name = validate_text(req.get("project_name"), 100, &principal.forbidden, true)?;
                let enabled = req.get("enabled").and_then(|v| v.as_bool())
                    .ok_or_else(|| BoardError::invalid("Project name and enabled flag are required."))?;
                let prev_members = board_members(&board);
                let members: Vec<String> = if let Some(arr) = req.get("client_aliases").and_then(|v| v.as_array()) {
                    let mut m = Vec::new();
                    let mut seen = HashSet::new();
                    for item in arr {
                        let s = item.as_str().ok_or_else(|| BoardError::invalid("Invalid client alias."))?;
                        if !is_valid_alias(s) || !seen.insert(s.to_string()) {
                            return Err(BoardError::invalid("Invalid or duplicate client aliases."));
                        }
                        m.push(s.to_string());
                    }
                    if m.len() > MAX_INVITED_CLIENTS {
                        return Err(BoardError::invalid("Too many invited clients."));
                    }
                    m
                } else if let Some(single) = req.get("client_alias") {
                    if single.is_null() {
                        Vec::new()
                    } else if let Some(s) = single.as_str().filter(|x| is_valid_alias(x)) {
                        vec![s.to_string()]
                    } else {
                        return Err(BoardError::invalid("Select an explicitly approved OAuth client."));
                    }
                } else {
                    prev_members.clone()
                };
                if enabled && members.is_empty() {
                    return Err(BoardError::invalid("Sharing requires explicitly approved OAuth clients."));
                }
                for m in &members {
                    if (enabled || !prev_members.contains(m)) && !eligible_aliases.contains(m) {
                        return Err(BoardError::invalid("Select only explicitly approved OAuth clients."));
                    }
                }
                if board.get("project_name").and_then(|v| v.as_str()) == Some(name.as_str())
                    && members == prev_members
                    && board.get("enabled").and_then(|v| v.as_bool()) == Some(enabled)
                {
                    mutated = false;
                } else {
                    replace_members(&mut board, members, enabled, now);
                    board.as_object_mut().unwrap().insert("project_name".into(), Value::String(name));
                }
            }
            "invite" | "remove_invite" => {
                if board.get("project_name").and_then(|v| v.as_str()).is_none() {
                    return Err(BoardError::invalid("Configure the project first."));
                }
                let alias = req.get("client_alias").and_then(|v| v.as_str())
                    .filter(|s| is_valid_alias(s))
                    .ok_or_else(|| BoardError::invalid("Select an explicitly approved OAuth client."))?;
                let mut members = board_members(&board);
                if action == "invite" {
                    if !eligible_aliases.contains(alias) {
                        return Err(BoardError::invalid("Select an explicitly approved OAuth client."));
                    }
                    if members.iter().any(|m| m == alias) {
                        mutated = false;
                    } else {
                        if members.len() >= MAX_INVITED_CLIENTS {
                            return Err(BoardError::invalid("Board invitation limit reached."));
                        }
                        members.push(alias.to_string());
                        let enabled = board.get("enabled").and_then(|v| v.as_bool()).unwrap_or(false) && !members.is_empty();
                        replace_members(&mut board, members, enabled, now);
                    }
                } else if !members.iter().any(|m| m == alias) {
                    mutated = false;
                } else {
                    members.retain(|m| m != alias);
                    let enabled = board.get("enabled").and_then(|v| v.as_bool()).unwrap_or(false) && !members.is_empty();
                    replace_members(&mut board, members, enabled, now);
                }
            }
            "create" => {
                let tasks_len = board.get("tasks").and_then(|v| v.as_array()).map(|a| a.len()).unwrap_or(0);
                if tasks_len >= MAX_TASKS {
                    return Err(BoardError::invalid("Board task limit reached."));
                }
                let title = validate_text(req.get("title"), 160, &principal.forbidden, true)?;
                let detail = match req.get("detail") {
                    Some(v) => validate_text(Some(v), 1200, &principal.forbidden, false)?,
                    None => String::new(),
                };
                let priority = req.get("priority").and_then(|v| v.as_str()).unwrap_or("normal");
                if !PRIORITIES.contains(&priority) {
                    return Err(BoardError::invalid("Invalid priority."));
                }
                let target_provider = req.get("target_provider").and_then(|v| v.as_str()).unwrap_or("auto");
                if !is_valid_target_provider(target_provider) {
                    return Err(BoardError::invalid("Invalid target provider."));
                }
                let stage = req.get("stage").and_then(|v| v.as_str()).unwrap_or("backlog");
                if !matches!(stage, "backlog" | "in_progress" | "review" | "blocked") {
                    return Err(BoardError::invalid("Invalid initial stage."));
                }
                let existing_ids: HashSet<String> = board["tasks"]
                    .as_array()
                    .into_iter()
                    .flatten()
                    .filter_map(|t| t.get("id").and_then(|v| v.as_str()).map(String::from))
                    .collect();
                let mut deps = Vec::new();
                if let Some(arr) = req.get("depends_on").and_then(|v| v.as_array()) {
                    if arr.len() > MAX_DEPENDS_PER_TASK {
                        return Err(BoardError::invalid("Too many dependencies."));
                    }
                    let mut seen = HashSet::new();
                    for d in arr {
                        let ds = d.as_str().ok_or_else(|| BoardError::invalid("Invalid dependency."))?;
                        if !existing_ids.contains(ds) || !seen.insert(ds) {
                            return Err(BoardError::invalid("Invalid task dependency."));
                        }
                        deps.push(ds.to_string());
                    }
                }
                let status = if stage == "blocked" { "blocked" } else { "todo" };
                let task = json!({
                    "id": new_hex_id(),
                    "revision": 1,
                    "title": title,
                    "detail": detail,
                    "status": status,
                    "stage": stage,
                    "priority": priority,
                    "target_provider": target_provider,
                    "depends_on": deps,
                    "sessions": [],
                    "created_at": now,
                    "updated_at": now,
                    "created_by": principal.id,
                    "assigned_to": null,
                    "claimed_by": null,
                    "lease_until": null,
                    "handoff_note": null,
                    "completed_by": null,
                    "completed_at": null,
                    "comments": []
                });
                board["tasks"].as_array_mut().unwrap().push(task);
            }
            "bulk_create" => {
                let items = req.get("tasks").and_then(|v| v.as_array())
                    .filter(|a| !a.is_empty() && a.len() <= 16)
                    .ok_or_else(|| BoardError::invalid("Provide between 1 and 16 tasks."))?;
                let existing_len = board["tasks"].as_array().map(|a| a.len()).unwrap_or(0);
                if existing_len + items.len() > MAX_TASKS {
                    return Err(BoardError::invalid("Board task limit reached."));
                }
                let mut existing_ids: HashSet<String> = board["tasks"]
                    .as_array()
                    .into_iter()
                    .flatten()
                    .filter_map(|t| t.get("id").and_then(|v| v.as_str()).map(String::from))
                    .collect();
                let mut temp_to_real: HashMap<String, String> = HashMap::new();
                let mut prepared: Vec<(Value, Vec<String>)> = Vec::new();
                for item in items {
                    let obj = item.as_object().ok_or_else(|| BoardError::invalid("Invalid task entry."))?;
                    let mut tid = new_hex_id();
                    while existing_ids.contains(&tid) {
                        tid = new_hex_id();
                    }
                    existing_ids.insert(tid.clone());
                    if let Some(temp_id) = obj.get("temp_id").and_then(|v| v.as_str()) {
                        if temp_id.is_empty() || temp_id.len() > 64 || temp_to_real.contains_key(temp_id) {
                            return Err(BoardError::invalid("Invalid temp_id."));
                        }
                        temp_to_real.insert(temp_id.to_string(), tid.clone());
                    }
                    let title = validate_text(obj.get("title"), 160, &principal.forbidden, true)?;
                    let detail = match obj.get("detail") {
                        Some(v) => validate_text(Some(v), 1200, &principal.forbidden, false)?,
                        None => String::new(),
                    };
                    let priority = obj.get("priority").and_then(|v| v.as_str()).unwrap_or("normal");
                    if !PRIORITIES.contains(&priority) {
                        return Err(BoardError::invalid("Invalid priority."));
                    }
                    let target_provider = obj.get("target_provider").and_then(|v| v.as_str()).unwrap_or("auto");
                    if !is_valid_target_provider(target_provider) {
                        return Err(BoardError::invalid("Invalid target provider."));
                    }
                    let raw_deps: Vec<String> = obj
                        .get("depends_on")
                        .and_then(|v| v.as_array())
                        .map(|arr| arr.iter().filter_map(|x| x.as_str().map(String::from)).collect())
                        .unwrap_or_default();
                    let task = json!({
                        "id": tid,
                        "revision": 1,
                        "title": title,
                        "detail": detail,
                        "status": "todo",
                        "stage": "backlog",
                        "priority": priority,
                        "target_provider": target_provider,
                        "depends_on": [],
                        "sessions": [],
                        "created_at": now,
                        "updated_at": now,
                        "created_by": principal.id,
                        "assigned_to": null,
                        "claimed_by": null,
                        "lease_until": null,
                        "handoff_note": null,
                        "completed_by": null,
                        "completed_at": null,
                        "comments": []
                    });
                    prepared.push((task, raw_deps));
                }
                let tasks_arr = board["tasks"].as_array_mut().unwrap();
                for (mut task, raw_deps) in prepared {
                    let self_id = task["id"].as_str().unwrap().to_string();
                    let mut resolved = Vec::new();
                    for d in raw_deps {
                        let target = temp_to_real.get(&d).cloned().unwrap_or(d);
                        if target == self_id || !existing_ids.contains(&target) {
                            return Err(BoardError::invalid("Unknown or self dependency."));
                        }
                        if !resolved.contains(&target) {
                            resolved.push(target);
                        }
                    }
                    task.as_object_mut().unwrap().insert("depends_on".into(), json!(resolved));
                    tasks_arr.push(task);
                }
                if has_dependency_cycle(tasks_arr) {
                    return Err(BoardError::invalid("Task dependencies cannot form a cycle."));
                }
            }
            "upsert_session" => {
                let tid = req.get("task_id").and_then(|v| v.as_str()).filter(|s| is_valid_task_id(s))
                    .ok_or_else(|| BoardError::invalid("Invalid task ID."))?;
                let provider = req.get("provider").and_then(|v| v.as_str())
                    .filter(|p| SESSION_PROVIDERS.contains(p))
                    .ok_or_else(|| BoardError::invalid("Invalid session provider."))?;
                let state = req.get("state").and_then(|v| v.as_str())
                    .filter(|s| SESSION_STATES.contains(s))
                    .ok_or_else(|| BoardError::invalid("Invalid session state."))?;
                let ext_id = req.get("external_session_id").and_then(|v| v.as_str()).map(String::from);
                let branch = req.get("branch").and_then(|v| v.as_str()).map(String::from);
                let worktree_id = req.get("worktree_id").and_then(|v| v.as_str()).map(String::from);
                let summary = match req.get("summary") {
                    Some(v) if !v.is_null() => Some(validate_text(Some(v), 600, &principal.forbidden, false)?),
                    _ => None,
                };
                let sid = req.get("session_id").and_then(|v| v.as_str()).filter(|s| is_valid_task_id(s)).map(String::from);
                let tasks_arr = board["tasks"].as_array_mut().unwrap();
                let task = tasks_arr
                    .iter_mut()
                    .find(|t| t.get("id").and_then(|v| v.as_str()) == Some(tid))
                    .and_then(|v| v.as_object_mut())
                    .ok_or_else(|| BoardError::invalid("Task not found."))?;
                let sessions = task
                    .entry("sessions".to_string())
                    .or_insert_with(|| json!([]))
                    .as_array_mut()
                    .unwrap();
                let existing = sessions.iter_mut().find(|s| {
                    (sid.as_deref().is_some() && s.get("id").and_then(|v| v.as_str()) == sid.as_deref())
                        || (ext_id.as_deref().is_some()
                            && s.get("provider").and_then(|v| v.as_str()) == Some(provider)
                            && s.get("external_session_id").and_then(|v| v.as_str()) == ext_id.as_deref())
                });
                if let Some(s) = existing.and_then(|v| v.as_object_mut()) {
                    let started = s.get("started_at").and_then(|v| v.as_f64()).unwrap_or(now);
                    s.insert("state".into(), Value::String(state.into()));
                    s.insert("updated_at".into(), json!(started.max(now)));
                    if let Some(e) = ext_id { s.insert("external_session_id".into(), Value::String(e)); }
                    if let Some(b) = branch { s.insert("branch".into(), Value::String(b)); }
                    if let Some(w) = worktree_id { s.insert("worktree_id".into(), Value::String(w)); }
                    if let Some(sm) = summary { s.insert("summary".into(), Value::String(sm)); }
                } else {
                    if sessions.len() >= MAX_SESSIONS_PER_TASK {
                        sessions.remove(0);
                    }
                    sessions.push(json!({
                        "id": sid.unwrap_or_else(new_hex_id),
                        "provider": provider,
                        "external_session_id": ext_id,
                        "branch": branch,
                        "worktree_id": worktree_id,
                        "state": state,
                        "started_at": now,
                        "updated_at": now,
                        "summary": summary
                    }));
                }
            }
            "comment" => {
                let tid = req.get("task_id").and_then(|v| v.as_str()).filter(|s| is_valid_task_id(s))
                    .ok_or_else(|| BoardError::invalid("Invalid task ID."))?;
                let nonce = req.get("nonce").and_then(|v| v.as_str()).filter(|s| is_valid_nonce(s))
                    .ok_or_else(|| BoardError::invalid("Valid comment nonce is required."))?;
                let text = validate_text(req.get("text"), MAX_COMMENT_BYTES, &principal.forbidden, true)?;
                let total_comments: usize = board["tasks"]
                    .as_array()
                    .into_iter()
                    .flatten()
                    .map(|t| t.get("comments").and_then(|c| c.as_array()).map(|a| a.len()).unwrap_or(0))
                    .sum();
                let tasks_arr = board["tasks"].as_array_mut().unwrap();
                let task = tasks_arr
                    .iter_mut()
                    .find(|t| t.get("id").and_then(|v| v.as_str()) == Some(tid))
                    .and_then(|v| v.as_object_mut())
                    .ok_or_else(|| BoardError::invalid("Task not found."))?;
                let comments = task
                    .entry("comments".to_string())
                    .or_insert_with(|| json!([]))
                    .as_array_mut()
                    .unwrap();
                if let Some(existing) = comments.iter().find(|c| {
                    c.get("author").and_then(|v| v.as_str()) == Some(principal.id.as_str())
                        && c.get("nonce").and_then(|v| v.as_str()) == Some(nonce)
                }) {
                    if existing.get("text").and_then(|v| v.as_str()) != Some(text.as_str()) {
                        return Err(BoardError::conflict());
                    }
                    mutated = false;
                } else {
                    if comments.len() >= MAX_COMMENTS_PER_TASK || total_comments >= MAX_BOARD_COMMENTS {
                        return Err(BoardError::invalid("Comment limit reached."));
                    }
                    comments.push(json!({
                        "id": new_hex_id(),
                        "author": principal.id,
                        "created_at": now,
                        "text": text,
                        "nonce": nonce
                    }));
                }
            }
            "register_project" | "register_checkout" | "attach_checkout" | "unlink_checkout" => {
                mutated = self.manage_registry_unlocked(&mut board, principal, req, now)?;
            }
            _ => {
                let tid = req.get("task_id").and_then(|v| v.as_str()).filter(|s| is_valid_task_id(s))
                    .ok_or_else(|| BoardError::invalid("Invalid task ID."))?;
                let expected_task_rev = expected.ok_or_else(|| BoardError::invalid("An exact current revision is required."))?;
                let members = board_members(&board);
                let all_task_ids: HashSet<String> = board["tasks"]
                    .as_array()
                    .into_iter()
                    .flatten()
                    .filter_map(|t| t.get("id").and_then(|v| v.as_str()).map(String::from))
                    .collect();

                let tasks_arr = board["tasks"].as_array_mut().unwrap();
                let idx = tasks_arr
                    .iter()
                    .position(|t| t.get("id").and_then(|v| v.as_str()) == Some(tid))
                    .ok_or_else(|| BoardError::invalid("Task not found."))?;
                let current_rev = tasks_arr[idx].get("revision").and_then(|v| v.as_u64()).unwrap_or(0);
                if expected_task_rev != current_rev {
                    return Err(BoardError::conflict());
                }

                let original = tasks_arr[idx].clone();
                let active = task_is_active(&tasks_arr[idx], now);
                let holder = active && tasks_arr[idx].get("claimed_by").and_then(|v| v.as_str()) == Some(principal.id.as_str());
                let task = tasks_arr[idx].as_object_mut().unwrap();
                if task.get("status").and_then(|v| v.as_str()) == Some("claimed") && !active {
                    task.insert("status".into(), Value::String("todo".into()));
                    clear_claim(task);
                }

                match action {
                    "assign" => {
                        if active || task.get("status").and_then(|v| v.as_str()) == Some("done") {
                            return Err(BoardError::conflict());
                        }
                        let assignee = req.get("assignee");
                        match assignee {
                            Some(Value::Null) | None => {
                                task.insert("assigned_to".into(), Value::Null);
                            }
                            Some(Value::String(a)) if a == "owner" || members.contains(a) => {
                                task.insert("assigned_to".into(), Value::String(a.clone()));
                            }
                            _ => return Err(BoardError::invalid("Assign only to the owner or an invited client.")),
                        }
                    }
                    "claim" => {
                        let st = task.get("status").and_then(|v| v.as_str()).unwrap_or("");
                        if !matches!(st, "todo" | "claimed") || (active && !holder) {
                            return Err(BoardError::conflict());
                        }
                        if let Some(assigned) = task.get("assigned_to").and_then(|v| v.as_str()) {
                            if assigned != principal.id {
                                return Err(BoardError::denied("Task is assigned to another participant."));
                            }
                        }
                        let lease = req.get("lease_seconds").and_then(|v| v.as_u64()).unwrap_or(900);
                        if !(30..=3600).contains(&lease) {
                            return Err(BoardError::invalid("Lease must be between 30 and 3600 seconds."));
                        }
                        task.insert("status".into(), Value::String("claimed".into()));
                        task.insert("stage".into(), Value::String("in_progress".into()));
                        task.insert("claimed_by".into(), Value::String(principal.id.clone()));
                        task.insert("lease_until".into(), json!(now + lease as f64));
                    }
                    "update" => {
                        if task.get("status").and_then(|v| v.as_str()) == Some("done") || !(holder || (principal.owner && !active)) {
                            return Err(BoardError::denied("Only the active holder or unclaimed-task owner can update."));
                        }
                        if !req.contains_key("title") && !req.contains_key("detail") {
                            return Err(BoardError::invalid("Nothing to update."));
                        }
                        if let Some(v) = req.get("title") {
                            let title = validate_text(Some(v), 160, &principal.forbidden, true)?;
                            task.insert("title".into(), Value::String(title));
                        }
                        if let Some(v) = req.get("detail") {
                            let detail = validate_text(Some(v), 1200, &principal.forbidden, false)?;
                            task.insert("detail".into(), Value::String(detail));
                        }
                    }
                    "set_meta" => {
                        let mut any = false;
                        if let Some(v) = req.get("title") {
                            task.insert("title".into(), Value::String(validate_text(Some(v), 160, &principal.forbidden, true)?));
                            any = true;
                        }
                        if let Some(v) = req.get("detail") {
                            task.insert("detail".into(), Value::String(validate_text(Some(v), 1200, &principal.forbidden, false)?));
                            any = true;
                        }
                        if let Some(p) = req.get("priority").and_then(|v| v.as_str()) {
                            if !PRIORITIES.contains(&p) {
                                return Err(BoardError::invalid("Invalid priority."));
                            }
                            task.insert("priority".into(), Value::String(p.into()));
                            any = true;
                        }
                        if let Some(tp) = req.get("target_provider").and_then(|v| v.as_str()) {
                            if !is_valid_target_provider(tp) {
                                return Err(BoardError::invalid("Invalid target provider."));
                            }
                            task.insert("target_provider".into(), Value::String(tp.into()));
                            any = true;
                        }
                        if let Some(arr) = req.get("depends_on").and_then(|v| v.as_array()) {
                            if arr.len() > MAX_DEPENDS_PER_TASK {
                                return Err(BoardError::invalid("Too many dependencies."));
                            }
                            let mut deps = Vec::new();
                            let mut seen = HashSet::new();
                            for d in arr {
                                let ds = d.as_str().ok_or_else(|| BoardError::invalid("Invalid dependency."))?;
                                if ds == tid || !all_task_ids.contains(ds) || !seen.insert(ds) {
                                    return Err(BoardError::invalid("Invalid task dependency."));
                                }
                                deps.push(ds.to_string());
                            }
                            task.insert("depends_on".into(), json!(deps));
                            any = true;
                        }
                        if let Some(art_val) = req.get("artifacts") {
                            if art_val.is_null() {
                                task.remove("artifacts");
                            } else if let Some(art) = art_val.as_object() {
                                let mut cleaned = Map::new();
                                if let Some(b) = art.get("branch").and_then(|v| v.as_str()) {
                                    cleaned.insert("branch".into(), Value::String(b.into()));
                                }
                                if let Some(ds) = art.get("diff_stat") {
                                    if !ds.is_null() {
                                        cleaned.insert("diff_stat".into(), Value::String(validate_text(Some(ds), 240, &principal.forbidden, false)?));
                                    }
                                }
                                if let Some(vs) = art.get("verify_status").and_then(|v| v.as_str()) {
                                    if !VERIFY_STATUSES.contains(&vs) {
                                        return Err(BoardError::invalid("Invalid verify status."));
                                    }
                                    cleaned.insert("verify_status".into(), Value::String(vs.into()));
                                }
                                if let Some(sm) = art.get("summary") {
                                    if !sm.is_null() {
                                        cleaned.insert("summary".into(), Value::String(validate_text(Some(sm), 800, &principal.forbidden, false)?));
                                    }
                                }
                                if let Some(cf) = art.get("changed_files").and_then(|v| v.as_array()) {
                                    let files: Vec<String> = cf
                                        .iter()
                                        .filter_map(|v| v.as_str())
                                        .filter(|p| !p.is_empty() && p.len() <= 240 && !p.starts_with('/') && !p.contains(".."))
                                        .take(64)
                                        .map(String::from)
                                        .collect();
                                    cleaned.insert("changed_files".into(), json!(files));
                                }
                                task.insert("artifacts".into(), Value::Object(cleaned));
                            } else {
                                return Err(BoardError::invalid("Invalid artifacts."));
                            }
                            any = true;
                        }
                        if !any {
                            return Err(BoardError::invalid("Nothing to update."));
                        }
                    }
                    "move_stage" => {
                        let stage = req.get("stage").and_then(|v| v.as_str())
                            .filter(|s| STAGES.contains(s))
                            .ok_or_else(|| BoardError::invalid("Invalid target stage."))?;
                        if let Some(note_val) = req.get("note") {
                            if !note_val.is_null() {
                                task.insert("handoff_note".into(), Value::String(validate_text(Some(note_val), 1200, &principal.forbidden, false)?));
                            }
                        }
                        task.insert("stage".into(), Value::String(stage.into()));
                        match stage {
                            "done" => {
                                clear_claim(task);
                                task.insert("status".into(), Value::String("done".into()));
                                task.insert("completed_by".into(), Value::String(principal.id.clone()));
                                task.insert("completed_at".into(), json!(now));
                            }
                            "blocked" => {
                                clear_claim(task);
                                task.insert("status".into(), Value::String("blocked".into()));
                                task.insert("completed_by".into(), Value::Null);
                                task.insert("completed_at".into(), Value::Null);
                            }
                            "in_progress" => {
                                task.insert("status".into(), Value::String("claimed".into()));
                                task.insert("claimed_by".into(), Value::String(principal.id.clone()));
                                task.insert("lease_until".into(), json!(now + 1800.0));
                                task.insert("completed_by".into(), Value::Null);
                                task.insert("completed_at".into(), Value::Null);
                            }
                            "review" => {
                                clear_claim(task);
                                task.insert("status".into(), Value::String("todo".into()));
                                task.insert("completed_by".into(), Value::Null);
                                task.insert("completed_at".into(), Value::Null);
                                if task.get("handoff_note").and_then(|v| v.as_str()).map(|s| s.is_empty()).unwrap_or(true) {
                                    task.insert("handoff_note".into(), Value::String("Ready for owner review.".into()));
                                }
                            }
                            _ => {
                                clear_claim(task);
                                task.insert("status".into(), Value::String("todo".into()));
                                task.insert("completed_by".into(), Value::Null);
                                task.insert("completed_at".into(), Value::Null);
                                if !req.contains_key("note") {
                                    task.insert("handoff_note".into(), Value::Null);
                                }
                            }
                        }
                    }
                    "approve" => {
                        if let Some(note_val) = req.get("note") {
                            if !note_val.is_null() {
                                task.insert("handoff_note".into(), Value::String(validate_text(Some(note_val), 1200, &principal.forbidden, false)?));
                            }
                        }
                        clear_claim(task);
                        task.insert("status".into(), Value::String("done".into()));
                        task.insert("stage".into(), Value::String("done".into()));
                        task.insert("completed_by".into(), Value::String(principal.id.clone()));
                        task.insert("completed_at".into(), json!(now));
                    }
                    "request_changes" => {
                        let nonce = req.get("nonce").and_then(|v| v.as_str()).filter(|s| is_valid_nonce(s))
                            .ok_or_else(|| BoardError::invalid("Valid nonce is required."))?;
                        let text = validate_text(req.get("text"), MAX_COMMENT_BYTES, &principal.forbidden, true)?;
                        let comments = task
                            .entry("comments".to_string())
                            .or_insert_with(|| json!([]))
                            .as_array_mut()
                            .unwrap();
                        let exists = comments.iter().any(|c| {
                            c.get("author").and_then(|v| v.as_str()) == Some(principal.id.as_str())
                                && c.get("nonce").and_then(|v| v.as_str()) == Some(nonce)
                        });
                        if !exists && comments.len() < MAX_COMMENTS_PER_TASK {
                            comments.push(json!({
                                "id": new_hex_id(),
                                "author": principal.id,
                                "created_at": now,
                                "text": text,
                                "nonce": nonce
                            }));
                        }
                        if let Some(tp) = req.get("target_provider").and_then(|v| v.as_str()) {
                            if !is_valid_target_provider(tp) {
                                return Err(BoardError::invalid("Invalid target provider."));
                            }
                            task.insert("target_provider".into(), Value::String(tp.into()));
                        }
                        clear_claim(task);
                        task.insert("status".into(), Value::String("todo".into()));
                        task.insert("stage".into(), Value::String("backlog".into()));
                        task.insert("handoff_note".into(), Value::Null);
                        task.insert("completed_by".into(), Value::Null);
                        task.insert("completed_at".into(), Value::Null);
                    }
                    "release" | "complete" | "handoff" | "block" => {
                        let owner_block = action == "block"
                            && principal.owner
                            && !active
                            && task.get("status").and_then(|v| v.as_str()) != Some("done");
                        if !holder && !owner_block {
                            return Err(BoardError::denied("An active claim is required."));
                        }
                        if matches!(action, "handoff" | "block") && !req.contains_key("note") {
                            return Err(BoardError::invalid("A handoff or blocker note is required."));
                        }
                        if let Some(note_val) = req.get("note") {
                            let note = validate_text(Some(note_val), 1200, &principal.forbidden, matches!(action, "handoff" | "block"))?;
                            task.insert("handoff_note".into(), Value::String(note));
                        }
                        clear_claim(task);
                        match action {
                            "complete" => {
                                task.insert("status".into(), Value::String("done".into()));
                                task.insert("stage".into(), Value::String("done".into()));
                                task.insert("completed_by".into(), Value::String(principal.id.clone()));
                                task.insert("completed_at".into(), json!(now));
                            }
                            "block" => {
                                task.insert("status".into(), Value::String("blocked".into()));
                                task.insert("stage".into(), Value::String("blocked".into()));
                            }
                            "handoff" => {
                                task.insert("status".into(), Value::String("todo".into()));
                                task.insert("stage".into(), Value::String("review".into()));
                                task.insert("assigned_to".into(), Value::Null);
                            }
                            _ => {
                                task.insert("status".into(), Value::String("todo".into()));
                                task.insert("stage".into(), Value::String("backlog".into()));
                            }
                        }
                    }
                    "reopen" => {
                        let st = task.get("status").and_then(|v| v.as_str()).unwrap_or("");
                        if !matches!(st, "done" | "blocked") {
                            return Err(BoardError::conflict());
                        }
                        if let Some(note_val) = req.get("note") {
                            if !note_val.is_null() {
                                task.insert("handoff_note".into(), Value::String(validate_text(Some(note_val), 1200, &principal.forbidden, false)?));
                            }
                        }
                        clear_claim(task);
                        task.insert("status".into(), Value::String("todo".into()));
                        task.insert("stage".into(), Value::String("backlog".into()));
                        task.insert("completed_by".into(), Value::Null);
                        task.insert("completed_at".into(), Value::Null);
                    }
                    _ => return Err(BoardError::invalid("Unknown board action.")),
                }

                if action == "set_meta" && has_dependency_cycle(tasks_arr) {
                    return Err(BoardError::invalid("Task dependencies cannot form a cycle."));
                }
                if action != "claim" && tasks_arr[idx] == original {
                    mutated = false;
                } else {
                    let task = tasks_arr[idx].as_object_mut().unwrap();
                    task.insert("revision".into(), json!(current_rev + 1));
                    task.insert("updated_at".into(), json!(now));
                }
            }
        }

        if !mutated {
            return Ok(Self::project_response(&board, principal, now));
        }
        let obj = board.as_object_mut().unwrap();
        obj.insert("revision".into(), json!(board_rev + 1));
        obj.insert("updated_at".into(), json!(now));
        let projected = Self::project_response(&board, principal, now);
        self.write_unlocked(&board)?;
        Ok(projected)
    }

    fn manage_registry_unlocked(
        &self,
        board: &mut Value,
        principal: &Principal,
        req: &Map<String, Value>,
        now: f64,
    ) -> Result<bool, BoardError> {
        let action = req.get("action").and_then(|v| v.as_str()).unwrap_or("");
        let mut reg = board
            .get("project_registry")
            .cloned()
            .unwrap_or_else(|| json!({"version": 1, "revision": 0, "projects": {}, "checkouts": {}, "task_links": {}}));
        let reg_rev = reg.get("revision").and_then(|v| v.as_u64()).unwrap_or(0);
        if req.get("registry_revision").and_then(|v| v.as_u64()) != Some(reg_rev) {
            return Err(BoardError::conflict());
        }
        match action {
            "register_project" => {
                let name = validate_text(req.get("name"), 100, &principal.forbidden, true)?;
                let pid = req.get("project_id").and_then(|v| v.as_str()).map(String::from).unwrap_or_else(new_hex_id);
                reg["projects"].as_object_mut().unwrap().insert(pid.clone(), json!({"id": pid, "name": name}));
            }
            "register_checkout" => {
                let root = req.get("root").and_then(|v| v.as_str())
                    .filter(|p| Path::new(p).is_dir())
                    .ok_or_else(|| BoardError::invalid("Checkout folder does not exist."))?;
                let pid = req.get("project_id").and_then(|v| v.as_str())
                    .ok_or_else(|| BoardError::invalid("Missing project_id."))?;
                let cid = req.get("checkout_id").and_then(|v| v.as_str()).map(String::from).unwrap_or_else(new_hex_id);
                reg["checkouts"].as_object_mut().unwrap().insert(
                    cid.clone(),
                    json!({
                        "id": cid,
                        "project_id": pid,
                        "root": root,
                        "verified_at": now
                    }),
                );
            }
            "attach_checkout" => {
                let tid = req.get("task_id").and_then(|v| v.as_str()).ok_or_else(|| BoardError::invalid("Missing task_id."))?;
                let cid = req.get("checkout_id").and_then(|v| v.as_str()).ok_or_else(|| BoardError::invalid("Missing checkout_id."))?;
                if !reg["checkouts"].as_object().map(|m| m.contains_key(cid)).unwrap_or(false) {
                    return Err(BoardError::invalid("Checkout not registered."));
                }
                reg["task_links"].as_object_mut().unwrap().insert(tid.to_string(), Value::String(cid.to_string()));
                if let Some(tasks) = board["tasks"].as_array_mut() {
                    if let Some(t) = tasks.iter_mut().find(|t| t.get("id").and_then(|v| v.as_str()) == Some(tid)).and_then(|v| v.as_object_mut()) {
                        let rev = t.get("revision").and_then(|v| v.as_u64()).unwrap_or(1);
                        t.insert("revision".into(), json!(rev + 1));
                        t.insert("updated_at".into(), json!(now));
                    }
                }
            }
            "unlink_checkout" => {
                let tid = req.get("task_id").and_then(|v| v.as_str()).ok_or_else(|| BoardError::invalid("Missing task_id."))?;
                reg["task_links"].as_object_mut().unwrap().remove(tid);
                if let Some(tasks) = board["tasks"].as_array_mut() {
                    if let Some(t) = tasks.iter_mut().find(|t| t.get("id").and_then(|v| v.as_str()) == Some(tid)).and_then(|v| v.as_object_mut()) {
                        let rev = t.get("revision").and_then(|v| v.as_u64()).unwrap_or(1);
                        t.insert("revision".into(), json!(rev + 1));
                        t.insert("updated_at".into(), json!(now));
                    }
                }
            }
            _ => return Err(BoardError::invalid("Unsupported registry action.")),
        }
        reg.as_object_mut().unwrap().insert("revision".into(), json!(reg_rev + 1));
        board.as_object_mut().unwrap().insert("project_registry".into(), reg);
        Ok(true)
    }

    pub fn build_own_context(&self, principal: &Principal, catalog: &Value) -> Result<Value, BoardError> {
        let board = self.list(principal)?;
        let tasks = board.get("tasks").and_then(|v| v.as_array()).cloned().unwrap_or_default();
        let active: Vec<Value> = tasks
            .iter()
            .filter(|t| t.get("stage").and_then(|v| v.as_str()) != Some("done"))
            .take(32)
            .map(|t| {
                json!({
                    "id": t["id"],
                    "revision": t["revision"],
                    "title": t["title"],
                    "stage": t["stage"],
                    "priority": t["priority"],
                    "target_provider": t["target_provider"],
                    "depends_on": t["depends_on"],
                    "handoff_note": t["handoff_note"],
                    "sessions_count": t["sessions"].as_array().map(|a| a.len()).unwrap_or(0),
                    "comments_count": t["comments"].as_array().map(|a| a.len()).unwrap_or(0)
                })
            })
            .collect();
        let done_count = tasks
            .iter()
            .filter(|t| t.get("stage").and_then(|v| v.as_str()) == Some("done"))
            .count();
        Ok(json!({
            "ok": true,
            "engine": "own-daemon-rust",
            "project_name": board["project_name"],
            "board_revision": board["revision"],
            "done_count": done_count,
            "active_tasks": active,
            "federation_counts": catalog["counts"],
            "mcp_servers": catalog["mcp_servers"]
        }))
    }
}
