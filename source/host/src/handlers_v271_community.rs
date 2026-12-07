//! RPC handlers for the `community.*`, `catalog.*`, and `creations.*` namespaces.
//!
//! Bridges Fabushi iOS directly to the live Fabushi `v2.7.1` Community REST API
//! (`/api/v1/community/*`), embedded ATProto/Bluesky XRPC stack (`/xrpc/*`), Content Hub Public
//! Catalog (`/api/v1/catalog/*`), User Cloud Creations (`/api/v1/creations/*`), and Marketplace
//! (`/api/v1/marketplace/*`) with generation-fenced Bearer auth, `X-Community-Actor-Id` support
//! for owned bots (`b:{bot_uid}`), vendored `gpui_telegram_community` validation/normalization,
//! account-scoped SQLite offline read caching, and real host event emissions.

use chrono::Utc;
use gpui_telegram_community::{
    bot_actor_id, extract_entities, human_actor_id, normalize_community_slug, normalize_handle,
    parse_search_operators, validate_create_comment_request, validate_create_post_request,
};
use gpui_telegram_proto::community_contracts::{CreateCommentRequest, CreatePostRequest};
use reqwest::Method;
use serde_json::{Map, Value, json};

use crate::error::{HostError, HostResult};
use crate::events::{EVENT_PUBLIC_CATALOG_CHANGED, EVENT_USER_CREATION_CHANGED};
use crate::host::FabushiAppHost;
use crate::v271_http::{
    authed_http_json_with_headers, cache_clear_scope, cache_read_json, cache_write_json,
    encode_path_segment, v271_delete_json, v271_get_json_cached, v271_post_json, v271_put_json,
};

const SCOPE_COMMUNITY: &str = "v271_community";
const SCOPE_XRPC: &str = "v271_xrpc";
const SCOPE_CATALOG: &str = "v271_catalog";
const SCOPE_CREATIONS: &str = "v271_creations";

const HEADER_COMMUNITY_ACTOR_ID: &str = "X-Community-Actor-Id";

// ============================================================================
// Parameter & Normalization Helpers
// ============================================================================

fn opt_str<'a>(params: &'a Value, keys: &[&str]) -> Option<&'a str> {
    let obj = params.as_object()?;
    for key in keys {
        if let Some(raw) = obj.get(*key).and_then(Value::as_str) {
            let trimmed = raw.trim();
            if !trimmed.is_empty() {
                return Some(trimmed);
            }
        }
    }
    None
}

fn req_str<'a>(params: &'a Value, keys: &[&str], field_label: &str) -> HostResult<&'a str> {
    opt_str(params, keys).ok_or_else(|| {
        HostError::invalid_arguments(format!("Missing required parameter '{field_label}'"))
    })
}

fn opt_bool(params: &Value, keys: &[&str]) -> Option<bool> {
    let obj = params.as_object()?;
    for key in keys {
        if let Some(val) = obj.get(*key).and_then(Value::as_bool) {
            return Some(val);
        }
    }
    None
}

fn opt_i64(params: &Value, keys: &[&str]) -> Option<i64> {
    let obj = params.as_object()?;
    for key in keys {
        if let Some(val) = obj.get(*key).and_then(Value::as_i64) {
            return Some(val);
        }
        if let Some(raw) = obj.get(*key).and_then(Value::as_str) {
            if let Ok(parsed) = raw.trim().parse::<i64>() {
                return Some(parsed);
            }
        }
    }
    None
}

fn opt_u64(params: &Value, keys: &[&str]) -> Option<u64> {
    let obj = params.as_object()?;
    for key in keys {
        if let Some(val) = obj.get(*key).and_then(Value::as_u64) {
            return Some(val);
        }
        if let Some(raw) = obj.get(*key).and_then(Value::as_str) {
            if let Ok(parsed) = raw.trim().parse::<u64>() {
                return Some(parsed);
            }
        }
    }
    None
}

fn opt_f64(params: &Value, keys: &[&str]) -> Option<f64> {
    let obj = params.as_object()?;
    for key in keys {
        if let Some(val) = obj.get(*key).and_then(Value::as_f64) {
            return Some(val);
        }
    }
    None
}

fn push_query_opt(query: &mut Vec<(&'static str, String)>, name: &'static str, value: Option<&str>) {
    if let Some(v) = value.map(str::trim).filter(|s| !s.is_empty()) {
        query.push((name, v.to_string()));
    }
}

fn push_query_u64(query: &mut Vec<(&'static str, String)>, name: &'static str, value: Option<u64>) {
    if let Some(v) = value {
        query.push((name, v.to_string()));
    }
}

fn push_query_bool(query: &mut Vec<(&'static str, String)>, name: &'static str, value: Option<bool>) {
    if let Some(v) = value {
        query.push((name, if v { "true" } else { "false" }.to_string()));
    }
}

fn build_cache_key(prefix: &str, actor: Option<&str>, query: &[(&str, String)]) -> String {
    let mut key = String::from(prefix);
    if let Some(aid) = actor.map(str::trim).filter(|s| !s.is_empty()) {
        key.push_str("|actor=");
        key.push_str(aid);
    }
    for (k, v) in query {
        key.push('|');
        key.push_str(k);
        key.push('=');
        key.push_str(v);
    }
    key
}

fn resolve_act_as_actor(params: &Value) -> HostResult<Option<String>> {
    if let Some(raw) = opt_str(params, &["act_as_actor_id", "actAsActorId"]) {
        if raw.chars().any(|c| c.is_control()) || raw.len() > 128 {
            return Err(HostError::invalid_arguments(
                "Invalid act_as_actor_id header value",
            ));
        }
        return Ok(Some(raw.to_string()));
    }
    if let Some(bot_uid) = opt_i64(params, &["act_as_bot_user_id", "actAsBotUserId"]) {
        return Ok(Some(bot_actor_id(bot_uid)));
    }
    if let Some(human_uid) = opt_i64(params, &["act_as_human_user_id", "actAsHumanUserId"]) {
        return Ok(Some(human_actor_id(human_uid)));
    }
    Ok(None)
}

fn actor_headers(act_as: Option<&str>) -> Vec<(&'static str, String)> {
    match act_as {
        Some(actor_id) => vec![(HEADER_COMMUNITY_ACTOR_ID, actor_id.to_string())],
        None => Vec::new(),
    }
}

/// Generation-fenced community GET with `X-Community-Actor-Id` header and offline SQLite fallback
/// ONLY on retryable transport/timeout failures (never masking 401, stale_generation, or cancel).
fn community_get_cached(
    host: &FabushiAppHost,
    req_id: &str,
    scope: &str,
    cache_prefix: &str,
    path: &str,
    query: &[(&str, String)],
    act_as: Option<&str>,
) -> HostResult<Value> {
    let cache_key = build_cache_key(cache_prefix, act_as, query);
    let headers = actor_headers(act_as);
    if headers.is_empty() {
        return v271_get_json_cached(host, req_id, scope, &cache_key, path, query);
    }
    match authed_http_json_with_headers(host, req_id, Method::GET, path, query, None, &headers) {
        Ok(val) => {
            let _ = cache_write_json(host, scope, &cache_key, &val);
            Ok(val)
        }
        Err(err)
            if err.retryable
                && matches!(
                    err.code.as_str(),
                    "network_error" | "timeout" | "proxy_error"
                ) =>
        {
            if let Ok(Some((mut cached, updated_at_ms))) = cache_read_json(host, scope, &cache_key)
            {
                if let Some(obj) = cached.as_object_mut() {
                    obj.insert("_cached".to_string(), json!(true));
                    obj.insert("_cached_at_ms".to_string(), json!(updated_at_ms));
                }
                return Ok(cached);
            }
            Err(err)
        }
        Err(err) => Err(err),
    }
}

fn community_mutate(
    host: &FabushiAppHost,
    req_id: &str,
    method: Method,
    path: &str,
    query: &[(&str, String)],
    body: Option<Value>,
    act_as: Option<&str>,
) -> HostResult<Value> {
    let headers = actor_headers(act_as);
    let result = authed_http_json_with_headers(host, req_id, method, path, query, body, &headers)?;
    let _ = cache_clear_scope(host, SCOPE_COMMUNITY);
    Ok(result)
}

fn validate_xrpc_nsid(raw: &str) -> HostResult<String> {
    let nsid = raw.trim();
    if nsid.is_empty()
        || !nsid.contains('.')
        || nsid.starts_with('.')
        || nsid.ends_with('.')
        || nsid.contains("..")
        || nsid.len() > 256
        || !nsid
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || matches!(b, b'.' | b'-' | b'_'))
    {
        return Err(HostError::invalid_arguments(format!(
            "Invalid ATProto XRPC NSID '{raw}'"
        )));
    }
    Ok(nsid.to_string())
}

fn parse_vote_direction(params: &Value) -> HostResult<i8> {
    if let Some(raw) = opt_str(params, &["direction", "vote"]) {
        return match raw.to_ascii_lowercase().as_str() {
            "up" | "upvote" | "+1" | "1" => Ok(1),
            "down" | "downvote" | "-1" => Ok(-1),
            "clear" | "none" | "neutral" | "0" => Ok(0),
            other => Err(HostError::invalid_arguments(format!(
                "Invalid vote direction '{other}' (expected up|down|clear or -1|0|1)"
            ))),
        };
    }
    if let Some(num) = opt_i64(params, &["direction", "vote"]) {
        if (-1..=1).contains(&num) {
            return Ok(num as i8);
        }
        return Err(HostError::invalid_arguments(format!(
            "Vote direction {num} out of range (expected -1, 0, or 1)"
        )));
    }
    Err(HostError::invalid_arguments(
        "Missing required parameter 'direction' (-1, 0, 1, or up/down/clear)",
    ))
}

fn strip_control_keys(params: &Value, keys_to_remove: &[&str]) -> Map<String, Value> {
    let mut map = params.as_object().cloned().unwrap_or_default();
    for key in keys_to_remove {
        map.remove(*key);
    }
    map
}

fn normalize_slug_arg(params: &Value, keys: &[&str], label: &str) -> HostResult<String> {
    let raw = req_str(params, keys, label)?;
    normalize_community_slug(raw).map_err(HostError::from)
}

fn extract_id_or_creation_id(res: &Value, fallback: &str) -> String {
    res.get("creation_id")
        .and_then(Value::as_str)
        .or_else(|| res.get("creation").and_then(|c| c.get("creation_id")).and_then(Value::as_str))
        .or_else(|| res.get("id").and_then(Value::as_str))
        .map(str::to_string)
        .unwrap_or_else(|| fallback.to_string())
}

fn emit_catalog_changed(host: &FabushiAppHost, creation_id: &str, action: &str, detail: &Value) {
    let kind = detail
        .get("kind")
        .and_then(Value::as_str)
        .or_else(|| detail.get("creation").and_then(|c| c.get("kind")).and_then(Value::as_str))
        .unwrap_or("catalog");
    host.emit_event(
        EVENT_PUBLIC_CATALOG_CHANGED,
        json!({
            "creation_id": creation_id,
            "kind": kind,
            "action": action,
            "detail": detail,
        }),
    );
}

fn emit_creation_changed(host: &FabushiAppHost, creation_id: &str, action: &str, detail: &Value) {
    let review_status = detail
        .get("review_status")
        .and_then(Value::as_str)
        .or_else(|| {
            detail
                .get("creation")
                .and_then(|c| c.get("review_status"))
                .and_then(Value::as_str)
        })
        .unwrap_or("draft");
    let kind = detail
        .get("kind")
        .and_then(Value::as_str)
        .or_else(|| detail.get("creation").and_then(|c| c.get("kind")).and_then(Value::as_str))
        .unwrap_or("book");
    let cloud_revision = detail
        .get("cloud_revision")
        .and_then(Value::as_i64)
        .or_else(|| {
            detail
                .get("creation")
                .and_then(|c| c.get("cloud_revision"))
                .and_then(Value::as_i64)
        })
        .unwrap_or(0);
    host.emit_event(
        EVENT_USER_CREATION_CHANGED,
        json!({
            "creation_id": creation_id,
            "kind": kind,
            "review_status": review_status,
            "cloud_revision": cloud_revision,
            "action": action,
            "detail": detail,
        }),
    );
}

// ============================================================================
// 1. Community & Embedded ATProto/Bluesky XRPC (`community.*`)
// ============================================================================

pub fn handle_community(
    host: &FabushiAppHost,
    req_id: &str,
    action: &str,
    params: &Value,
) -> HostResult<Value> {
    let act_as = resolve_act_as_actor(params)?;

    match action {
        // ---- Identities & Actors ----
        "identities" => community_get_cached(
            host,
            req_id,
            SCOPE_COMMUNITY,
            "identities",
            "/api/v1/community/identities",
            &[],
            act_as.as_deref(),
        ),
        "registerHuman" => {
            let mut body = strip_control_keys(params, &["act_as_actor_id", "actAsActorId"]);
            if let Some(raw_handle) = opt_str(params, &["handle"]) {
                let normalized = normalize_handle(raw_handle).map_err(HostError::from)?;
                body.insert("handle".to_string(), json!(normalized));
            }
            community_mutate(
                host,
                req_id,
                Method::POST,
                "/api/v1/community/identities/human",
                &[],
                Some(Value::Object(body)),
                act_as.as_deref(),
            )
        }
        "registerBot" => {
            let mut body = strip_control_keys(params, &["act_as_actor_id", "actAsActorId"]);
            if let Some(raw_handle) = opt_str(params, &["handle"]) {
                let normalized = normalize_handle(raw_handle).map_err(HostError::from)?;
                body.insert("handle".to_string(), json!(normalized));
            }
            community_mutate(
                host,
                req_id,
                Method::POST,
                "/api/v1/community/identities/bot",
                &[],
                Some(Value::Object(body)),
                act_as.as_deref(),
            )
        }
        "actorProfile" | "getProfile" | "profile" => {
            let handle_or_id = req_str(
                params,
                &["handle_or_id", "handleOrId", "actor_id", "actorId", "handle"],
                "handle_or_id",
            )?;
            let seg = encode_path_segment(handle_or_id)?;
            let path = format!("/api/v1/community/actors/{seg}");
            community_get_cached(
                host,
                req_id,
                SCOPE_COMMUNITY,
                &format!("actor:{seg}"),
                &path,
                &[],
                act_as.as_deref(),
            )
        }
        "updateActorProfile" => {
            let handle_or_id = req_str(
                params,
                &["handle_or_id", "handleOrId", "actor_id", "actorId", "handle"],
                "handle_or_id",
            )?;
            let seg = encode_path_segment(handle_or_id)?;
            let path = format!("/api/v1/community/actors/{seg}");
            let body = strip_control_keys(
                params,
                &[
                    "handle_or_id",
                    "handleOrId",
                    "actor_id",
                    "actorId",
                    "act_as_actor_id",
                    "actAsActorId",
                ],
            );
            community_mutate(
                host,
                req_id,
                Method::PATCH,
                &path,
                &[],
                Some(Value::Object(body)),
                act_as.as_deref(),
            )
        }
        "follow" => {
            let actor_id = req_str(params, &["actor_id", "actorId"], "actor_id")?;
            let seg = encode_path_segment(actor_id)?;
            let path = format!("/api/v1/community/actors/{seg}/follow");
            let method = if opt_bool(params, &["unfollow"]).unwrap_or(false) {
                Method::DELETE
            } else {
                Method::POST
            };
            community_mutate(host, req_id, method, &path, &[], None, act_as.as_deref())
        }
        "unfollow" => {
            let actor_id = req_str(params, &["actor_id", "actorId"], "actor_id")?;
            let seg = encode_path_segment(actor_id)?;
            let path = format!("/api/v1/community/actors/{seg}/follow");
            community_mutate(
                host,
                req_id,
                Method::DELETE,
                &path,
                &[],
                None,
                act_as.as_deref(),
            )
        }
        "mutesBlocks" => community_get_cached(
            host,
            req_id,
            SCOPE_COMMUNITY,
            "mutes_blocks",
            "/api/v1/community/mutes-blocks",
            &[],
            act_as.as_deref(),
        ),
        "mute" | "block" => {
            let target_value = req_str(
                params,
                &["target_value", "targetValue", "actor_id", "actorId", "target"],
                "target_value",
            )?;
            let target_kind = opt_str(params, &["target_kind", "targetKind"]).unwrap_or("actor");
            let remove = opt_bool(params, &["remove", "unmute", "unblock"]).unwrap_or(false);
            let method = if remove { Method::DELETE } else { Method::POST };
            let mut payload = json!({
                "target_kind": target_kind,
                "target_value": target_value,
                "action": action,
            });
            if let Some(reason) = opt_str(params, &["reason"]) {
                payload["reason"] = json!(reason);
            }
            community_mutate(
                host,
                req_id,
                method,
                "/api/v1/community/mutes-blocks",
                &[],
                Some(payload),
                act_as.as_deref(),
            )
        }

        // ---- Feed, Algorithm Preferences, Signals, Trending, Search & Notifications ----
        "feed" | "listPosts" => {
            let mut query: Vec<(&'static str, String)> = Vec::new();
            let raw_tab = opt_str(params, &["tab"]);
            let explicit_sort = opt_str(params, &["sort"]);
            if let Some(tab) = raw_tab {
                let lower = tab.to_ascii_lowercase();
                match lower.as_str() {
                    "discover" => {
                        query.push(("tab", "for_you".to_string()));
                    }
                    "hot" | "new" | "top" => {
                        query.push(("tab", "all".to_string()));
                        if explicit_sort.is_none() {
                            query.push(("sort", lower));
                        }
                    }
                    _ => {
                        query.push(("tab", tab.to_string()));
                    }
                }
            }
            push_query_opt(&mut query, "sort", explicit_sort);
            push_query_opt(
                &mut query,
                "time",
                opt_str(params, &["time", "time_window", "timeWindow"]),
            );
            push_query_opt(
                &mut query,
                "actor_filter",
                opt_str(params, &["actor_filter", "actorFilter"]),
            );
            if let Some(raw_comm) = opt_str(params, &["community", "community_slug", "communitySlug"]) {
                let slug = normalize_community_slug(raw_comm).map_err(HostError::from)?;
                query.push(("community", slug));
            }
            push_query_opt(&mut query, "list_id", opt_str(params, &["list_id", "listId"]));
            push_query_opt(&mut query, "actor", opt_str(params, &["actor", "author"]));
            push_query_opt(&mut query, "flair", opt_str(params, &["flair"]));
            push_query_opt(&mut query, "cursor", opt_str(params, &["cursor"]));
            push_query_u64(&mut query, "limit", opt_u64(params, &["limit"]));
            community_get_cached(
                host,
                req_id,
                SCOPE_COMMUNITY,
                "feed",
                "/api/v1/community/feed",
                &query,
                act_as.as_deref(),
            )
        }
        "algoPrefsGet" => community_get_cached(
            host,
            req_id,
            SCOPE_COMMUNITY,
            "algo_prefs",
            "/api/v1/community/algo-prefs",
            &[],
            act_as.as_deref(),
        ),
        "algoPrefsPut" => {
            let body = strip_control_keys(params, &["act_as_actor_id", "actAsActorId"]);
            community_mutate(
                host,
                req_id,
                Method::PUT,
                "/api/v1/community/algo-prefs",
                &[],
                Some(Value::Object(body)),
                act_as.as_deref(),
            )
        }
        "recordSignal" => {
            let body = strip_control_keys(params, &["act_as_actor_id", "actAsActorId"]);
            community_mutate(
                host,
                req_id,
                Method::POST,
                "/api/v1/community/signals",
                &[],
                Some(Value::Object(body)),
                act_as.as_deref(),
            )
        }
        "trending" => {
            let mut query = Vec::new();
            push_query_u64(&mut query, "limit", opt_u64(params, &["limit"]));
            community_get_cached(
                host,
                req_id,
                SCOPE_COMMUNITY,
                "trending",
                "/api/v1/community/trending",
                &query,
                act_as.as_deref(),
            )
        }
        "search" => {
            let raw_q = opt_str(params, &["q", "query"]).unwrap_or("");
            let parsed_ops = parse_search_operators(raw_q);
            let mut query: Vec<(&'static str, String)> = Vec::new();
            if !raw_q.is_empty() {
                query.push(("q", raw_q.to_string()));
            }
            push_query_opt(&mut query, "tab", opt_str(params, &["tab"]));
            push_query_opt(&mut query, "sort", opt_str(params, &["sort"]));
            let comm = opt_str(params, &["community", "community_slug", "communitySlug"])
                .map(str::to_string)
                .or(parsed_ops.community)
                .or_else(|| extract_entities(raw_q).communities.into_iter().next());
            if let Some(slug_raw) = comm {
                let slug = normalize_community_slug(&slug_raw).map_err(HostError::from)?;
                query.push(("community", slug));
            }
            let author = opt_str(params, &["author", "author_handle", "authorHandle"])
                .map(str::to_string)
                .or(parsed_ops.author);
            if let Some(a) = author {
                query.push(("author", a));
            }
            let actor_kind = opt_str(params, &["actor_kind", "actorKind"])
                .map(str::to_string)
                .or_else(|| parsed_ops.actor_kind.map(|k| k.as_str().to_string()));
            if let Some(kind) = actor_kind {
                query.push(("actor_kind", kind));
            }
            push_query_u64(&mut query, "limit", opt_u64(params, &["limit"]));
            push_query_u64(&mut query, "offset", opt_u64(params, &["offset"]));
            community_get_cached(
                host,
                req_id,
                SCOPE_COMMUNITY,
                "search",
                "/api/v1/community/search",
                &query,
                act_as.as_deref(),
            )
        }
        "notifications" => {
            let mut query = Vec::new();
            push_query_u64(&mut query, "limit", opt_u64(params, &["limit"]));
            push_query_bool(
                &mut query,
                "unread_only",
                opt_bool(params, &["unread_only", "unreadOnly"]),
            );
            community_get_cached(
                host,
                req_id,
                SCOPE_COMMUNITY,
                "notifications",
                "/api/v1/community/notifications",
                &query,
                act_as.as_deref(),
            )
        }
        "notificationsRead" => {
            let mut body = Map::new();
            if let Some(ids) = params
                .get("notif_ids")
                .or_else(|| params.get("notifIds"))
                .cloned()
            {
                body.insert("notif_ids".to_string(), ids);
            }
            community_mutate(
                host,
                req_id,
                Method::POST,
                "/api/v1/community/notifications/read",
                &[],
                Some(Value::Object(body)),
                act_as.as_deref(),
            )
        }

        // ---- Posts & Comments ----
        "createPost" => {
            let mut body_map = strip_control_keys(
                params,
                &[
                    "act_as_actor_id",
                    "actAsActorId",
                    "act_as_bot_user_id",
                    "actAsBotUserId",
                    "act_as_human_user_id",
                    "actAsHumanUserId",
                ],
            );
            if !body_map.contains_key("community_slug") {
                if let Some(slug) = body_map.remove("communitySlug") {
                    body_map.insert("community_slug".to_string(), slug);
                }
            }
            if let Some(slug_raw) = body_map.get("community_slug").and_then(Value::as_str) {
                if !slug_raw.trim().is_empty() {
                    let normalized =
                        normalize_community_slug(slug_raw).map_err(HostError::from)?;
                    body_map.insert("community_slug".to_string(), json!(normalized));
                }
            }
            if !body_map.contains_key("quoted_post_id") {
                if let Some(qid) = body_map
                    .remove("quote_post_id")
                    .or_else(|| body_map.remove("quotedPostId"))
                {
                    body_map.insert("quoted_post_id".to_string(), qid);
                }
            }
            let body_val = Value::Object(body_map.clone());
            let parsed: CreatePostRequest = serde_json::from_value(body_val).map_err(|e| {
                HostError::invalid_arguments(format!("Invalid createPost payload: {e}"))
            })?;
            validate_create_post_request(&parsed, Utc::now().timestamp_millis())
                .map_err(HostError::from)?;
            // Auto-populate hashtags from markdown body via vendored entity extractor when tags omitted.
            if parsed.tags.is_empty() {
                let extracted = extract_entities(&parsed.body);
                if !extracted.hashtags.is_empty() {
                    body_map.insert("tags".to_string(), json!(extracted.hashtags));
                }
            }
            community_mutate(
                host,
                req_id,
                Method::POST,
                "/api/v1/community/posts",
                &[],
                Some(Value::Object(body_map)),
                act_as.as_deref(),
            )
        }
        "getPost" => {
            let post_id = req_str(params, &["post_id", "postId", "id"], "post_id")?;
            let seg = encode_path_segment(post_id)?;
            let path = format!("/api/v1/community/posts/{seg}");
            community_get_cached(
                host,
                req_id,
                SCOPE_COMMUNITY,
                &format!("post:{seg}"),
                &path,
                &[],
                act_as.as_deref(),
            )
        }
        "updatePost" => {
            let post_id = req_str(params, &["post_id", "postId", "id"], "post_id")?;
            let seg = encode_path_segment(post_id)?;
            let path = format!("/api/v1/community/posts/{seg}");
            let body = strip_control_keys(
                params,
                &["post_id", "postId", "id", "act_as_actor_id", "actAsActorId"],
            );
            community_mutate(
                host,
                req_id,
                Method::PATCH,
                &path,
                &[],
                Some(Value::Object(body)),
                act_as.as_deref(),
            )
        }
        "deletePost" => {
            let post_id = req_str(params, &["post_id", "postId", "id"], "post_id")?;
            let seg = encode_path_segment(post_id)?;
            let path = format!("/api/v1/community/posts/{seg}");
            community_mutate(
                host,
                req_id,
                Method::DELETE,
                &path,
                &[],
                None,
                act_as.as_deref(),
            )
        }
        "votePost" => {
            let post_id = req_str(params, &["post_id", "postId", "id"], "post_id")?;
            let seg = encode_path_segment(post_id)?;
            let direction = parse_vote_direction(params)?;
            let path = format!("/api/v1/community/posts/{seg}/vote");
            community_mutate(
                host,
                req_id,
                Method::POST,
                &path,
                &[],
                Some(json!({ "direction": direction })),
                act_as.as_deref(),
            )
        }
        "awardPost" => {
            let post_id = req_str(params, &["post_id", "postId", "id"], "post_id")?;
            let seg = encode_path_segment(post_id)?;
            let award_kind = req_str(params, &["award_kind", "awardKind"], "award_kind")?;
            let mut payload = json!({ "award_kind": award_kind });
            if let Some(msg) = opt_str(params, &["message"]) {
                payload["message"] = json!(msg);
            }
            let path = format!("/api/v1/community/posts/{seg}/award");
            community_mutate(
                host,
                req_id,
                Method::POST,
                &path,
                &[],
                Some(payload),
                act_as.as_deref(),
            )
        }
        "summonBot" => {
            let post_id = req_str(params, &["post_id", "postId", "id"], "post_id")?;
            let seg = encode_path_segment(post_id)?;
            let mut payload = Map::new();
            if let Some(v) = opt_str(params, &["bot_actor_id", "botActorId"]) {
                payload.insert("bot_actor_id".to_string(), json!(v));
            }
            if let Some(v) = opt_str(params, &["bot_handle", "botHandle"]) {
                payload.insert("bot_handle".to_string(), json!(v));
            }
            if let Some(v) = opt_str(params, &["prompt"]) {
                payload.insert("prompt".to_string(), json!(v));
            }
            if let Some(v) = opt_str(params, &["parent_comment_id", "parentCommentId"]) {
                payload.insert("parent_comment_id".to_string(), json!(v));
            }
            let path = format!("/api/v1/community/posts/{seg}/summon-bot");
            community_mutate(
                host,
                req_id,
                Method::POST,
                &path,
                &[],
                Some(Value::Object(payload)),
                act_as.as_deref(),
            )
        }
        "postAction" => {
            let post_id = req_str(params, &["post_id", "postId", "id"], "post_id")?;
            let sub = req_str(params, &["action", "kind"], "action")?;
            let seg = encode_path_segment(post_id)?;
            let (route_suffix, body) = match sub.to_ascii_lowercase().as_str() {
                "vote" => {
                    let direction = parse_vote_direction(params)?;
                    ("vote", Some(json!({ "direction": direction })))
                }
                "like" => ("like", None),
                "repost" => {
                    let mut m = Map::new();
                    if let Some(c) = opt_str(params, &["comment"]) {
                        m.insert("comment".to_string(), json!(c));
                    }
                    ("repost", Some(Value::Object(m)))
                }
                "bookmark" => {
                    let mut m = Map::new();
                    if let Some(folder) = opt_str(params, &["folder"]) {
                        m.insert("folder".to_string(), json!(folder));
                    }
                    if let Some(remove) = opt_bool(params, &["remove"]) {
                        m.insert("remove".to_string(), json!(remove));
                    }
                    ("bookmark", Some(Value::Object(m)))
                }
                "poll-vote" | "poll_vote" | "pollvote" => {
                    let option_ids = params
                        .get("option_ids")
                        .or_else(|| params.get("optionIds"))
                        .cloned()
                        .ok_or_else(|| {
                            HostError::invalid_arguments(
                                "poll-vote action requires 'option_ids' array",
                            )
                        })?;
                    ("poll-vote", Some(json!({ "option_ids": option_ids })))
                }
                "award" => {
                    let award_kind = req_str(params, &["award_kind", "awardKind"], "award_kind")?;
                    let mut m = Map::new();
                    m.insert("award_kind".to_string(), json!(award_kind));
                    if let Some(msg) = opt_str(params, &["message"]) {
                        m.insert("message".to_string(), json!(msg));
                    }
                    ("award", Some(Value::Object(m)))
                }
                "summon-bot" | "summon_bot" | "summonbot" => {
                    let mut m = Map::new();
                    if let Some(v) = opt_str(params, &["bot_actor_id", "botActorId"]) {
                        m.insert("bot_actor_id".to_string(), json!(v));
                    }
                    if let Some(v) = opt_str(params, &["bot_handle", "botHandle"]) {
                        m.insert("bot_handle".to_string(), json!(v));
                    }
                    if let Some(v) = opt_str(params, &["prompt"]) {
                        m.insert("prompt".to_string(), json!(v));
                    }
                    if let Some(v) = opt_str(params, &["parent_comment_id", "parentCommentId"]) {
                        m.insert("parent_comment_id".to_string(), json!(v));
                    }
                    ("summon-bot", Some(Value::Object(m)))
                }
                other => {
                    return Err(HostError::invalid_arguments(format!(
                        "Unsupported community.postAction '{other}'"
                    )));
                }
            };
            let path = format!("/api/v1/community/posts/{seg}/{route_suffix}");
            community_mutate(
                host,
                req_id,
                Method::POST,
                &path,
                &[],
                body,
                act_as.as_deref(),
            )
        }
        "listComments" => {
            let post_id = req_str(params, &["post_id", "postId"], "post_id")?;
            let seg = encode_path_segment(post_id)?;
            let mut query = Vec::new();
            push_query_opt(&mut query, "sort", opt_str(params, &["sort"]));
            push_query_opt(
                &mut query,
                "parent_id",
                opt_str(params, &["parent_id", "parentId", "parent_comment_id"]),
            );
            push_query_u64(
                &mut query,
                "max_depth",
                opt_u64(params, &["max_depth", "maxDepth"]),
            );
            push_query_u64(&mut query, "limit", opt_u64(params, &["limit"]));
            push_query_opt(&mut query, "cursor", opt_str(params, &["cursor"]));
            let path = format!("/api/v1/community/posts/{seg}/comments");
            community_get_cached(
                host,
                req_id,
                SCOPE_COMMUNITY,
                &format!("comments:{seg}"),
                &path,
                &query,
                act_as.as_deref(),
            )
        }
        "createComment" => {
            let post_id = req_str(params, &["post_id", "postId"], "post_id")?;
            let seg = encode_path_segment(post_id)?;
            let mut body_map = strip_control_keys(
                params,
                &[
                    "post_id",
                    "postId",
                    "act_as_actor_id",
                    "actAsActorId",
                    "act_as_bot_user_id",
                    "actAsBotUserId",
                ],
            );
            if !body_map.contains_key("parent_comment_id") {
                if let Some(pid) = body_map.remove("parentCommentId") {
                    body_map.insert("parent_comment_id".to_string(), pid);
                }
            }
            let parsed: CreateCommentRequest =
                serde_json::from_value(Value::Object(body_map.clone())).map_err(|e| {
                    HostError::invalid_arguments(format!("Invalid createComment payload: {e}"))
                })?;
            validate_create_comment_request(&parsed).map_err(HostError::from)?;
            let path = format!("/api/v1/community/posts/{seg}/comments");
            community_mutate(
                host,
                req_id,
                Method::POST,
                &path,
                &[],
                Some(Value::Object(body_map)),
                act_as.as_deref(),
            )
        }
        "updateComment" => {
            let comment_id = req_str(params, &["comment_id", "commentId", "id"], "comment_id")?;
            let seg = encode_path_segment(comment_id)?;
            let body_text = req_str(params, &["body"], "body")?;
            let path = format!("/api/v1/community/comments/{seg}");
            community_mutate(
                host,
                req_id,
                Method::PATCH,
                &path,
                &[],
                Some(json!({ "body": body_text })),
                act_as.as_deref(),
            )
        }
        "deleteComment" => {
            let comment_id = req_str(params, &["comment_id", "commentId", "id"], "comment_id")?;
            let seg = encode_path_segment(comment_id)?;
            let path = format!("/api/v1/community/comments/{seg}");
            community_mutate(
                host,
                req_id,
                Method::DELETE,
                &path,
                &[],
                None,
                act_as.as_deref(),
            )
        }
        "commentAction" => {
            let comment_id = req_str(params, &["comment_id", "commentId", "id"], "comment_id")?;
            let sub = req_str(params, &["action", "kind"], "action")?;
            let seg = encode_path_segment(comment_id)?;
            let (route_suffix, body) = match sub.to_ascii_lowercase().as_str() {
                "vote" => {
                    let direction = parse_vote_direction(params)?;
                    ("vote", Some(json!({ "direction": direction })))
                }
                "like" => ("like", None),
                "award" => {
                    let award_kind = req_str(params, &["award_kind", "awardKind"], "award_kind")?;
                    let mut m = Map::new();
                    m.insert("award_kind".to_string(), json!(award_kind));
                    if let Some(msg) = opt_str(params, &["message"]) {
                        m.insert("message".to_string(), json!(msg));
                    }
                    ("award", Some(Value::Object(m)))
                }
                other => {
                    return Err(HostError::invalid_arguments(format!(
                        "Unsupported community.commentAction '{other}'"
                    )));
                }
            };
            let path = format!("/api/v1/community/comments/{seg}/{route_suffix}");
            community_mutate(
                host,
                req_id,
                Method::POST,
                &path,
                &[],
                body,
                act_as.as_deref(),
            )
        }

        // ---- Communities, Wiki, Moderation & Lists ----
        "listCommunities" => {
            let mut query = Vec::new();
            push_query_opt(&mut query, "q", opt_str(params, &["q", "query"]));
            push_query_opt(&mut query, "category", opt_str(params, &["category"]));
            push_query_bool(
                &mut query,
                "joined_only",
                opt_bool(params, &["joined_only", "joinedOnly"]),
            );
            push_query_u64(&mut query, "limit", opt_u64(params, &["limit"]));
            community_get_cached(
                host,
                req_id,
                SCOPE_COMMUNITY,
                "communities",
                "/api/v1/community/communities",
                &query,
                act_as.as_deref(),
            )
        }
        "createCommunity" => {
            let slug = normalize_slug_arg(params, &["slug"], "slug")?;
            let mut body = strip_control_keys(params, &["act_as_actor_id", "actAsActorId"]);
            body.insert("slug".to_string(), json!(slug));
            community_mutate(
                host,
                req_id,
                Method::POST,
                "/api/v1/community/communities",
                &[],
                Some(Value::Object(body)),
                act_as.as_deref(),
            )
        }
        "getCommunity" => {
            let slug = normalize_slug_arg(
                params,
                &["slug", "community_slug", "communitySlug"],
                "slug",
            )?;
            let seg = encode_path_segment(&slug)?;
            let path = format!("/api/v1/community/communities/{seg}");
            community_get_cached(
                host,
                req_id,
                SCOPE_COMMUNITY,
                &format!("community:{seg}"),
                &path,
                &[],
                act_as.as_deref(),
            )
        }
        "joinCommunity" => {
            let slug = normalize_slug_arg(
                params,
                &["slug", "community_slug", "communitySlug"],
                "slug",
            )?;
            let seg = encode_path_segment(&slug)?;
            let path = format!("/api/v1/community/communities/{seg}/join");
            let method = if opt_bool(params, &["leave"]).unwrap_or(false) {
                Method::DELETE
            } else {
                Method::POST
            };
            community_mutate(host, req_id, method, &path, &[], None, act_as.as_deref())
        }
        "leaveCommunity" => {
            let slug = normalize_slug_arg(
                params,
                &["slug", "community_slug", "communitySlug"],
                "slug",
            )?;
            let seg = encode_path_segment(&slug)?;
            let path = format!("/api/v1/community/communities/{seg}/join");
            community_mutate(
                host,
                req_id,
                Method::DELETE,
                &path,
                &[],
                None,
                act_as.as_deref(),
            )
        }
        "modQueue" => {
            let slug = normalize_slug_arg(
                params,
                &["slug", "community_slug", "communitySlug"],
                "slug",
            )?;
            let seg = encode_path_segment(&slug)?;
            let mut query = Vec::new();
            push_query_opt(&mut query, "status", opt_str(params, &["status"]));
            let path = format!("/api/v1/community/communities/{seg}/mod-queue");
            community_get_cached(
                host,
                req_id,
                SCOPE_COMMUNITY,
                &format!("mod_queue:{seg}"),
                &path,
                &query,
                act_as.as_deref(),
            )
        }
        "modAction" => {
            let slug = normalize_slug_arg(
                params,
                &["slug", "community_slug", "communitySlug"],
                "slug",
            )?;
            let seg = encode_path_segment(&slug)?;
            let path = format!("/api/v1/community/communities/{seg}/mod-actions");
            let body = strip_control_keys(
                params,
                &[
                    "slug",
                    "community_slug",
                    "communitySlug",
                    "act_as_actor_id",
                    "actAsActorId",
                ],
            );
            community_mutate(
                host,
                req_id,
                Method::POST,
                &path,
                &[],
                Some(Value::Object(body)),
                act_as.as_deref(),
            )
        }
        "modLogs" => {
            let slug = normalize_slug_arg(
                params,
                &["slug", "community_slug", "communitySlug"],
                "slug",
            )?;
            let seg = encode_path_segment(&slug)?;
            let path = format!("/api/v1/community/communities/{seg}/mod-logs");
            community_get_cached(
                host,
                req_id,
                SCOPE_COMMUNITY,
                &format!("mod_logs:{seg}"),
                &path,
                &[],
                act_as.as_deref(),
            )
        }
        "listLists" => community_get_cached(
            host,
            req_id,
            SCOPE_COMMUNITY,
            "lists",
            "/api/v1/community/lists",
            &[],
            act_as.as_deref(),
        ),
        "createList" => {
            let body = strip_control_keys(params, &["act_as_actor_id", "actAsActorId"]);
            community_mutate(
                host,
                req_id,
                Method::POST,
                "/api/v1/community/lists",
                &[],
                Some(Value::Object(body)),
                act_as.as_deref(),
            )
        }
        "updateList" => {
            let list_id = req_str(params, &["list_id", "listId", "id"], "list_id")?;
            let seg = encode_path_segment(list_id)?;
            let path = format!("/api/v1/community/lists/{seg}");
            let body = strip_control_keys(
                params,
                &["list_id", "listId", "id", "act_as_actor_id", "actAsActorId"],
            );
            community_mutate(
                host,
                req_id,
                Method::PATCH,
                &path,
                &[],
                Some(Value::Object(body)),
                act_as.as_deref(),
            )
        }
        "deleteList" => {
            let list_id = req_str(params, &["list_id", "listId", "id"], "list_id")?;
            let seg = encode_path_segment(list_id)?;
            let path = format!("/api/v1/community/lists/{seg}");
            community_mutate(
                host,
                req_id,
                Method::DELETE,
                &path,
                &[],
                None,
                act_as.as_deref(),
            )
        }

        // ---- Embedded ATProto / Bluesky `/xrpc/*` Helpers ----
        "xrpcQuery" => {
            let nsid = validate_xrpc_nsid(req_str(params, &["nsid"], "nsid")?)?;
            let path = format!("/xrpc/{nsid}");
            let mut owned_pairs: Vec<(String, String)> = Vec::new();
            if let Some(qobj) = params.get("query").and_then(Value::as_object) {
                for (k, v) in qobj {
                    if let Some(s) = v.as_str() {
                        owned_pairs.push((k.clone(), s.to_string()));
                    } else if v.is_number() || v.is_boolean() {
                        owned_pairs.push((k.clone(), v.to_string()));
                    }
                }
            }
            let query_refs: Vec<(&str, String)> = owned_pairs
                .iter()
                .map(|(k, v)| (k.as_str(), v.clone()))
                .collect();
            let cache_key = build_cache_key(&format!("xrpc:{nsid}"), None, &query_refs);
            v271_get_json_cached(host, req_id, SCOPE_XRPC, &cache_key, &path, &query_refs)
        }
        "xrpcProcedure" => {
            let nsid = validate_xrpc_nsid(req_str(params, &["nsid"], "nsid")?)?;
            let path = format!("/xrpc/{nsid}");
            let body = params.get("body").cloned();
            let result = v271_post_json(host, req_id, &path, &[], body)?;
            let _ = cache_clear_scope(host, SCOPE_XRPC);
            Ok(result)
        }
        "xrpcGetTimeline" | "getTimeline" => {
            let mut query: Vec<(&'static str, String)> = Vec::new();
            push_query_opt(&mut query, "algorithm", opt_str(params, &["algorithm"]));
            push_query_u64(&mut query, "limit", opt_u64(params, &["limit"]));
            push_query_opt(&mut query, "cursor", opt_str(params, &["cursor"]));
            let cache_key = build_cache_key("xrpc:getTimeline", None, &query);
            v271_get_json_cached(
                host,
                req_id,
                SCOPE_XRPC,
                &cache_key,
                "/xrpc/app.bsky.feed.getTimeline",
                &query,
            )
        }
        "xrpcGetProfile" => {
            let actor = req_str(params, &["actor", "handle", "did"], "actor")?;
            let query = vec![("actor", actor.to_string())];
            let cache_key = build_cache_key("xrpc:getProfile", None, &query);
            v271_get_json_cached(
                host,
                req_id,
                SCOPE_XRPC,
                &cache_key,
                "/xrpc/app.bsky.actor.getProfile",
                &query,
            )
        }
        "xrpcSearchPosts" | "searchPosts" => {
            let q = req_str(params, &["q", "query"], "q")?;
            let mut query: Vec<(&'static str, String)> = vec![("q", q.to_string())];
            push_query_opt(&mut query, "sort", opt_str(params, &["sort"]));
            push_query_opt(&mut query, "author", opt_str(params, &["author"]));
            push_query_opt(&mut query, "tag", opt_str(params, &["tag"]));
            push_query_u64(&mut query, "limit", opt_u64(params, &["limit"]));
            push_query_opt(&mut query, "cursor", opt_str(params, &["cursor"]));
            let cache_key = build_cache_key("xrpc:searchPosts", None, &query);
            v271_get_json_cached(
                host,
                req_id,
                SCOPE_XRPC,
                &cache_key,
                "/xrpc/app.bsky.feed.searchPosts",
                &query,
            )
        }
        "xrpcCreateRecord" | "createRecord" => {
            let repo = req_str(params, &["repo", "did"], "repo")?;
            let collection = validate_xrpc_nsid(req_str(params, &["collection"], "collection")?)?;
            let record = params.get("record").cloned().ok_or_else(|| {
                HostError::invalid_arguments("Missing required parameter 'record'")
            })?;
            let mut body = Map::new();
            body.insert("repo".to_string(), json!(repo));
            body.insert("collection".to_string(), json!(collection));
            body.insert("record".to_string(), record);
            if let Some(rkey) = opt_str(params, &["rkey"]) {
                body.insert("rkey".to_string(), json!(rkey));
            }
            if let Some(validate) = opt_bool(params, &["validate"]) {
                body.insert("validate".to_string(), json!(validate));
            }
            if let Some(swap) = opt_str(params, &["swapCommit", "swap_commit"]) {
                body.insert("swapCommit".to_string(), json!(swap));
            }
            let result = v271_post_json(
                host,
                req_id,
                "/xrpc/com.atproto.repo.createRecord",
                &[],
                Some(Value::Object(body)),
            )?;
            let _ = cache_clear_scope(host, SCOPE_XRPC);
            Ok(result)
        }
        _ => Err(HostError::unknown_command(&format!("community.{action}"))),
    }
}

// ============================================================================
// 2. Content Hub Public Catalog & Marketplace (`catalog.*`)
// ============================================================================

fn build_catalog_query(params: &Value) -> Vec<(&'static str, String)> {
    let mut query = Vec::new();
    push_query_opt(&mut query, "kind", opt_str(params, &["kind"]));
    push_query_opt(&mut query, "q", opt_str(params, &["q", "query"]));
    push_query_opt(&mut query, "genre", opt_str(params, &["genre"]));
    push_query_opt(&mut query, "sort", opt_str(params, &["sort"]));
    push_query_u64(&mut query, "limit", opt_u64(params, &["limit"]));
    push_query_u64(&mut query, "offset", opt_u64(params, &["offset"]));
    query
}

pub fn handle_catalog(
    host: &FabushiAppHost,
    req_id: &str,
    action: &str,
    params: &Value,
) -> HostResult<Value> {
    match action {
        "search" | "list" => {
            if let Some(category) = opt_str(params, &["category"]) {
                match category.to_ascii_lowercase().as_str() {
                    "books" | "book" => return handle_catalog(host, req_id, "books", params),
                    "music" => return handle_catalog(host, req_id, "music", params),
                    "games" | "game" => return handle_catalog(host, req_id, "games", params),
                    "apps" | "app" | "appstore" | "miniapps" | "mini_apps" => {
                        return handle_catalog(host, req_id, "appstore", params);
                    }
                    "marketplace" => return handle_catalog(host, req_id, "marketplace", params),
                    _ => {}
                }
            }
            let query = build_catalog_query(params);
            let cache_key = build_cache_key("catalog:search", None, &query);
            v271_get_json_cached(
                host,
                req_id,
                SCOPE_CATALOG,
                &cache_key,
                "/api/v1/catalog",
                &query,
            )
        }
        "books" => {
            let query = build_catalog_query(params);
            let cache_key = build_cache_key("catalog:books", None, &query);
            v271_get_json_cached(
                host,
                req_id,
                SCOPE_CATALOG,
                &cache_key,
                "/api/v1/catalog/books",
                &query,
            )
        }
        "music" => {
            let query = build_catalog_query(params);
            let cache_key = build_cache_key("catalog:music", None, &query);
            v271_get_json_cached(
                host,
                req_id,
                SCOPE_CATALOG,
                &cache_key,
                "/api/v1/catalog/music",
                &query,
            )
        }
        "games" => {
            let query = build_catalog_query(params);
            let cache_key = build_cache_key("catalog:games", None, &query);
            v271_get_json_cached(
                host,
                req_id,
                SCOPE_CATALOG,
                &cache_key,
                "/api/v1/catalog/games",
                &query,
            )
        }
        "appstore" | "apps" => {
            let query = build_catalog_query(params);
            let cache_key = build_cache_key("catalog:appstore", None, &query);
            v271_get_json_cached(
                host,
                req_id,
                SCOPE_CATALOG,
                &cache_key,
                "/api/v1/catalog/appstore",
                &query,
            )
        }
        "marketplace" => {
            let mut query = Vec::new();
            push_query_opt(&mut query, "q", opt_str(params, &["q", "query"]));
            push_query_opt(&mut query, "category", opt_str(params, &["filter_category", "section"]));
            push_query_opt(&mut query, "kind", opt_str(params, &["kind"]));
            let cache_key = build_cache_key("catalog:marketplace", None, &query);
            v271_get_json_cached(
                host,
                req_id,
                SCOPE_CATALOG,
                &cache_key,
                "/api/v1/marketplace/catalog",
                &query,
            )
        }
        "detail" | "get" => {
            let id = req_str(params, &["id", "creation_id", "creationId", "item_id", "itemId"], "id")?;
            let seg = encode_path_segment(id)?;
            let path = format!("/api/v1/creations/{seg}");
            let cache_key = format!("catalog:detail:{seg}");
            v271_get_json_cached(host, req_id, SCOPE_CATALOG, &cache_key, &path, &[])
        }
        "recommend" => {
            let mut query = Vec::new();
            push_query_opt(&mut query, "kind", opt_str(params, &["kind", "category"]));
            push_query_opt(&mut query, "q", opt_str(params, &["q", "query"]));
            push_query_opt(&mut query, "genre", opt_str(params, &["genre"]));
            push_query_u64(&mut query, "limit", opt_u64(params, &["limit"]));
            let cache_key = build_cache_key("catalog:recommend", None, &query);
            v271_get_json_cached(
                host,
                req_id,
                SCOPE_CATALOG,
                &cache_key,
                "/api/v1/catalog/recommend",
                &query,
            )
        }
        "myStates" => {
            let mut query = Vec::new();
            push_query_opt(&mut query, "kind", opt_str(params, &["kind", "category"]));
            let cache_key = build_cache_key("catalog:my_states", None, &query);
            v271_get_json_cached(
                host,
                req_id,
                SCOPE_CATALOG,
                &cache_key,
                "/api/v1/catalog/my-states",
                &query,
            )
        }
        "upsertState" => {
            let id = req_str(params, &["id", "creation_id", "creationId", "item_id", "itemId"], "id")?;
            let seg = encode_path_segment(id)?;
            let mut body = Map::new();
            if let Some(v) = opt_bool(params, &["in_library", "inLibrary"]) {
                body.insert("in_library".to_string(), json!(v));
            }
            if let Some(v) = opt_bool(params, &["favorite"]) {
                body.insert("favorite".to_string(), json!(v));
            }
            if let Some(v) = opt_f64(params, &["progress_percent", "progressPercent"]) {
                body.insert("progress_percent".to_string(), json!(v.clamp(0.0, 100.0)));
            }
            if let Some(state_val) = params
                .get("state_json")
                .or_else(|| params.get("stateJson"))
                .cloned()
            {
                body.insert("state_json".to_string(), state_val);
            }
            let path = format!("/api/v1/catalog/{seg}/state");
            let res = v271_put_json(host, req_id, &path, &[], Some(Value::Object(body)))?;
            let _ = cache_clear_scope(host, SCOPE_CATALOG);
            emit_catalog_changed(host, id, "state_updated", &res);
            Ok(res)
        }
        "listReviews" => {
            let id = req_str(params, &["id", "creation_id", "creationId", "item_id", "itemId"], "id")?;
            let seg = encode_path_segment(id)?;
            let mut query = Vec::new();
            push_query_u64(&mut query, "limit", opt_u64(params, &["limit"]));
            push_query_u64(&mut query, "offset", opt_u64(params, &["offset"]));
            let path = format!("/api/v1/catalog/{seg}/reviews");
            let cache_key = build_cache_key(&format!("catalog:reviews:{seg}"), None, &query);
            v271_get_json_cached(host, req_id, SCOPE_CATALOG, &cache_key, &path, &query)
        }
        "createReview" => {
            let id = req_str(params, &["id", "creation_id", "creationId", "item_id", "itemId"], "id")?;
            let rating = opt_u64(params, &["rating"]).ok_or_else(|| {
                HostError::invalid_arguments("Missing required parameter 'rating' (1..=5)")
            })?;
            if !(1..=5).contains(&rating) {
                return Err(HostError::invalid_arguments(
                    "Parameter 'rating' must be between 1 and 5",
                ));
            }
            let body_text = req_str(params, &["body"], "body")?;
            let mut payload = json!({
                "rating": rating,
                "body": body_text,
            });
            if let Some(title) = opt_str(params, &["title"]) {
                payload["title"] = json!(title);
            }
            let seg = encode_path_segment(id)?;
            let path = format!("/api/v1/catalog/{seg}/reviews");
            let res = v271_post_json(host, req_id, &path, &[], Some(payload))?;
            let _ = cache_clear_scope(host, SCOPE_CATALOG);
            emit_catalog_changed(host, id, "review_created", &res);
            Ok(res)
        }
        "submitScore" => {
            let id = req_str(params, &["id", "creation_id", "creationId", "item_id", "itemId"], "id")?;
            let score = opt_i64(params, &["score"]).ok_or_else(|| {
                HostError::invalid_arguments("Missing required parameter 'score'")
            })?;
            let mut payload = json!({ "score": score });
            if let Some(meta) = params.get("metadata").cloned() {
                payload["metadata"] = meta;
            }
            let seg = encode_path_segment(id)?;
            let path = format!("/api/v1/catalog/{seg}/scores");
            let res = v271_post_json(host, req_id, &path, &[], Some(payload))?;
            let _ = cache_clear_scope(host, SCOPE_CATALOG);
            emit_catalog_changed(host, id, "score_submitted", &res);
            Ok(res)
        }
        "leaderboard" => {
            let id = req_str(params, &["id", "creation_id", "creationId", "item_id", "itemId"], "id")?;
            let seg = encode_path_segment(id)?;
            let mut query = Vec::new();
            push_query_u64(&mut query, "limit", opt_u64(params, &["limit"]));
            let path = format!("/api/v1/catalog/{seg}/leaderboard");
            let cache_key = build_cache_key(&format!("catalog:leaderboard:{seg}"), None, &query);
            v271_get_json_cached(host, req_id, SCOPE_CATALOG, &cache_key, &path, &query)
        }
        "marketplaceConnections" => v271_get_json_cached(
            host,
            req_id,
            SCOPE_CATALOG,
            "marketplace:connections",
            "/api/v1/marketplace/connections",
            &[],
        ),
        "marketplaceConnect" => {
            let res = v271_post_json(
                host,
                req_id,
                "/api/v1/marketplace/connections/connect",
                &[],
                Some(params.clone()),
            )?;
            let _ = cache_clear_scope(host, SCOPE_CATALOG);
            let app_id = opt_str(params, &["app_id", "appId"]).unwrap_or("marketplace");
            emit_catalog_changed(host, app_id, "marketplace_connected", &res);
            Ok(res)
        }
        "marketplaceDisconnect" => {
            let app_id = req_str(params, &["app_id", "appId", "id"], "app_id")?;
            let seg = encode_path_segment(app_id)?;
            let path = format!("/api/v1/marketplace/connections/{seg}");
            let res = v271_delete_json(host, req_id, &path, &[], None)?;
            let _ = cache_clear_scope(host, SCOPE_CATALOG);
            emit_catalog_changed(host, app_id, "marketplace_disconnected", &res);
            Ok(res)
        }
        _ => Err(HostError::unknown_command(&format!("catalog.{action}"))),
    }
}

// ============================================================================
// 3. User Cloud Creations & Review Lifecycle (`creations.*`)
// ============================================================================

pub fn handle_creations(
    host: &FabushiAppHost,
    req_id: &str,
    action: &str,
    params: &Value,
) -> HostResult<Value> {
    match action {
        "listMy" | "list" => {
            let mut query = Vec::new();
            push_query_opt(&mut query, "kind", opt_str(params, &["kind"]));
            push_query_opt(&mut query, "status", opt_str(params, &["status"]));
            push_query_opt(&mut query, "q", opt_str(params, &["q", "query"]));
            let cache_key = build_cache_key("creations:my", None, &query);
            v271_get_json_cached(
                host,
                req_id,
                SCOPE_CREATIONS,
                &cache_key,
                "/api/v1/creations/my",
                &query,
            )
        }
        "sync" => {
            let mut query = Vec::new();
            if let Some(rev) = opt_u64(params, &["since_revision", "sinceRevision"]) {
                query.push(("since_revision", rev.to_string()));
            }
            let cache_key = build_cache_key("creations:sync", None, &query);
            v271_get_json_cached(
                host,
                req_id,
                SCOPE_CREATIONS,
                &cache_key,
                "/api/v1/creations/sync",
                &query,
            )
        }
        "reviewQueue" => {
            let mut query = Vec::new();
            push_query_opt(&mut query, "kind", opt_str(params, &["kind"]));
            push_query_opt(&mut query, "status", opt_str(params, &["status"]));
            let cache_key = build_cache_key("creations:review_queue", None, &query);
            v271_get_json_cached(
                host,
                req_id,
                SCOPE_CREATIONS,
                &cache_key,
                "/api/v1/creations/review-queue",
                &query,
            )
        }
        "get" => {
            let id = req_str(params, &["id", "creation_id", "creationId"], "id")?;
            let seg = encode_path_segment(id)?;
            let path = format!("/api/v1/creations/{seg}");
            let cache_key = format!("creations:get:{seg}");
            v271_get_json_cached(host, req_id, SCOPE_CREATIONS, &cache_key, &path, &[])
        }
        "create" => {
            let title = req_str(params, &["title"], "title")?;
            let kind = req_str(params, &["kind"], "kind")?;
            if !matches!(
                kind.to_ascii_lowercase().as_str(),
                "book" | "music" | "game" | "app"
            ) {
                return Err(HostError::invalid_arguments(format!(
                    "Invalid creation kind '{kind}' (expected book|music|game|app)"
                )));
            }
            if title.chars().count() > 120 {
                return Err(HostError::invalid_arguments(
                    "Creation title must be <= 120 characters",
                ));
            }
            let res = v271_post_json(host, req_id, "/api/v1/creations", &[], Some(params.clone()))?;
            let _ = cache_clear_scope(host, SCOPE_CREATIONS);
            let cid = extract_id_or_creation_id(&res, "");
            emit_creation_changed(host, &cid, "created", &res);
            Ok(res)
        }
        "update" => {
            let id = req_str(params, &["id", "creation_id", "creationId"], "id")?;
            let seg = encode_path_segment(id)?;
            let mut body = strip_control_keys(params, &["id", "creation_id", "creationId"]);
            if !body.contains_key("expected_revision") {
                if let Some(rev) = body.remove("expectedRevision") {
                    body.insert("expected_revision".to_string(), rev);
                }
            }
            let path = format!("/api/v1/creations/{seg}");
            let res = v271_put_json(host, req_id, &path, &[], Some(Value::Object(body)))?;
            let _ = cache_clear_scope(host, SCOPE_CREATIONS);
            let cid = extract_id_or_creation_id(&res, id);
            emit_creation_changed(host, &cid, "updated", &res);
            Ok(res)
        }
        "delete" => {
            let id = req_str(params, &["id", "creation_id", "creationId"], "id")?;
            let seg = encode_path_segment(id)?;
            let path = format!("/api/v1/creations/{seg}");
            let res = v271_delete_json(host, req_id, &path, &[], None)?;
            let _ = cache_clear_scope(host, SCOPE_CREATIONS);
            let _ = cache_clear_scope(host, SCOPE_CATALOG);
            let cid = extract_id_or_creation_id(&res, id);
            emit_creation_changed(host, &cid, "deleted", &res);
            emit_catalog_changed(host, &cid, "deleted", &res);
            Ok(res)
        }
        "submitReview" | "publish" => {
            let id = req_str(params, &["id", "creation_id", "creationId"], "id")?;
            let seg = encode_path_segment(id)?;
            let mut body = Map::new();
            if let Some(vis) = opt_str(params, &["visibility"]) {
                body.insert("visibility".to_string(), json!(vis));
            }
            if let Some(notes) = opt_str(params, &["notes"]) {
                body.insert("notes".to_string(), json!(notes));
            }
            let path = format!("/api/v1/creations/{seg}/submit-review");
            let res = v271_post_json(host, req_id, &path, &[], Some(Value::Object(body)))?;
            let _ = cache_clear_scope(host, SCOPE_CREATIONS);
            let cid = extract_id_or_creation_id(&res, id);
            emit_creation_changed(host, &cid, "submitted_for_review", &res);
            Ok(res)
        }
        "withdrawReview" => {
            let id = req_str(params, &["id", "creation_id", "creationId"], "id")?;
            let seg = encode_path_segment(id)?;
            let path = format!("/api/v1/creations/{seg}/withdraw-review");
            let res = v271_post_json(host, req_id, &path, &[], Some(json!({})))?;
            let _ = cache_clear_scope(host, SCOPE_CREATIONS);
            let cid = extract_id_or_creation_id(&res, id);
            emit_creation_changed(host, &cid, "review_withdrawn", &res);
            Ok(res)
        }
        "unpublish" => {
            let id = req_str(params, &["id", "creation_id", "creationId"], "id")?;
            let seg = encode_path_segment(id)?;
            let path = format!("/api/v1/creations/{seg}/unpublish");
            let res = v271_post_json(host, req_id, &path, &[], Some(json!({})))?;
            let _ = cache_clear_scope(host, SCOPE_CREATIONS);
            let _ = cache_clear_scope(host, SCOPE_CATALOG);
            let cid = extract_id_or_creation_id(&res, id);
            emit_creation_changed(host, &cid, "unpublished", &res);
            emit_catalog_changed(host, &cid, "unpublished", &res);
            Ok(res)
        }
        "review" => {
            let id = req_str(params, &["id", "creation_id", "creationId"], "id")?;
            let decision = req_str(params, &["decision"], "decision")?;
            if !matches!(decision.to_ascii_lowercase().as_str(), "approve" | "reject") {
                return Err(HostError::invalid_arguments(format!(
                    "Invalid review decision '{decision}' (expected approve|reject)"
                )));
            }
            let seg = encode_path_segment(id)?;
            let body = strip_control_keys(params, &["id", "creation_id", "creationId"]);
            let path = format!("/api/v1/creations/{seg}/review");
            let res = v271_post_json(host, req_id, &path, &[], Some(Value::Object(body)))?;
            let _ = cache_clear_scope(host, SCOPE_CREATIONS);
            let _ = cache_clear_scope(host, SCOPE_CATALOG);
            let cid = extract_id_or_creation_id(&res, id);
            emit_creation_changed(host, &cid, "reviewed", &res);
            emit_catalog_changed(host, &cid, "reviewed", &res);
            Ok(res)
        }
        "audit" => {
            let id = req_str(params, &["id", "creation_id", "creationId"], "id")?;
            let seg = encode_path_segment(id)?;
            let path = format!("/api/v1/creations/{seg}/audit");
            let cache_key = format!("creations:audit:{seg}");
            v271_get_json_cached(host, req_id, SCOPE_CREATIONS, &cache_key, &path, &[])
        }
        "marketplaceCatalog" => v271_get_json_cached(
            host,
            req_id,
            SCOPE_CATALOG,
            "marketplace:catalog",
            "/api/v1/marketplace/catalog",
            &[],
        ),
        "marketplaceConnections" => v271_get_json_cached(
            host,
            req_id,
            SCOPE_CATALOG,
            "marketplace:connections",
            "/api/v1/marketplace/connections",
            &[],
        ),
        _ => Err(HostError::unknown_command(&format!("creations.{action}"))),
    }
}
