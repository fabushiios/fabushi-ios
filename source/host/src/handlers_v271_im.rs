//! RPC handlers for v2.6.0–v2.7.1 IM parity extensions (`imV2.*`, plus additive `chats.*` and
//! `messages.*` actions routed via `dispatch.rs`).
//!
//! All network actions use generation-fenced Bearer auth via `crate::v271_http` with fail-closed
//! argument validation and SQLite offline read fallback where appropriate.

use chrono::Utc;
use gpui_telegram_proto::message::MessageContent;
use serde_json::{json, Map, Value};

use crate::error::{HostError, HostResult};
use crate::handlers_messaging::propagate_media_caption;
use crate::host::FabushiAppHost;
use crate::v271_http::{
    encode_path_segment, require_bearer_token, v271_delete_json, v271_get_json,
    v271_get_json_cached, v271_post_json, v271_put_json,
};

fn req_str<'a>(params: &'a Value, key: &str) -> HostResult<&'a str> {
    params
        .get(key)
        .and_then(|v| v.as_str())
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .ok_or_else(|| HostError::invalid_arguments(format!("Missing required string '{key}'")))
}

fn req_i64(params: &Value, key: &str) -> HostResult<i64> {
    params
        .get(key)
        .and_then(|v| v.as_i64())
        .ok_or_else(|| HostError::invalid_arguments(format!("Missing required i64 '{key}'")))
}

fn req_u64(params: &Value, key: &str) -> HostResult<u64> {
    params
        .get(key)
        .and_then(|v| v.as_u64())
        .ok_or_else(|| HostError::invalid_arguments(format!("Missing required u64 '{key}'")))
}

fn validate_http_url<'a>(params: &'a Value, key: &str) -> HostResult<&'a str> {
    let raw = req_str(params, key)?;
    if !(raw.starts_with("https://") || raw.starts_with("http://")) {
        return Err(HostError::invalid_arguments(format!(
            "Parameter '{key}' must be an http:// or https:// URL"
        )));
    }
    Ok(raw)
}

fn validate_lang_code(raw: &str) -> HostResult<String> {
    let trimmed = raw.trim();
    if trimmed.len() < 2
        || trimmed.len() > 16
        || !trimmed
            .chars()
            .all(|c| c.is_ascii_alphanumeric() || c == '-' || c == '_')
    {
        return Err(HostError::invalid_arguments(
            "Valid target language code (2..=16 ASCII characters) is required",
        ));
    }
    Ok(trimmed.to_string())
}

fn handle_translate(host: &FabushiAppHost, req_id: &str, params: &Value) -> HostResult<Value> {
    let _ = require_bearer_token(host)?;
    let raw_lang = params
        .get("to_lang")
        .or_else(|| params.get("target_lang"))
        .or_else(|| params.get("target_language"))
        .and_then(|v| v.as_str())
        .ok_or_else(|| HostError::invalid_arguments("Missing required string 'to_lang'"))?;
    let to_lang = validate_lang_code(raw_lang)?;

    let text = params
        .get("text")
        .and_then(|v| v.as_str())
        .map(str::trim)
        .filter(|s| !s.is_empty());
    let chat_id = params.get("chat_id").and_then(|v| v.as_i64());
    let message_id = params
        .get("message_id")
        .or_else(|| params.get("msg_id"))
        .and_then(|v| v.as_i64());
    if text.is_none() && (chat_id.is_none() || message_id.is_none()) {
        return Err(HostError::invalid_arguments(
            "Provide either non-empty 'text' or both 'chat_id' and 'message_id'",
        ));
    }

    let mut body = Map::new();
    body.insert("to_lang".to_string(), json!(to_lang));
    if let Some(t) = text {
        body.insert("text".to_string(), json!(t));
    }
    if let Some(cid) = chat_id {
        body.insert("chat_id".to_string(), json!(cid));
    }
    if let Some(mid) = message_id {
        body.insert("message_id".to_string(), json!(mid));
    }
    if let Some(from_lang) = params
        .get("from_lang")
        .or_else(|| params.get("source_lang"))
        .and_then(|v| v.as_str())
        .map(str::trim)
        .filter(|s| !s.is_empty())
    {
        body.insert("from_lang".to_string(), json!(from_lang));
    }

    v271_post_json(
        host,
        req_id,
        "/api/v1/messages/translate",
        &[],
        Some(Value::Object(body)),
    )
}

fn handle_transcribe(host: &FabushiAppHost, req_id: &str, params: &Value) -> HostResult<Value> {
    let _ = require_bearer_token(host)?;
    let file_id = params
        .get("file_id")
        .and_then(|v| v.as_str())
        .map(str::trim)
        .filter(|s| !s.is_empty());
    let chat_id = params.get("chat_id").and_then(|v| v.as_i64());
    let message_id = params
        .get("message_id")
        .or_else(|| params.get("msg_id"))
        .and_then(|v| v.as_i64());

    if file_id.is_none() && (chat_id.is_none() || message_id.is_none()) {
        return Err(HostError::invalid_arguments(
            "Provide either 'file_id' or both 'chat_id' and 'message_id' for server transcription",
        ));
    }

    let mut body = Map::new();
    if let Some(fid) = file_id {
        body.insert("file_id".to_string(), json!(fid));
    }
    if let Some(cid) = chat_id {
        body.insert("chat_id".to_string(), json!(cid));
    }
    if let Some(mid) = message_id {
        body.insert("message_id".to_string(), json!(mid));
    }
    if let Some(lang) = params
        .get("language")
        .or_else(|| params.get("lang"))
        .and_then(|v| v.as_str())
        .map(str::trim)
        .filter(|s| !s.is_empty())
    {
        body.insert("language".to_string(), json!(lang));
    }

    v271_post_json(
        host,
        req_id,
        "/api/v1/messages/transcribe",
        &[],
        Some(Value::Object(body)),
    )
}

fn handle_link_preview(
    host: &FabushiAppHost,
    req_id: &str,
    params: &Value,
    allow_alias_fallback: bool,
) -> HostResult<Value> {
    let _ = require_bearer_token(host)?;
    let url = validate_http_url(params, "url")?;
    let body = json!({ "url": url });
    match v271_post_json(
        host,
        req_id,
        "/api/v1/media/webpage-preview",
        &[],
        Some(body.clone()),
    ) {
        Err(err) if allow_alias_fallback && err.code == "not_found" => {
            v271_post_json(host, req_id, "/api/v1/link-preview", &[], Some(body))
        }
        other => other,
    }
}

fn handle_instant_view_fetch(
    host: &FabushiAppHost,
    req_id: &str,
    params: &Value,
) -> HostResult<Value> {
    let _ = require_bearer_token(host)?;
    let url = validate_http_url(params, "url")?;
    let query = vec![("url", url.to_string())];
    v271_get_json_cached(host, req_id, "im_v2_iv", url, "/api/v1/iv/fetch", &query)
}

fn handle_streaming_draft(host: &FabushiAppHost, params: &Value) -> HostResult<Value> {
    let chat_id = req_i64(params, "chat_id")?;
    let bot_user_id = params
        .get("bot_user_id")
        .and_then(|v| v.as_u64().or_else(|| v.as_i64().and_then(|n| (n >= 0).then_some(n as u64))))
        .unwrap_or(0);
    let draft_id = params.get("draft_id").and_then(|v| v.as_i64());
    let topic_id = params
        .get("topic_id")
        .or_else(|| params.get("message_thread_id"))
        .and_then(|v| v.as_i64());
    let done = params.get("done").and_then(|v| v.as_bool()).unwrap_or(false);
    let text = params
        .get("text")
        .or_else(|| params.get("detail"))
        .and_then(|v| v.as_str())
        .unwrap_or("");
    let now_ms = Utc::now().timestamp_millis();

    let client = host.client();
    host.with_fenced_session_read(&client, || Ok(()))?;

    let is_streaming = !done && !text.trim().is_empty();
    let state = if is_streaming {
        "streaming_draft"
    } else {
        "idle"
    };

    host.emit_event(
        "botActivityChanged",
        json!({
            "chat_id": chat_id,
            "bot_user_id": bot_user_id,
            "state": state,
            "detail": if is_streaming { json!(text) } else { Value::Null },
        }),
    );

    if is_streaming {
        host.emit_event(
            "draftUpdated",
            json!({
                "chat_id": chat_id,
                "topic_id": topic_id,
                "draft": {
                    "chat_id": chat_id,
                    "topic_id": topic_id,
                    "text": text,
                    "reply_to_msg_id": draft_id,
                    "entities": [],
                    "date_ms": now_ms,
                }
            }),
        );
    }

    Ok(json!({
        "chat_id": chat_id,
        "bot_user_id": bot_user_id,
        "state": state,
        "draft_id": draft_id,
        "topic_id": topic_id,
        "updated_at_ms": now_ms,
    }))
}

fn handle_send_extended(host: &FabushiAppHost, req_id: &str, params: &Value) -> HostResult<Value> {
    let _ = require_bearer_token(host)?;
    let chat_id = req_i64(params, "chat_id")?;

    let mut body = Map::new();
    body.insert("chat_id".to_string(), json!(chat_id));

    let raw_text = params
        .get("text")
        .and_then(|v| v.as_str())
        .map(ToOwned::to_owned);

    if let Some(content_val) = params.get("content").filter(|v| !v.is_null()) {
        let mut parsed: MessageContent = serde_json::from_value(content_val.clone())
            .map_err(|e| HostError::invalid_arguments(format!("Invalid message 'content': {e}")))?;
        let propagated = propagate_media_caption(&mut parsed, raw_text.as_deref());
        let encoded = serde_json::to_value(&parsed)
            .map_err(|e| HostError::internal(format!("Failed to serialize content: {e}")))?;
        body.insert("content".to_string(), encoded);
        if let Some(ref t) = raw_text {
            if !t.trim().is_empty() {
                body.insert("text".to_string(), json!(t));
            } else if let Some(cap) = propagated {
                body.insert("text".to_string(), json!(cap));
            }
        } else if let Some(cap) = propagated {
            body.insert("text".to_string(), json!(cap));
        }
    } else if let Some(t) = raw_text {
        body.insert("text".to_string(), json!(t));
    } else {
        return Err(HostError::invalid_arguments(
            "Provide either 'text' or 'content' for extended message send",
        ));
    }

    let passthrough_keys = [
        "entities",
        "reply_to",
        "quote_text",
        "topic_id",
        "client_nonce",
        "forward_from_chat_id",
        "forward_from_msg_id",
        "silent",
        "scheduled_at_ms",
        "send_when_online",
        "schedule_repeat_period",
        "ttl_seconds",
        "media_spoiler",
        "invert_caption",
        "effect_id",
        "grouped_id",
        "reply_markup",
        "inline_keyboard",
        "send_as_peer_id",
        "skip_server_bot_reply",
    ];
    for key in passthrough_keys {
        if let Some(val) = params.get(key).filter(|v| !v.is_null()) {
            body.insert(key.to_string(), val.clone());
        }
    }

    v271_post_json(
        host,
        req_id,
        "/api/v1/messages/send",
        &[],
        Some(Value::Object(body)),
    )
}

fn handle_chat_export(host: &FabushiAppHost, req_id: &str, params: &Value) -> HostResult<Value> {
    let _ = require_bearer_token(host)?;
    let chat_id = req_i64(params, "chat_id")?;
    let mut query: Vec<(&str, String)> = Vec::new();
    if let Some(fmt) = params
        .get("format")
        .and_then(|v| v.as_str())
        .map(str::trim)
        .filter(|s| !s.is_empty())
    {
        query.push(("format", fmt.to_string()));
    }
    if let Some(limit) = params.get("limit").and_then(|v| v.as_u64()) {
        query.push(("limit", limit.to_string()));
    }
    if let Some(include_media) = params.get("include_media").and_then(|v| v.as_bool()) {
        query.push(("include_media", include_media.to_string()));
    }
    let path = format!("/api/v1/chats/{chat_id}/export");
    v271_get_json(host, req_id, &path, &query)
}

fn handle_scheduled_list(host: &FabushiAppHost, req_id: &str, params: &Value) -> HostResult<Value> {
    let _ = require_bearer_token(host)?;
    let chat_id = req_i64(params, "chat_id")?;
    let path = format!("/api/v1/chats/{chat_id}/scheduled");
    v271_get_json(host, req_id, &path, &[])
}

fn handle_scheduled_update(
    host: &FabushiAppHost,
    req_id: &str,
    params: &Value,
) -> HostResult<Value> {
    let _ = require_bearer_token(host)?;
    let chat_id = req_i64(params, "chat_id")?;
    let msg_id = params
        .get("message_id")
        .or_else(|| params.get("msg_id"))
        .and_then(|v| v.as_i64())
        .ok_or_else(|| HostError::invalid_arguments("Missing required i64 'message_id'"))?;
    let path = format!("/api/v1/chats/{chat_id}/scheduled/{msg_id}");
    v271_put_json(host, req_id, &path, &[], Some(params.clone()))
}

fn handle_scheduled_delete(
    host: &FabushiAppHost,
    req_id: &str,
    params: &Value,
) -> HostResult<Value> {
    let _ = require_bearer_token(host)?;
    let chat_id = req_i64(params, "chat_id")?;
    let msg_id = params
        .get("message_id")
        .or_else(|| params.get("msg_id"))
        .and_then(|v| v.as_i64())
        .ok_or_else(|| HostError::invalid_arguments("Missing required i64 'message_id'"))?;
    let path = format!("/api/v1/chats/{chat_id}/scheduled/{msg_id}");
    v271_delete_json(host, req_id, &path, &[], None)
}

fn handle_scheduled_send_now(
    host: &FabushiAppHost,
    req_id: &str,
    params: &Value,
) -> HostResult<Value> {
    let _ = require_bearer_token(host)?;
    let chat_id = req_i64(params, "chat_id")?;
    let msg_id = params
        .get("message_id")
        .or_else(|| params.get("msg_id"))
        .and_then(|v| v.as_i64())
        .ok_or_else(|| HostError::invalid_arguments("Missing required i64 'message_id'"))?;
    let path = format!("/api/v1/chats/{chat_id}/scheduled/{msg_id}/send-now");
    v271_post_json(host, req_id, &path, &[], Some(json!({})))
}

fn handle_mark_unread(host: &FabushiAppHost, req_id: &str, params: &Value) -> HostResult<Value> {
    let _ = require_bearer_token(host)?;
    let chat_id = req_i64(params, "chat_id")?;
    let unread = params
        .get("unread")
        .or_else(|| params.get("marked_unread"))
        .and_then(|v| v.as_bool())
        .unwrap_or(true);
    let path = format!("/api/v1/chats/{chat_id}/mark-unread");
    v271_post_json(host, req_id, &path, &[], Some(json!({ "unread": unread })))
}

fn handle_join_requests_list(
    host: &FabushiAppHost,
    req_id: &str,
    params: &Value,
) -> HostResult<Value> {
    let _ = require_bearer_token(host)?;
    let chat_id = req_i64(params, "chat_id")?;
    let mut query: Vec<(&str, String)> = Vec::new();
    if let Some(status) = params
        .get("status")
        .and_then(|v| v.as_str())
        .map(str::trim)
        .filter(|s| !s.is_empty())
    {
        query.push(("status", status.to_string()));
    }
    let path = format!("/api/v1/chats/{chat_id}/join-requests");
    v271_get_json(host, req_id, &path, &query)
}

fn handle_join_request_decision(
    host: &FabushiAppHost,
    req_id: &str,
    params: &Value,
    approve: bool,
) -> HostResult<Value> {
    let _ = require_bearer_token(host)?;
    let chat_id = req_i64(params, "chat_id")?;
    let user_id = req_u64(params, "user_id")?;
    let verb = if approve { "approve" } else { "decline" };
    let path = format!("/api/v1/chats/{chat_id}/join-requests/{user_id}/{verb}");
    v271_post_json(host, req_id, &path, &[], Some(json!({})))
}

fn handle_admin_log(host: &FabushiAppHost, req_id: &str, params: &Value) -> HostResult<Value> {
    let _ = require_bearer_token(host)?;
    let chat_id = req_i64(params, "chat_id")?;
    let mut query: Vec<(&str, String)> = Vec::new();
    if let Some(filter) = params
        .get("filter")
        .or_else(|| params.get("action"))
        .and_then(|v| v.as_str())
        .map(str::trim)
        .filter(|s| !s.is_empty())
    {
        query.push(("filter", filter.to_string()));
    }
    if let Some(admin_id) = params.get("admin_id").and_then(|v| v.as_u64()) {
        query.push(("admin_id", admin_id.to_string()));
    }
    if let Some(limit) = params.get("limit").and_then(|v| v.as_u64()) {
        query.push(("limit", limit.to_string()));
    }
    let path = format!("/api/v1/chats/{chat_id}/admin-log");
    let cache_key = format!("chat:{chat_id}:{}", query.len());
    v271_get_json_cached(host, req_id, "im_v2_admin_log", &cache_key, &path, &query)
}

fn handle_todo_action(
    host: &FabushiAppHost,
    req_id: &str,
    params: &Value,
    verb: &str,
) -> HostResult<Value> {
    let _ = require_bearer_token(host)?;
    let chat_id = req_i64(params, "chat_id")?;
    let msg_id = params
        .get("message_id")
        .or_else(|| params.get("msg_id"))
        .and_then(|v| v.as_i64())
        .ok_or_else(|| HostError::invalid_arguments("Missing required i64 'message_id'"))?;
    let path = format!("/api/v1/chats/{chat_id}/messages/{msg_id}/todo/{verb}");
    v271_post_json(host, req_id, &path, &[], Some(params.clone()))
}

fn handle_saved_tags_list(
    host: &FabushiAppHost,
    req_id: &str,
    params: &Value,
) -> HostResult<Value> {
    let _ = require_bearer_token(host)?;
    let mut query: Vec<(&str, String)> = Vec::new();
    if let Some(tag) = params
        .get("tag")
        .or_else(|| params.get("emoji"))
        .and_then(|v| v.as_str())
        .map(str::trim)
        .filter(|s| !s.is_empty())
    {
        query.push(("tag", tag.to_string()));
    }
    let cache_key = query
        .first()
        .map(|(_, v)| format!("tag:{v}"))
        .unwrap_or_else(|| "all".to_string());
    v271_get_json_cached(
        host,
        req_id,
        "im_v2_saved_tags",
        &cache_key,
        "/api/v1/saved/tags",
        &query,
    )
}

fn handle_saved_tags_add(host: &FabushiAppHost, req_id: &str, params: &Value) -> HostResult<Value> {
    let _ = require_bearer_token(host)?;
    let _ = params
        .get("tag")
        .or_else(|| params.get("emoji"))
        .and_then(|v| v.as_str())
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .ok_or_else(|| HostError::invalid_arguments("Missing required string 'tag'"))?;
    v271_post_json(host, req_id, "/api/v1/saved/tags", &[], Some(params.clone()))
}

fn handle_saved_tags_remove(
    host: &FabushiAppHost,
    req_id: &str,
    params: &Value,
) -> HostResult<Value> {
    let _ = require_bearer_token(host)?;
    let tag = params
        .get("tag")
        .or_else(|| params.get("emoji"))
        .and_then(|v| v.as_str())
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .ok_or_else(|| HostError::invalid_arguments("Missing required string 'tag'"))?;
    let encoded_tag = encode_path_segment(tag)?;
    let mut query: Vec<(&str, String)> = Vec::new();
    if let Some(mid) = params.get("message_id").and_then(|v| v.as_i64()) {
        query.push(("message_id", mid.to_string()));
    }
    let path = format!("/api/v1/saved/tags/{encoded_tag}");
    v271_delete_json(host, req_id, &path, &query, None)
}

fn handle_shared_media(host: &FabushiAppHost, req_id: &str, params: &Value) -> HostResult<Value> {
    let _ = require_bearer_token(host)?;
    let chat_id = req_i64(params, "chat_id")?;
    let mut query: Vec<(&str, String)> = Vec::new();
    for key in ["kind", "filter", "cursor"] {
        if let Some(val) = params
            .get(key)
            .and_then(|v| v.as_str())
            .map(str::trim)
            .filter(|s| !s.is_empty())
        {
            query.push((key, val.to_string()));
        }
    }
    if let Some(limit) = params.get("limit").and_then(|v| v.as_u64()) {
        query.push(("limit", limit.to_string()));
    }
    let path = format!("/api/v1/chats/{chat_id}/shared_media");
    let cache_key = format!("chat:{chat_id}:{query:?}");
    v271_get_json_cached(
        host,
        req_id,
        "im_v2_shared_media",
        &cache_key,
        &path,
        &query,
    )
}

/// Handles the dedicated `imV2.*` / `im_v2.*` namespace for v2.6.0–v2.6.2 IM parity actions.
pub fn handle_im_v2(
    host: &FabushiAppHost,
    req_id: &str,
    action: &str,
    params: &Value,
) -> HostResult<Value> {
    match action {
        "translate" => handle_translate(host, req_id, params),
        "transcribe" => handle_transcribe(host, req_id, params),
        "linkPreview" => handle_link_preview(host, req_id, params, true),
        "webpagePreview" => handle_link_preview(host, req_id, params, false),
        "instantView" | "ivFetch" | "instantViewFetch" => {
            handle_instant_view_fetch(host, req_id, params)
        }
        "streamingDraft" => handle_streaming_draft(host, params),
        "sendExtended" | "sendOptions" => handle_send_extended(host, req_id, params),
        "chatExport" | "exportChat" => handle_chat_export(host, req_id, params),
        "scheduledList" => handle_scheduled_list(host, req_id, params),
        "scheduledUpdate" => handle_scheduled_update(host, req_id, params),
        "scheduledDelete" => handle_scheduled_delete(host, req_id, params),
        "scheduledSendNow" => handle_scheduled_send_now(host, req_id, params),
        "markUnread" => handle_mark_unread(host, req_id, params),
        "joinRequestsList" => handle_join_requests_list(host, req_id, params),
        "joinRequestApprove" => handle_join_request_decision(host, req_id, params, true),
        "joinRequestDecline" => handle_join_request_decision(host, req_id, params, false),
        "adminLog" => handle_admin_log(host, req_id, params),
        "forwardBatch" => {
            let _ = require_bearer_token(host)?;
            v271_post_json(host, req_id, "/api/v1/messages/forward", &[], Some(params.clone()))
        }
        "todoToggle" => handle_todo_action(host, req_id, params, "toggle"),
        "todoAppend" => handle_todo_action(host, req_id, params, "append"),
        "pollVoters" => {
            let _ = require_bearer_token(host)?;
            let poll_id = req_u64(params, "poll_id")?;
            let path = format!("/api/v1/polls/{poll_id}/voters");
            v271_get_json(host, req_id, &path, &[])
        }
        "savedTagsList" => handle_saved_tags_list(host, req_id, params),
        "savedTagsAdd" => handle_saved_tags_add(host, req_id, params),
        "savedTagsRemove" => handle_saved_tags_remove(host, req_id, params),
        "report" => {
            let _ = require_bearer_token(host)?;
            v271_post_json(host, req_id, "/api/v1/reports", &[], Some(params.clone()))
        }
        "sharedMedia" => handle_shared_media(host, req_id, params),
        "storyReply" => {
            let _ = require_bearer_token(host)?;
            let story_id = encode_path_segment(req_str(params, "story_id")?)?;
            let path = format!("/api/v1/stories/{story_id}/reply");
            v271_post_json(host, req_id, &path, &[], Some(params.clone()))
        }
        "secretChatInit" => {
            let _ = require_bearer_token(host)?;
            v271_post_json(host, req_id, "/api/v1/secret-chats/init", &[], Some(params.clone()))
        }
        "secretChatAccept" => {
            let _ = require_bearer_token(host)?;
            v271_post_json(host, req_id, "/api/v1/secret-chats/accept", &[], Some(params.clone()))
        }
        "secretChatRekey" => {
            let _ = require_bearer_token(host)?;
            v271_post_json(host, req_id, "/api/v1/secret-chats/rekey", &[], Some(params.clone()))
        }
        "secretChatDestroy" => {
            let _ = require_bearer_token(host)?;
            v271_post_json(host, req_id, "/api/v1/secret-chats/destroy", &[], Some(params.clone()))
        }
        "secretChatGet" => {
            let _ = require_bearer_token(host)?;
            let chat_id = req_i64(params, "chat_id")?;
            let path = format!("/api/v1/secret-chats/{chat_id}");
            v271_get_json(host, req_id, &path, &[])
        }
        "groupCallCreate" => {
            let _ = require_bearer_token(host)?;
            v271_post_json(host, req_id, "/api/v1/calls/group/create", &[], Some(params.clone()))
        }
        "groupCallJoin" => {
            let _ = require_bearer_token(host)?;
            v271_post_json(host, req_id, "/api/v1/calls/group/join", &[], Some(params.clone()))
        }
        "groupCallLeave" => {
            let _ = require_bearer_token(host)?;
            v271_post_json(host, req_id, "/api/v1/calls/group/leave", &[], Some(params.clone()))
        }
        "groupCallMute" => {
            let _ = require_bearer_token(host)?;
            v271_post_json(host, req_id, "/api/v1/calls/group/mute", &[], Some(params.clone()))
        }
        "groupCallRaiseHand" => {
            let _ = require_bearer_token(host)?;
            v271_post_json(
                host,
                req_id,
                "/api/v1/calls/group/raise-hand",
                &[],
                Some(params.clone()),
            )
        }
        "groupCallScreenShare" => {
            let _ = require_bearer_token(host)?;
            v271_post_json(
                host,
                req_id,
                "/api/v1/calls/group/screen-share",
                &[],
                Some(params.clone()),
            )
        }
        "groupCallGet" => {
            let _ = require_bearer_token(host)?;
            let chat_id = req_i64(params, "chat_id")?;
            let path = format!("/api/v1/calls/group/{chat_id}");
            v271_get_json(host, req_id, &path, &[])
        }
        _ => Err(HostError::unknown_command(&format!("imV2.{action}"))),
    }
}

/// Fallback handler for additive v2.6.0–v2.7.1 `chats.*` actions routed via `dispatch.rs`.
pub fn handle_chats_v271_extension(
    host: &FabushiAppHost,
    req_id: &str,
    action: &str,
    params: &Value,
) -> HostResult<Value> {
    match action {
        "markUnread" => handle_mark_unread(host, req_id, params),
        "joinRequestsList" => handle_join_requests_list(host, req_id, params),
        "joinRequestApprove" => handle_join_request_decision(host, req_id, params, true),
        "joinRequestDecline" => handle_join_request_decision(host, req_id, params, false),
        "adminLog" => handle_admin_log(host, req_id, params),
        "scheduledList" => handle_scheduled_list(host, req_id, params),
        "scheduledUpdate" => handle_scheduled_update(host, req_id, params),
        "scheduledDelete" => handle_scheduled_delete(host, req_id, params),
        "scheduledSendNow" => handle_scheduled_send_now(host, req_id, params),
        "permissionsUpdate" => {
            let _ = require_bearer_token(host)?;
            let chat_id = req_i64(params, "chat_id")?;
            let path = format!("/api/v1/chats/{chat_id}/permissions");
            v271_put_json(host, req_id, &path, &[], Some(params.clone()))
        }
        "memberRestrict" => {
            let _ = require_bearer_token(host)?;
            let chat_id = req_i64(params, "chat_id")?;
            let user_id = req_u64(params, "user_id")?;
            let path = format!("/api/v1/chats/{chat_id}/members/{user_id}/restrict");
            v271_put_json(host, req_id, &path, &[], Some(params.clone()))
        }
        "transferOwnership" => {
            let _ = require_bearer_token(host)?;
            let chat_id = req_i64(params, "chat_id")?;
            let path = format!("/api/v1/chats/{chat_id}/transfer-ownership");
            v271_post_json(host, req_id, &path, &[], Some(params.clone()))
        }
        "boostsList" => {
            let _ = require_bearer_token(host)?;
            let chat_id = req_i64(params, "chat_id")?;
            let path = format!("/api/v1/chats/{chat_id}/boosts");
            v271_get_json(host, req_id, &path, &[])
        }
        "boostCreate" => {
            let _ = require_bearer_token(host)?;
            let chat_id = req_i64(params, "chat_id")?;
            let path = format!("/api/v1/chats/{chat_id}/boosts");
            v271_post_json(host, req_id, &path, &[], Some(params.clone()))
        }
        "sharedMedia" => handle_shared_media(host, req_id, params),
        "exportV2" => handle_chat_export(host, req_id, params),
        _ => Err(HostError::unknown_command(&format!("chats.{action}"))),
    }
}

/// Fallback handler for additive v2.6.0–v2.7.1 `messages.*` actions routed via `dispatch.rs`.
pub fn handle_messages_v271_extension(
    host: &FabushiAppHost,
    req_id: &str,
    action: &str,
    params: &Value,
) -> HostResult<Value> {
    match action {
        "translate" => handle_translate(host, req_id, params),
        "transcribe" => handle_transcribe(host, req_id, params),
        "webpagePreview" => handle_link_preview(host, req_id, params, false),
        "linkPreview" => handle_link_preview(host, req_id, params, true),
        "instantViewFetch" | "ivFetch" => handle_instant_view_fetch(host, req_id, params),
        "streamingDraft" => handle_streaming_draft(host, params),
        "sendExtended" | "sendOptions" => handle_send_extended(host, req_id, params),
        "forwardBatch" => {
            let _ = require_bearer_token(host)?;
            v271_post_json(host, req_id, "/api/v1/messages/forward", &[], Some(params.clone()))
        }
        "commentsList" => {
            let _ = require_bearer_token(host)?;
            let chat_id = req_i64(params, "chat_id")?;
            let msg_id = params
                .get("message_id")
                .or_else(|| params.get("msg_id"))
                .and_then(|v| v.as_i64())
                .ok_or_else(|| HostError::invalid_arguments("Missing required i64 'message_id'"))?;
            let path = format!("/api/v1/chats/{chat_id}/messages/{msg_id}/comments");
            v271_get_json(host, req_id, &path, &[])
        }
        "todoToggle" => handle_todo_action(host, req_id, params, "toggle"),
        "todoAppend" => handle_todo_action(host, req_id, params, "append"),
        "pollVoters" => {
            let _ = require_bearer_token(host)?;
            let poll_id = req_u64(params, "poll_id")?;
            let path = format!("/api/v1/polls/{poll_id}/voters");
            v271_get_json(host, req_id, &path, &[])
        }
        "savedTagsList" => handle_saved_tags_list(host, req_id, params),
        "savedTagsAdd" => handle_saved_tags_add(host, req_id, params),
        "savedTagsRemove" => handle_saved_tags_remove(host, req_id, params),
        "report" => {
            let _ = require_bearer_token(host)?;
            v271_post_json(host, req_id, "/api/v1/reports", &[], Some(params.clone()))
        }
        _ => Err(HostError::unknown_command(&format!("messages.{action}"))),
    }
}
