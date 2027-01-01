use serde_json::{json, Value};
use std::collections::HashSet;
use std::fs;
use std::path::{Path, PathBuf};

const MAX_SKILL_BYTES: usize = 24 * 1024;

fn home_dir() -> PathBuf {
    std::env::var("HOME").map(PathBuf::from).unwrap_or_else(|_| PathBuf::from("/tmp"))
}

fn scan_codex_mcps(home: &Path) -> Vec<Value> {
    let cfg = home.join(".codex/config.toml");
    let Ok(text) = fs::read_to_string(cfg) else {
        return Vec::new();
    };
    let mut servers = Vec::new();
    let mut current: Option<(String, String, bool)> = None;

    for raw in text.lines() {
        let line = raw.trim();
        if let Some(rest) = line.strip_prefix("[mcp_servers.").and_then(|s| s.strip_suffix(']')) {
            if let Some((name, transport, enabled)) = current.take() {
                servers.push(json!({"name": name, "source": "codex", "transport": transport, "enabled": enabled}));
            }
            let clean = rest.trim_matches('"').trim();
            if !clean.is_empty() && !clean.contains('.') {
                current = Some((clean.to_string(), "stdio".to_string(), true));
            }
            continue;
        }
        if line.starts_with('[') {
            if let Some((name, transport, enabled)) = current.take() {
                servers.push(json!({"name": name, "source": "codex", "transport": transport, "enabled": enabled}));
            }
            continue;
        }
        if let Some((_, ref mut transport, ref mut enabled)) = current {
            if line.starts_with("url ") || line.starts_with("url=") {
                *transport = "http".to_string();
            } else if line.starts_with("enabled") && line.to_ascii_lowercase().contains("false") {
                *enabled = false;
            }
        }
    }
    if let Some((name, transport, enabled)) = current {
        servers.push(json!({"name": name, "source": "codex", "transport": transport, "enabled": enabled}));
    }
    servers.truncate(48);
    servers
}

fn scan_antigravity_mcps(home: &Path) -> Vec<Value> {
    let mut servers = Vec::new();
    let mut seen = HashSet::new();

    for rel in [".gemini/antigravity/mcp_config.json", ".gemini/settings.json"] {
        let path = home.join(rel);
        let Ok(raw) = fs::read_to_string(path) else { continue };
        let Ok(val) = serde_json::from_str::<Value>(&raw) else { continue };
        let Some(map) = val.get("mcpServers").and_then(|v| v.as_object()) else { continue };
        for (name, spec) in map {
            if !seen.insert(name.clone()) {
                continue;
            }
            let transport = if spec.get("serverUrl").is_some() || spec.get("url").is_some() {
                "http"
            } else {
                "stdio"
            };
            let disabled = spec.get("disabled").and_then(|v| v.as_bool()).unwrap_or(false);
            servers.push(json!({
                "name": name,
                "source": "antigravity",
                "transport": transport,
                "enabled": !disabled
            }));
        }
    }

    let plugin_mcp_dir = home.join(".gemini/antigravity/mcp");
    if let Ok(entries) = fs::read_dir(plugin_mcp_dir) {
        let mut names: Vec<String> = entries
            .flatten()
            .filter(|e| e.file_type().map(|t| t.is_dir()).unwrap_or(false))
            .filter_map(|e| e.file_name().into_string().ok())
            .filter(|n| !n.starts_with('.'))
            .collect();
        names.sort();
        for name in names {
            if seen.insert(name.clone()) {
                servers.push(json!({
                    "name": name,
                    "source": "antigravity-plugin",
                    "transport": "mcp",
                    "enabled": true
                }));
            }
        }
    }
    servers.truncate(48);
    servers
}

fn valid_slug(slug: &str) -> bool {
    !slug.is_empty()
        && slug.len() <= 80
        && slug.bytes().next().map(|b| b.is_ascii_alphanumeric()).unwrap_or(false)
        && slug
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || b == b'-' || b == b'_' || b == b'.')
        && !slug.contains("..")
}

fn parse_frontmatter(head: &str) -> (Option<String>, Option<String>) {
    if !head.starts_with("---") {
        return (None, None);
    }
    let mut parts = head.splitn(3, "---");
    let _ = parts.next();
    let Some(fm) = parts.next() else {
        return (None, None);
    };
    let mut name = None;
    let mut desc = None;
    for line in fm.lines() {
        let s = line.trim();
        if let Some(rest) = s.strip_prefix("name:") {
            name = Some(rest.trim().trim_matches('"').trim_matches('\'').to_string());
        } else if let Some(rest) = s.strip_prefix("description:") {
            desc = Some(rest.trim().trim_matches('"').trim_matches('\'').to_string());
        }
    }
    (name, desc)
}

fn redact_secrets(text: &str) -> String {
    let mut out = String::with_capacity(text.len());
    for word in text.split_inclusive(char::is_whitespace) {
        let trimmed = word.trim();
        let lower = trimmed.to_ascii_lowercase();
        if (lower.starts_with("sk-") || lower.starts_with("gma_") || lower.starts_with("gmr_") || lower.starts_with("ghp_"))
            && trimmed.len() >= 18
        {
            out.push_str("[redacted]");
            if let Some(ws) = word.chars().last().filter(|c| c.is_whitespace()) {
                out.push(ws);
            }
        } else {
            out.push_str(word);
        }
    }
    out
}

pub fn build_federation_catalog(home_override: Option<&Path>) -> Value {
    let home = home_override.map(PathBuf::from).unwrap_or_else(home_dir);
    let codex = scan_codex_mcps(&home);
    let agy = scan_antigravity_mcps(&home);

    let mut skills = Vec::new();
    let mut seen = HashSet::new();
    for rel in [".ai-core/skills", ".gemini/config/plugins/ai-core/skills"] {
        let root = home.join(rel);
        let Ok(entries) = fs::read_dir(&root) else { continue };
        let mut slugs: Vec<String> = entries
            .flatten()
            .filter(|e| e.file_type().map(|t| t.is_dir()).unwrap_or(false))
            .filter_map(|e| e.file_name().into_string().ok())
            .filter(|s| valid_slug(s))
            .collect();
        slugs.sort();
        for slug in slugs {
            if !seen.insert(slug.clone()) {
                continue;
            }
            let skill_md = root.join(&slug).join("SKILL.md");
            let Ok(content) = fs::read_to_string(&skill_md) else { continue };
            let head: String = content.chars().take(2048).collect();
            let (name, desc) = parse_frontmatter(&head);
            let clean_desc: String = redact_secrets(desc.as_deref().unwrap_or("")).chars().take(220).collect();
            skills.push(json!({
                "slug": slug,
                "name": name.unwrap_or_else(|| slug.clone()),
                "description": clean_desc
            }));
            if skills.len() >= 120 {
                break;
            }
        }
    }

    let mut all_mcps = Vec::with_capacity(codex.len() + agy.len());
    let codex_count = codex.len();
    let agy_count = agy.len();
    all_mcps.extend(codex);
    all_mcps.extend(agy);

    json!({
        "ok": true,
        "engine": "own-daemon-rust",
        "mcp_servers": all_mcps,
        "counts": {
            "codex_mcps": codex_count,
            "antigravity_mcps": agy_count,
            "skills": skills.len()
        },
        "skills": skills
    })
}

pub fn read_federated_skill(slug: &str, home_override: Option<&Path>) -> Value {
    if !valid_slug(slug) {
        return json!({"ok": false, "code": "invalid", "error": "Invalid skill slug."});
    }
    let home = home_override.map(PathBuf::from).unwrap_or_else(home_dir);
    for rel in [".ai-core/skills", ".gemini/config/plugins/ai-core/skills"] {
        let path = home.join(rel).join(slug).join("SKILL.md");
        if path.is_file() {
            if let Ok(bytes) = fs::read(&path) {
                let truncated = bytes.len() > MAX_SKILL_BYTES;
                let slice = &bytes[..bytes.len().min(MAX_SKILL_BYTES)];
                let text = String::from_utf8_lossy(slice);
                return json!({
                    "ok": true,
                    "slug": slug,
                    "content": redact_secrets(&text),
                    "truncated": truncated
                });
            }
        }
    }
    json!({"ok": false, "code": "not_found", "error": format!("Skill '{}' not found.", slug)})
}
