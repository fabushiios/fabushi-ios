//! RPC handlers for the `workflows.*` namespace (v2.7.0 Zero-Token Durable Workflows & 5-Field
//! Cron Scheduler) and v2.7.1 Official Remote MCP `/mcp` Connector Gateway & `mcp.listAudit`
//! extensions.
//!
//! All network calls use `crate::v271_http` (generation-fenced Bearer auth, active proxy policy,
//! cooperative request cancellation, fail-closed path validation, and account-scoped SQLite
//! offline cache in `v271_kv_cache`).

use std::collections::BTreeSet;

use chrono::{Datelike, NaiveDate, TimeZone, Timelike, Utc};
use reqwest::Method;
use serde_json::{json, Map, Value};

use crate::error::{HostError, HostResult};
use crate::events::EVENT_WORKFLOW_RUN_UPDATED;
use crate::host::FabushiAppHost;
use crate::v271_http::{
    authed_http_json_with_headers, cache_clear_scope, cache_read_json, cache_write_json,
    encode_path_segment, require_bearer_token, v271_delete_json, v271_get_json,
    v271_get_json_cached, v271_post_json, v271_put_json,
};

const WORKFLOWS_CACHE_SCOPE: &str = "workflows";
const CRON_CACHE_SCOPE: &str = "workflows_cron";
const MCP_V271_CACHE_SCOPE: &str = "mcp_v271";
const MCP_PROTOCOL_VERSION: &str = "2025-11-25";
const MINUTE_MS: i64 = 60_000;
const MIN_INTERVAL_MS: i64 = 10;
const MAX_LOCAL_SEARCH_YEARS: i32 = 8;

// ============================================================================
// Parameter Extraction & Event Helpers
// ============================================================================

fn req_non_empty_str<'a>(params: &'a Value, keys: &[&str], label: &str) -> HostResult<&'a str> {
    for key in keys {
        if let Some(raw) = params.get(*key).and_then(Value::as_str) {
            let trimmed = raw.trim();
            if !trimmed.is_empty() {
                return Ok(trimmed);
            }
        }
    }
    Err(HostError::invalid_arguments(format!(
        "Missing required non-empty string field '{label}'"
    )))
}

fn opt_non_empty_str<'a>(params: &'a Value, keys: &[&str]) -> Option<&'a str> {
    for key in keys {
        if let Some(raw) = params.get(*key).and_then(Value::as_str) {
            let trimmed = raw.trim();
            if !trimmed.is_empty() {
                return Some(trimmed);
            }
        }
    }
    None
}

fn emit_workflow_run_updated(
    host: &FabushiAppHost,
    fallback_workflow_id: Option<&str>,
    fallback_run_id: Option<&str>,
    response: &Value,
) {
    let run_id = response
        .get("run_id")
        .or_else(|| response.get("id"))
        .and_then(Value::as_str)
        .or(fallback_run_id)
        .unwrap_or("")
        .to_string();
    let workflow_id = response
        .get("workflow_id")
        .or_else(|| response.get("job_id"))
        .and_then(Value::as_str)
        .or(fallback_workflow_id)
        .unwrap_or("")
        .to_string();
    let status = response
        .get("status")
        .and_then(Value::as_str)
        .unwrap_or("running")
        .to_string();

    let mut payload = match response {
        Value::Object(map) => map.clone(),
        _ => Map::new(),
    };
    payload.insert("run_id".to_string(), Value::String(run_id));
    payload.insert("workflow_id".to_string(), Value::String(workflow_id));
    payload.insert("status".to_string(), Value::String(status));
    host.emit_event(EVENT_WORKFLOW_RUN_UPDATED, Value::Object(payload));
}

fn is_retryable_transport_error(err: &HostError) -> bool {
    err.retryable
        && matches!(
            err.code.as_str(),
            "network_error" | "timeout" | "proxy_error"
        )
}

// ============================================================================
// Pure-Rust 5-Field Cron Validator & Offline UTC Schedule Previewer
// ============================================================================

#[derive(Debug, Clone, PartialEq, Eq)]
struct CompiledFiveFieldCron {
    minutes: BTreeSet<u32>,
    hours: BTreeSet<u32>,
    days_of_month: BTreeSet<u32>,
    months: BTreeSet<u32>,
    days_of_week: BTreeSet<u32>,
    dom_restricted: bool,
    dow_restricted: bool,
    inline_tz: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
enum ParsedScheduleExpression {
    Calendar(CompiledFiveFieldCron),
    EveryMs(i64),
}

fn validate_timezone_syntax(tz: &str) -> HostResult<String> {
    let trimmed = tz.trim();
    if trimmed.is_empty() {
        return Ok("UTC".to_string());
    }
    if trimmed.eq_ignore_ascii_case("utc") || trimmed.eq_ignore_ascii_case("gmt") {
        return Ok("UTC".to_string());
    }
    if trimmed.len() > 64
        || trimmed.starts_with('/')
        || trimmed.ends_with('/')
        || trimmed.contains("..")
        || !trimmed.bytes().all(|b| {
            b.is_ascii_alphanumeric() || matches!(b, b'/' | b'_' | b'-' | b'+')
        })
    {
        return Err(HostError::invalid_arguments(format!(
            "Invalid IANA timezone '{trimmed}' (expected e.g. 'UTC', 'Asia/Shanghai', or 'America/New_York')"
        )));
    }
    if !trimmed.contains('/') {
        return Err(HostError::invalid_arguments(format!(
            "Invalid IANA timezone '{trimmed}' (expected 'UTC' or 'Area/Location')"
        )));
    }
    Ok(trimmed.to_string())
}

fn split_inline_tz(expr: &str) -> HostResult<(&str, Option<String>)> {
    let trimmed = expr.trim();
    if let Some(rest) = trimmed
        .strip_prefix("CRON_TZ=")
        .or_else(|| trimmed.strip_prefix("TZ="))
    {
        let mut parts = rest.splitn(2, char::is_whitespace);
        let tz_raw = parts.next().unwrap_or("").trim();
        let body = parts.next().unwrap_or("").trim();
        if tz_raw.is_empty() || body.is_empty() {
            return Err(HostError::invalid_arguments(format!(
                "Invalid inline timezone cron expression '{expr}'"
            )));
        }
        let tz = validate_timezone_syntax(tz_raw)?;
        return Ok((body, Some(tz)));
    }
    Ok((trimmed, None))
}

fn parse_every_interval_ms(raw: &str) -> Option<i64> {
    let trimmed = raw.trim();
    let rest = trimmed
        .strip_prefix("@every")
        .or_else(|| trimmed.strip_prefix("@EVERY"))?;
    if !rest.starts_with(char::is_whitespace) {
        return None;
    }
    let body = rest.trim();
    if body.is_empty() {
        return None;
    }
    let bytes = body.as_bytes();
    let mut i = 0usize;
    let mut total_ms: i64 = 0;
    let mut parsed_any = false;

    while i < bytes.len() {
        let num_start = i;
        while i < bytes.len() && bytes[i].is_ascii_digit() {
            i += 1;
        }
        if i == num_start {
            return None;
        }
        let amount: i64 = body[num_start..i].parse().ok()?;
        let unit_start = i;
        while i < bytes.len() && bytes[i].is_ascii_alphabetic() {
            i += 1;
        }
        let unit = &body[unit_start..i];
        let mult: i64 = match unit.to_ascii_lowercase().as_str() {
            "ms" => 1,
            "s" | "sec" | "secs" => 1_000,
            "m" | "min" | "mins" => 60_000,
            "h" | "hr" | "hrs" => 3_600_000,
            "d" | "day" | "days" => 86_400_000,
            _ => return None,
        };
        let part = amount.checked_mul(mult)?;
        total_ms = total_ms.checked_add(part)?;
        parsed_any = true;
    }
    if !parsed_any || total_ms < MIN_INTERVAL_MS {
        return None;
    }
    Some(total_ms)
}

fn expand_cron_macro(body: &str) -> &str {
    match body.trim().to_ascii_lowercase().as_str() {
        "@yearly" | "@annually" => "0 0 1 1 *",
        "@monthly" => "0 0 1 * *",
        "@weekly" => "0 0 * * 0",
        "@daily" | "@midnight" => "0 0 * * *",
        "@hourly" => "0 * * * *",
        _ => body.trim(),
    }
}

fn parse_cron_atom(token: &str, min: u32, max: u32, is_month: bool, is_dow: bool) -> HostResult<u32> {
    let trimmed = token.trim();
    if trimmed.is_empty() {
        return Err(HostError::invalid_arguments("Empty cron field token"));
    }
    let val = if is_month {
        match trimmed.to_ascii_uppercase().as_str() {
            "JAN" => 1,
            "FEB" => 2,
            "MAR" => 3,
            "APR" => 4,
            "MAY" => 5,
            "JUN" => 6,
            "JUL" => 7,
            "AUG" => 8,
            "SEP" => 9,
            "OCT" => 10,
            "NOV" => 11,
            "DEC" => 12,
            _ => trimmed.parse::<u32>().map_err(|_| {
                HostError::invalid_arguments(format!("Invalid cron month token '{trimmed}'"))
            })?,
        }
    } else if is_dow {
        match trimmed.to_ascii_uppercase().as_str() {
            "SUN" => 0,
            "MON" => 1,
            "TUE" => 2,
            "WED" => 3,
            "THU" => 4,
            "FRI" => 5,
            "SAT" => 6,
            _ => trimmed.parse::<u32>().map_err(|_| {
                HostError::invalid_arguments(format!("Invalid cron weekday token '{trimmed}'"))
            })?,
        }
    } else {
        trimmed.parse::<u32>().map_err(|_| {
            HostError::invalid_arguments(format!("Invalid cron integer token '{trimmed}'"))
        })?
    };

    if val < min || val > max {
        return Err(HostError::invalid_arguments(format!(
            "Cron value {val} out of allowed range {min}..={max}"
        )));
    }
    Ok(val)
}

fn parse_cron_field(
    raw: &str,
    min: u32,
    max: u32,
    is_month: bool,
    is_dow: bool,
) -> HostResult<BTreeSet<u32>> {
    let field = raw.trim();
    if field.is_empty() {
        return Err(HostError::invalid_arguments("Cron field cannot be empty"));
    }
    let mut set = BTreeSet::new();
    for item in field.split(',') {
        let part = item.trim();
        if part.is_empty() {
            return Err(HostError::invalid_arguments(format!(
                "Malformed comma list in cron field '{field}'"
            )));
        }
        let (range_part, step) = if let Some((lhs, rhs)) = part.split_once('/') {
            let parsed_step = rhs.trim().parse::<u32>().map_err(|_| {
                HostError::invalid_arguments(format!("Invalid cron step '{rhs}' in '{field}'"))
            })?;
            if parsed_step == 0 {
                return Err(HostError::invalid_arguments(format!(
                    "Cron step must be >= 1 in '{field}'"
                )));
            }
            (lhs.trim(), Some(parsed_step))
        } else {
            (part, None)
        };

        let (start, end) = if range_part == "*" {
            (min, max)
        } else if let Some((a_raw, b_raw)) = range_part.split_once('-') {
            let a = parse_cron_atom(a_raw, min, max, is_month, is_dow)?;
            let b = parse_cron_atom(b_raw, min, max, is_month, is_dow)?;
            if a > b {
                return Err(HostError::invalid_arguments(format!(
                    "Cron range start {a} exceeds end {b} in '{field}'"
                )));
            }
            (a, b)
        } else {
            let single = parse_cron_atom(range_part, min, max, is_month, is_dow)?;
            if step.is_some() {
                (single, max)
            } else {
                (single, single)
            }
        };

        let inc = step.unwrap_or(1);
        let mut cur = start;
        while cur <= end {
            set.insert(cur);
            match cur.checked_add(inc) {
                Some(next) => cur = next,
                None => break,
            }
        }
    }

    if set.is_empty() {
        return Err(HostError::invalid_arguments(format!(
            "Cron field '{field}' matched zero values"
        )));
    }
    Ok(set)
}

fn parse_and_validate_cron(expression: &str) -> HostResult<ParsedScheduleExpression> {
    let trimmed = expression.trim();
    if trimmed.is_empty() {
        return Err(HostError::invalid_arguments(
            "Cron expression cannot be empty",
        ));
    }
    let (body, inline_tz) = split_inline_tz(trimmed)?;
    if let Some(every_ms) = parse_every_interval_ms(body) {
        return Ok(ParsedScheduleExpression::EveryMs(every_ms));
    }
    let expanded = expand_cron_macro(body);
    let fields: Vec<&str> = expanded.split_whitespace().collect();
    if fields.len() != 5 {
        return Err(HostError::invalid_arguments(format!(
            "Cron expression '{expression}' must have exactly 5 fields (`min hour dom month dow`), a macro (`@monthly`/`@daily`/`@hourly`/`@weekly`), or `@every <dur>`"
        )));
    }

    let minutes = parse_cron_field(fields[0], 0, 59, false, false)?;
    let hours = parse_cron_field(fields[1], 0, 23, false, false)?;
    let days_of_month = parse_cron_field(fields[2], 1, 31, false, false)?;
    let months = parse_cron_field(fields[3], 1, 12, true, false)?;
    let raw_dow = parse_cron_field(fields[4], 0, 7, false, true)?;
    let days_of_week: BTreeSet<u32> = raw_dow
        .into_iter()
        .map(|d| if d == 7 { 0 } else { d })
        .collect();

    Ok(ParsedScheduleExpression::Calendar(CompiledFiveFieldCron {
        minutes,
        hours,
        days_of_month,
        months,
        days_of_week,
        dom_restricted: fields[2] != "*",
        dow_restricted: fields[4] != "*",
        inline_tz,
    }))
}

fn days_in_month(year: i32, month: u32) -> u32 {
    let next_year = if month == 12 { year + 1 } else { year };
    let next_month = if month == 12 { 1 } else { month + 1 };
    let start = NaiveDate::from_ymd_opt(year, month, 1);
    let end = NaiveDate::from_ymd_opt(next_year, next_month, 1);
    match (start, end) {
        (Some(s), Some(e)) => (e - s).num_days().max(1) as u32,
        _ => 31,
    }
}

fn next_calendar_fire_utc_ms(cron: &CompiledFiveFieldCron, after_ms: i64) -> Option<i64> {
    let start_ms = (after_ms.div_euclid(MINUTE_MS) + 1).saturating_mul(MINUTE_MS);
    let start_dt = Utc.timestamp_millis_opt(start_ms).single()?;
    let max_year = start_dt.year().saturating_add(MAX_LOCAL_SEARCH_YEARS);

    let mut year = start_dt.year();
    let mut month = start_dt.month();
    let mut day = start_dt.day();
    let mut hour = start_dt.hour();
    let mut minute = start_dt.minute();

    while year <= max_year {
        if !cron.months.contains(&month) {
            let next_month = if month < 12 {
                cron.months.range((month + 1)..=12).next().copied()
            } else {
                None
            };
            if let Some(next_m) = next_month {
                month = next_m;
            } else {
                year += 1;
                month = *cron.months.first()?;
            }
            day = 1;
            hour = 0;
            minute = 0;
            continue;
        }

        let max_dom = days_in_month(year, month);
        if day > max_dom {
            if month == 12 {
                year += 1;
                month = 1;
            } else {
                month += 1;
            }
            day = 1;
            hour = 0;
            minute = 0;
            continue;
        }

        let Some(date) = NaiveDate::from_ymd_opt(year, month, day) else {
            day += 1;
            hour = 0;
            minute = 0;
            continue;
        };
        let dow = date.weekday().num_days_from_sunday();
        let dom_match = cron.days_of_month.contains(&day);
        let dow_match = cron.days_of_week.contains(&dow);
        let day_ok = if cron.dom_restricted && cron.dow_restricted {
            dom_match || dow_match
        } else {
            dom_match && dow_match
        };
        if !day_ok {
            day += 1;
            hour = 0;
            minute = 0;
            continue;
        }

        if !cron.hours.contains(&hour) {
            let next_hour = if hour < 23 {
                cron.hours.range((hour + 1)..=23).next().copied()
            } else {
                None
            };
            if let Some(next_h) = next_hour {
                hour = next_h;
                minute = 0;
            } else {
                day += 1;
                hour = 0;
                minute = 0;
            }
            continue;
        }

        if !cron.minutes.contains(&minute) {
            let next_minute = if minute < 59 {
                cron.minutes.range((minute + 1)..=59).next().copied()
            } else {
                None
            };
            if let Some(next_min) = next_minute {
                minute = next_min;
            } else {
                let next_hour = if hour < 23 {
                    cron.hours.range((hour + 1)..=23).next().copied()
                } else {
                    None
                };
                if let Some(next_h) = next_hour {
                    hour = next_h;
                    minute = *cron.minutes.first()?;
                } else {
                    day += 1;
                    hour = 0;
                    minute = 0;
                }
            }
            continue;
        }

        let ndt = date.and_hms_opt(hour, minute, 0)?;
        return Some(Utc.from_utc_datetime(&ndt).timestamp_millis());
    }
    None
}

fn compute_local_schedule_preview(
    parsed: &ParsedScheduleExpression,
    expression: &str,
    requested_tz: Option<&str>,
    count: usize,
) -> HostResult<Value> {
    let now_ms = Utc::now().timestamp_millis();
    let tz_label = requested_tz
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .map(ToString::to_string)
        .or_else(|| match parsed {
            ParsedScheduleExpression::Calendar(c) => c.inline_tz.clone(),
            ParsedScheduleExpression::EveryMs(_) => None,
        })
        .unwrap_or_else(|| "UTC".to_string());

    let mut runs = Vec::with_capacity(count);
    match parsed {
        ParsedScheduleExpression::EveryMs(step_ms) => {
            let mut cursor = now_ms;
            for _ in 0..count {
                cursor = cursor.saturating_add(*step_ms);
                let dt = Utc
                    .timestamp_millis_opt(cursor)
                    .single()
                    .ok_or_else(|| HostError::internal("Timestamp overflow computing schedule preview"))?;
                runs.push(json!({
                    "timestamp_ms": cursor,
                    "rfc3339": dt.to_rfc3339(),
                    "timezone": "UTC",
                }));
            }
        }
        ParsedScheduleExpression::Calendar(compiled) => {
            let mut cursor = now_ms;
            for _ in 0..count {
                let Some(next_ms) = next_calendar_fire_utc_ms(compiled, cursor) else {
                    break;
                };
                let dt = Utc
                    .timestamp_millis_opt(next_ms)
                    .single()
                    .ok_or_else(|| HostError::internal("Timestamp overflow computing schedule preview"))?;
                runs.push(json!({
                    "timestamp_ms": next_ms,
                    "rfc3339": dt.to_rfc3339(),
                    "timezone": "UTC",
                }));
                cursor = next_ms;
            }
        }
    }

    Ok(json!({
        "schedule": {
            "kind": "cron",
            "expression": expression.trim(),
            "timezone": tz_label,
        },
        "count": runs.len(),
        "runs": runs,
        "local_fallback": true,
    }))
}

fn extract_cron_expression_from_params(params: &Value) -> Option<&str> {
    if let Some(sched) = params.get("schedule") {
        if let Some(s) = sched.as_str().map(str::trim).filter(|s| !s.is_empty()) {
            return Some(s);
        }
        if let Some(obj) = sched.as_object() {
            if let Some(s) = obj
                .get("expression")
                .or_else(|| obj.get("cron"))
                .and_then(Value::as_str)
                .map(str::trim)
                .filter(|s| !s.is_empty())
            {
                return Some(s);
            }
        }
    }
    opt_non_empty_str(params, &["schedule_cron", "cron", "expression"])
}

fn extract_timezone_from_params(params: &Value) -> Option<&str> {
    if let Some(obj) = params.get("schedule").and_then(Value::as_object) {
        if let Some(s) = obj
            .get("timezone")
            .or_else(|| obj.get("tz"))
            .and_then(Value::as_str)
            .map(str::trim)
            .filter(|s| !s.is_empty())
        {
            return Some(s);
        }
    }
    opt_non_empty_str(params, &["timezone", "tz"])
}

fn validate_optional_schedule_params(params: &Value) -> HostResult<()> {
    if let Some(tz) = extract_timezone_from_params(params) {
        validate_timezone_syntax(tz)?;
    }
    if let Some(expr) = extract_cron_expression_from_params(params) {
        parse_and_validate_cron(expr)?;
    }
    Ok(())
}

// ============================================================================
// Resume Decision Normalization (`approve|reject|takeover_completed|event_received|sleep_elapsed`)
// ============================================================================

fn normalize_resume_decision_body(params: &Value) -> HostResult<Value> {
    let raw_action = opt_non_empty_str(params, &["action", "decision"]).ok_or_else(|| {
        HostError::invalid_arguments(
            "Missing required resume 'action' (expected approve|reject|takeover_completed|event_received|sleep_elapsed)",
        )
    })?;

    let canonical = match raw_action.to_ascii_lowercase().as_str() {
        "approve" | "approved" => "approve",
        "reject" | "rejected" | "deny" | "denied" => "reject",
        "takeover_completed" | "takeover" | "resume" | "continue" => "takeover_completed",
        "event_received" | "event" => "event_received",
        "sleep_elapsed" | "sleep" => "sleep_elapsed",
        other => {
            return Err(HostError::invalid_arguments(format!(
                "Unsupported workflow resume action '{other}' (expected approve|reject|takeover_completed|event_received|sleep_elapsed)"
            )));
        }
    };

    let mut body = Map::new();
    body.insert("action".to_string(), Value::String(canonical.to_string()));
    if let Some(payload) = params.get("payload") {
        if !payload.is_null() {
            body.insert("payload".to_string(), payload.clone());
        }
    }
    if let Some(reason) = opt_non_empty_str(params, &["reason", "note"]) {
        body.insert("reason".to_string(), Value::String(reason.to_string()));
    }
    if let Some(step_idx) = params.get("resume_step_index").and_then(Value::as_u64) {
        body.insert("resume_step_index".to_string(), json!(step_idx));
    }
    Ok(Value::Object(body))
}

// ============================================================================
// Public `workflows.*` RPC Namespace Handler
// ============================================================================

pub fn handle_workflows(
    host: &FabushiAppHost,
    req_id: &str,
    action: &str,
    params: &Value,
) -> HostResult<Value> {
    match action {
        // --- Durable Workflow Catalog CRUD ---
        "list" => {
            let mut query: Vec<(&str, String)> = Vec::new();
            if let Some(bot_id) = opt_non_empty_str(params, &["bot_id", "owner_bot_id"]) {
                query.push(("bot_id", bot_id.to_string()));
            } else if let Some(bot_num) = params.get("bot_id").and_then(Value::as_u64) {
                query.push(("bot_id", bot_num.to_string()));
            }
            if let Some(enabled_only) = params.get("enabled_only").and_then(Value::as_bool) {
                query.push(("enabled_only", enabled_only.to_string()));
            }
            let cache_key = format!(
                "list:{}:{}",
                query
                    .iter()
                    .find(|(k, _)| *k == "bot_id")
                    .map(|(_, v)| v.as_str())
                    .unwrap_or("*"),
                query
                    .iter()
                    .find(|(k, _)| *k == "enabled_only")
                    .map(|(_, v)| v.as_str())
                    .unwrap_or("false")
            );
            v271_get_json_cached(
                host,
                req_id,
                WORKFLOWS_CACHE_SCOPE,
                &cache_key,
                "/api/v1/fabushi/workflows",
                &query,
            )
        }
        "get" => {
            let workflow_id = req_non_empty_str(params, &["workflow_id", "id"], "workflow_id")?;
            let encoded_id = encode_path_segment(workflow_id)?;
            let path = format!("/api/v1/fabushi/workflows/{encoded_id}");
            v271_get_json_cached(
                host,
                req_id,
                WORKFLOWS_CACHE_SCOPE,
                &format!("get:{workflow_id}"),
                &path,
                &[],
            )
        }
        "create" => {
            require_bearer_token(host)?;
            validate_optional_schedule_params(params)?;
            let body = if params.is_object() {
                params.clone()
            } else {
                return Err(HostError::invalid_arguments(
                    "workflows.create params must be a JSON object",
                ));
            };
            let res = v271_post_json(host, req_id, "/api/v1/fabushi/workflows", &[], Some(body))?;
            let _ = cache_clear_scope(host, WORKFLOWS_CACHE_SCOPE);
            let _ = cache_clear_scope(host, CRON_CACHE_SCOPE);
            Ok(res)
        }
        "update" => {
            require_bearer_token(host)?;
            let workflow_id = req_non_empty_str(params, &["workflow_id", "id"], "workflow_id")?;
            let patch = params.get("patch").unwrap_or(params);
            validate_optional_schedule_params(patch)?;
            let encoded_id = encode_path_segment(workflow_id)?;
            let path = format!("/api/v1/fabushi/workflows/{encoded_id}");
            let res = v271_put_json(host, req_id, &path, &[], Some(patch.clone()))?;
            let _ = cache_clear_scope(host, WORKFLOWS_CACHE_SCOPE);
            let _ = cache_clear_scope(host, CRON_CACHE_SCOPE);
            Ok(res)
        }
        "delete" => {
            require_bearer_token(host)?;
            let workflow_id = req_non_empty_str(params, &["workflow_id", "id"], "workflow_id")?;
            let encoded_id = encode_path_segment(workflow_id)?;
            let path = format!("/api/v1/fabushi/workflows/{encoded_id}");
            let res = v271_delete_json(host, req_id, &path, &[], None)?;
            let _ = cache_clear_scope(host, WORKFLOWS_CACHE_SCOPE);
            let _ = cache_clear_scope(host, CRON_CACHE_SCOPE);
            Ok(res)
        }
        "pause" => {
            require_bearer_token(host)?;
            let workflow_id = req_non_empty_str(params, &["workflow_id", "id"], "workflow_id")?;
            let encoded_id = encode_path_segment(workflow_id)?;
            let path = format!("/api/v1/fabushi/workflows/{encoded_id}/pause");
            let res = v271_post_json(host, req_id, &path, &[], None)?;
            let _ = cache_clear_scope(host, WORKFLOWS_CACHE_SCOPE);
            let _ = cache_clear_scope(host, CRON_CACHE_SCOPE);
            Ok(res)
        }
        "resumeSchedule" | "resume" => {
            require_bearer_token(host)?;
            let workflow_id = req_non_empty_str(params, &["workflow_id", "id"], "workflow_id")?;
            let encoded_id = encode_path_segment(workflow_id)?;
            let path = format!("/api/v1/fabushi/workflows/{encoded_id}/resume");
            let res = v271_post_json(host, req_id, &path, &[], None)?;
            let _ = cache_clear_scope(host, WORKFLOWS_CACHE_SCOPE);
            let _ = cache_clear_scope(host, CRON_CACHE_SCOPE);
            Ok(res)
        }

        // --- Durable Execution, Runs & HumanCheckpoint Resume ---
        "run" => {
            require_bearer_token(host)?;
            let workflow_id = req_non_empty_str(params, &["workflow_id", "id"], "workflow_id")?;
            let encoded_id = encode_path_segment(workflow_id)?;
            let path = format!("/api/v1/fabushi/workflows/{encoded_id}/run");
            let mut body = Map::new();
            if let Some(dry_run) = params.get("dry_run").and_then(Value::as_bool) {
                body.insert("dry_run".to_string(), Value::Bool(dry_run));
            }
            if let Some(inputs) = params.get("inputs") {
                if !inputs.is_null() {
                    body.insert("inputs".to_string(), inputs.clone());
                }
            }
            if let Some(strict) = params.get("strict_zero_token").and_then(Value::as_bool) {
                body.insert("strict_zero_token".to_string(), Value::Bool(strict));
            }
            let surface = opt_non_empty_str(params, &["surface"]).unwrap_or("mobile");
            body.insert("surface".to_string(), Value::String(surface.to_string()));

            let res = v271_post_json(host, req_id, &path, &[], Some(Value::Object(body)))?;
            let _ = cache_clear_scope(host, WORKFLOWS_CACHE_SCOPE);
            emit_workflow_run_updated(host, Some(workflow_id), None, &res);
            Ok(res)
        }
        "listRuns" => {
            let workflow_id = req_non_empty_str(params, &["workflow_id", "id"], "workflow_id")?;
            let encoded_id = encode_path_segment(workflow_id)?;
            let limit = params
                .get("limit")
                .and_then(Value::as_u64)
                .unwrap_or(20)
                .clamp(1, 200);
            let path = format!("/api/v1/fabushi/workflows/{encoded_id}/runs");
            let query = [("limit", limit.to_string())];
            v271_get_json_cached(
                host,
                req_id,
                WORKFLOWS_CACHE_SCOPE,
                &format!("runs:{workflow_id}:{limit}"),
                &path,
                &query,
            )
        }
        "getRun" => {
            let run_id = req_non_empty_str(params, &["run_id", "id"], "run_id")?;
            let encoded_id = encode_path_segment(run_id)?;
            let path = format!("/api/v1/fabushi/workflows/runs/{encoded_id}");
            v271_get_json_cached(
                host,
                req_id,
                WORKFLOWS_CACHE_SCOPE,
                &format!("run:{run_id}"),
                &path,
                &[],
            )
        }
        "resumeRun" => {
            require_bearer_token(host)?;
            let run_id = req_non_empty_str(params, &["run_id", "id"], "run_id")?;
            let encoded_id = encode_path_segment(run_id)?;
            let body = normalize_resume_decision_body(params)?;
            let path = format!("/api/v1/fabushi/workflows/runs/{encoded_id}/resume");
            let res = v271_post_json(host, req_id, &path, &[], Some(body))?;
            let _ = cache_clear_scope(host, WORKFLOWS_CACHE_SCOPE);
            emit_workflow_run_updated(
                host,
                opt_non_empty_str(params, &["workflow_id"]),
                Some(run_id),
                &res,
            );
            Ok(res)
        }
        "cancelRun" => {
            require_bearer_token(host)?;
            let run_id = req_non_empty_str(params, &["run_id", "id"], "run_id")?;
            let encoded_id = encode_path_segment(run_id)?;
            let reason = opt_non_empty_str(params, &["reason"]).unwrap_or("cancelled_by_user");
            let cancel_path = format!("/api/v1/fabushi/workflows/runs/{encoded_id}/cancel");
            let res = match v271_post_json(
                host,
                req_id,
                &cancel_path,
                &[],
                Some(json!({ "reason": reason })),
            ) {
                Ok(val) => val,
                Err(err) if err.code == "not_found" => {
                    // Canonical upstream v2.7.1 cancels paused runs via `/runs/{run_id}/resume`
                    // with `action: "reject"`.
                    let resume_path = format!("/api/v1/fabushi/workflows/runs/{encoded_id}/resume");
                    v271_post_json(
                        host,
                        req_id,
                        &resume_path,
                        &[],
                        Some(json!({
                            "action": "reject",
                            "reason": reason,
                        })),
                    )?
                }
                Err(err) => return Err(err),
            };
            let _ = cache_clear_scope(host, WORKFLOWS_CACHE_SCOPE);
            emit_workflow_run_updated(
                host,
                opt_non_empty_str(params, &["workflow_id"]),
                Some(run_id),
                &res,
            );
            Ok(res)
        }

        // --- Validation & 5-Field Cron Schedule Preview ---
        "validate" => {
            validate_optional_schedule_params(params)?;
            let body = if params.is_object() {
                params.clone()
            } else {
                return Err(HostError::invalid_arguments(
                    "workflows.validate params must be a JSON object",
                ));
            };
            v271_post_json(host, req_id, "/api/v1/fabushi/workflows/validate", &[], Some(body))
        }
        "previewSchedule" => {
            let count = params
                .get("count")
                .and_then(Value::as_u64)
                .map(|n| n as usize)
                .unwrap_or(5)
                .clamp(1, 50);
            let tz = extract_timezone_from_params(params);
            if let Some(tz_str) = tz {
                validate_timezone_syntax(tz_str)?;
            }
            let local_parsed = if let Some(expr) = extract_cron_expression_from_params(params) {
                Some((expr.to_string(), parse_and_validate_cron(expr)?))
            } else if params.get("interval_secs").is_some()
                || params.get("interval_ms").is_some()
                || params.get("run_at_ms").is_some()
                || params.get("schedule").and_then(Value::as_object).is_some()
            {
                None
            } else {
                return Err(HostError::invalid_arguments(
                    "Missing required 'expression', 'cron', or 'schedule' for workflows.previewSchedule",
                ));
            };

            let mut body = match params {
                Value::Object(map) => map.clone(),
                _ => Map::new(),
            };
            body.insert("count".to_string(), json!(count));
            match v271_post_json(
                host,
                req_id,
                "/api/v1/fabushi/schedules/preview",
                &[],
                Some(Value::Object(body)),
            ) {
                Ok(val) => Ok(val),
                Err(err) if is_retryable_transport_error(&err) => {
                    if let Some((expr, parsed)) = local_parsed {
                        compute_local_schedule_preview(&parsed, &expr, tz, count)
                    } else {
                        Err(err)
                    }
                }
                Err(err) => Err(err),
            }
        }

        // --- Unified Cron Scheduler (`/api/v1/fabushi/cron*`) ---
        "listCron" | "cronList" => {
            let mut query: Vec<(&str, String)> = Vec::new();
            if let Some(bot_id) = opt_non_empty_str(params, &["bot_id"]) {
                query.push(("bot_id", bot_id.to_string()));
            } else if let Some(bot_num) = params.get("bot_id").and_then(Value::as_u64) {
                query.push(("bot_id", bot_num.to_string()));
            }
            let cache_key = format!(
                "cron_list:{}",
                query.first().map(|(_, v)| v.as_str()).unwrap_or("*")
            );
            v271_get_json_cached(
                host,
                req_id,
                CRON_CACHE_SCOPE,
                &cache_key,
                "/api/v1/fabushi/cron",
                &query,
            )
        }
        "createCron" | "cronCreate" => {
            require_bearer_token(host)?;
            validate_optional_schedule_params(params)?;
            let body = if params.is_object() {
                params.clone()
            } else {
                return Err(HostError::invalid_arguments(
                    "workflows.createCron params must be a JSON object",
                ));
            };
            let res = v271_post_json(host, req_id, "/api/v1/fabushi/cron", &[], Some(body))?;
            let _ = cache_clear_scope(host, CRON_CACHE_SCOPE);
            let _ = cache_clear_scope(host, WORKFLOWS_CACHE_SCOPE);
            Ok(res)
        }
        "updateCron" | "cronUpdate" => {
            require_bearer_token(host)?;
            let job_id = req_non_empty_str(params, &["job_id", "id", "workflow_id"], "job_id")?;
            let patch = params.get("patch").unwrap_or(params);
            validate_optional_schedule_params(patch)?;
            let encoded_id = encode_path_segment(job_id)?;
            let path = format!("/api/v1/fabushi/cron/{encoded_id}");
            let res = v271_put_json(host, req_id, &path, &[], Some(patch.clone()))?;
            let _ = cache_clear_scope(host, CRON_CACHE_SCOPE);
            let _ = cache_clear_scope(host, WORKFLOWS_CACHE_SCOPE);
            Ok(res)
        }
        "toggleCron" | "cronToggle" => {
            require_bearer_token(host)?;
            let job_id = req_non_empty_str(params, &["job_id", "id", "workflow_id"], "job_id")?;
            let enabled = params
                .get("enabled")
                .and_then(Value::as_bool)
                .ok_or_else(|| {
                    HostError::invalid_arguments("workflows.toggleCron requires boolean 'enabled'")
                })?;
            let encoded_id = encode_path_segment(job_id)?;
            let path = format!("/api/v1/fabushi/cron/{encoded_id}");
            let res = v271_put_json(host, req_id, &path, &[], Some(json!({ "enabled": enabled })))?;
            let _ = cache_clear_scope(host, CRON_CACHE_SCOPE);
            let _ = cache_clear_scope(host, WORKFLOWS_CACHE_SCOPE);
            Ok(res)
        }
        "deleteCron" | "cronDelete" => {
            require_bearer_token(host)?;
            let job_id = req_non_empty_str(params, &["job_id", "id", "workflow_id"], "job_id")?;
            let encoded_id = encode_path_segment(job_id)?;
            let path = format!("/api/v1/fabushi/cron/{encoded_id}");
            let res = v271_delete_json(host, req_id, &path, &[], None)?;
            let _ = cache_clear_scope(host, CRON_CACHE_SCOPE);
            let _ = cache_clear_scope(host, WORKFLOWS_CACHE_SCOPE);
            Ok(res)
        }
        "runCron" | "cronRun" => {
            require_bearer_token(host)?;
            let job_id = req_non_empty_str(params, &["job_id", "id", "workflow_id"], "job_id")?;
            let encoded_id = encode_path_segment(job_id)?;
            let path = format!("/api/v1/fabushi/cron/{encoded_id}/run");
            let body = params.get("inputs").map(|i| json!({ "inputs": i }));
            let res = v271_post_json(host, req_id, &path, &[], body)?;
            let _ = cache_clear_scope(host, CRON_CACHE_SCOPE);
            let _ = cache_clear_scope(host, WORKFLOWS_CACHE_SCOPE);
            emit_workflow_run_updated(host, Some(job_id), None, &res);
            Ok(res)
        }
        "cronHistory" => {
            let job_id = req_non_empty_str(params, &["job_id", "id", "workflow_id"], "job_id")?;
            let encoded_id = encode_path_segment(job_id)?;
            let limit = params
                .get("limit")
                .and_then(Value::as_u64)
                .unwrap_or(20)
                .clamp(1, 200);
            let path = format!("/api/v1/fabushi/cron/{encoded_id}/history");
            let query = [("limit", limit.to_string())];
            v271_get_json_cached(
                host,
                req_id,
                CRON_CACHE_SCOPE,
                &format!("cron_history:{job_id}:{limit}"),
                &path,
                &query,
            )
        }

        _ => Err(HostError::unknown_command(&format!("workflows.{action}"))),
    }
}

// ============================================================================
// Official Remote MCP v2.7.1 Extensions (`mcp.listAudit`, `listConnectors`, `callConnectorTool`)
// ============================================================================

fn build_mcp_headers(params: &Value) -> Vec<(&'static str, String)> {
    let mut headers = vec![
        ("MCP-Protocol-Version", MCP_PROTOCOL_VERSION.to_string()),
        ("Accept", "application/json".to_string()),
    ];
    if let Some(sid) = opt_non_empty_str(params, &["session_id", "mcp_session_id"]) {
        headers.push(("Mcp-Session-Id", sid.to_string()));
    }
    headers
}

fn unwrap_mcp_jsonrpc_result(resp: Value) -> HostResult<Value> {
    if let Some(err_obj) = resp.get("error").and_then(Value::as_object) {
        let rpc_code = err_obj.get("code").and_then(Value::as_i64).unwrap_or(-32000);
        let msg = err_obj
            .get("message")
            .and_then(Value::as_str)
            .unwrap_or("MCP JSON-RPC error");
        let host_code = match rpc_code {
            -32602 => "invalid_arguments",
            -32002 => "not_found",
            -32003 => "permission_denied",
            -32001 => "unauthorized",
            _ => "mcp_rpc_error",
        };
        return Err(HostError::new(
            host_code,
            format!("MCP JSON-RPC error ({rpc_code}): {msg}"),
            false,
        ));
    }
    if let Some(result) = resp.get("result") {
        return Ok(result.clone());
    }
    Ok(resp)
}

fn normalize_connectors_inventory(raw: Value) -> Value {
    // Handle MCP CallToolResult (`structuredContent` or JSON text inside `content[0].text`).
    let unwrapped = if let Some(structured) = raw.get("structuredContent") {
        structured.clone()
    } else if let Some(text) = raw
        .get("content")
        .and_then(Value::as_array)
        .and_then(|arr| arr.first())
        .and_then(|item| item.get("text"))
        .and_then(Value::as_str)
    {
        serde_json::from_str::<Value>(text).unwrap_or(raw)
    } else {
        raw
    };

    if let Some(obj) = unwrapped.as_object() {
        if let Some(connectors) = obj.get("connectors").and_then(Value::as_array) {
            let mut normalized = obj.clone();
            normalized
                .entry("total".to_string())
                .or_insert_with(|| json!(connectors.len()));
            let connected_count = connectors
                .iter()
                .filter(|c| {
                    c.get("status")
                        .and_then(Value::as_str)
                        .is_some_and(|s| s.eq_ignore_ascii_case("connected"))
                        && c.get("remote_executable")
                            .and_then(Value::as_bool)
                            .unwrap_or(true)
                })
                .count();
            let tool_count: usize = connectors
                .iter()
                .map(|c| {
                    c.get("tool_count")
                        .and_then(Value::as_u64)
                        .map(|n| n as usize)
                        .or_else(|| {
                            c.get("tools")
                                .and_then(Value::as_array)
                                .map(Vec::len)
                        })
                        .unwrap_or(0)
                })
                .sum();
            normalized
                .entry("connected_remote_count".to_string())
                .or_insert_with(|| json!(connected_count));
            normalized
                .entry("exposed_tool_count".to_string())
                .or_insert_with(|| json!(tool_count));
            return Value::Object(normalized);
        }
        if let Some(connections) = obj.get("connections").and_then(Value::as_array) {
            return normalize_marketplace_connections_array(connections);
        }
    }

    if let Some(arr) = unwrapped.as_array() {
        return normalize_marketplace_connections_array(arr);
    }

    json!({
        "connectors": [],
        "total": 0,
        "connected_remote_count": 0,
        "exposed_tool_count": 0,
    })
}

fn normalize_marketplace_connections_array(arr: &[Value]) -> Value {
    let mut items = Vec::with_capacity(arr.len());
    let mut connected_remote_count = 0usize;
    let mut exposed_tool_count = 0usize;

    for conn in arr {
        let app_id = conn
            .get("app_id")
            .or_else(|| conn.get("id"))
            .and_then(Value::as_str)
            .unwrap_or("")
            .to_string();
        let slug = conn
            .get("slug")
            .and_then(Value::as_str)
            .map(ToString::to_string)
            .unwrap_or_else(|| {
                app_id
                    .strip_prefix("connector:")
                    .or_else(|| app_id.strip_prefix("plugin:"))
                    .unwrap_or(&app_id)
                    .to_string()
            });
        let name = conn
            .get("name")
            .and_then(Value::as_str)
            .unwrap_or(&slug)
            .to_string();
        let kind = conn
            .get("kind")
            .and_then(Value::as_str)
            .unwrap_or("connector")
            .to_string();
        let status = conn
            .get("status")
            .and_then(Value::as_str)
            .unwrap_or("connected")
            .to_string();
        let transport = conn
            .get("transport")
            .and_then(Value::as_str)
            .unwrap_or("http")
            .to_string();
        let remote_exec = conn
            .get("remote_executable")
            .and_then(Value::as_bool)
            .unwrap_or_else(|| !transport.eq_ignore_ascii_case("stdio"));
        let tools = conn
            .get("tools")
            .or_else(|| conn.get("discovered_tools"))
            .and_then(Value::as_array)
            .cloned()
            .unwrap_or_default();
        let tool_count = conn
            .get("tool_count")
            .and_then(Value::as_u64)
            .map(|n| n as usize)
            .unwrap_or(tools.len());
        if status.eq_ignore_ascii_case("connected") && remote_exec {
            connected_remote_count += 1;
            exposed_tool_count += tool_count;
        }
        let health_state = conn
            .get("health_state")
            .and_then(Value::as_str)
            .unwrap_or(if status.eq_ignore_ascii_case("connected") {
                "healthy"
            } else {
                "degraded"
            });
        let requires_reauth = conn
            .get("requires_reauth")
            .and_then(Value::as_bool)
            .unwrap_or(false);

        items.push(json!({
            "app_id": app_id,
            "slug": slug,
            "name": name,
            "kind": kind,
            "status": status,
            "health_state": health_state,
            "requires_reauth": requires_reauth,
            "recovery_hint": conn.get("recovery_hint").cloned().unwrap_or(Value::Null),
            "last_error": conn.get("last_error").cloned().unwrap_or(Value::Null),
            "account_label": conn.get("account_label").cloned().unwrap_or(Value::Null),
            "transport": transport,
            "remote_executable": remote_exec,
            "tool_count": tool_count,
            "tools": tools,
        }));
    }

    json!({
        "connectors": items,
        "total": items.len(),
        "connected_remote_count": connected_remote_count,
        "exposed_tool_count": exposed_tool_count,
    })
}

fn fetch_connectors_via_rest(host: &FabushiAppHost, req_id: &str) -> HostResult<Value> {
    match v271_get_json(host, req_id, "/api/v1/mcp/connectors", &[]) {
        Ok(val) => Ok(normalize_connectors_inventory(val)),
        Err(err) if err.code == "not_found" => {
            let fallback = v271_get_json(host, req_id, "/api/v1/marketplace/connections", &[])?;
            Ok(normalize_connectors_inventory(fallback))
        }
        Err(err) => Err(err),
    }
}

pub fn handle_mcp_v271_extension(
    host: &FabushiAppHost,
    req_id: &str,
    action: &str,
    params: &Value,
) -> HostResult<Value> {
    match action {
        "listAudit" => {
            let limit = params
                .get("limit")
                .and_then(Value::as_u64)
                .unwrap_or(50)
                .clamp(1, 500);
            let query = [("limit", limit.to_string())];
            let raw = v271_get_json_cached(
                host,
                req_id,
                MCP_V271_CACHE_SCOPE,
                &format!("audit:{limit}"),
                "/api/v1/mcp/audit",
                &query,
            )?;
            if let Some(arr) = raw.as_array() {
                return Ok(json!({
                    "entries": arr,
                    "total": arr.len(),
                }));
            }
            if let Some(mut obj) = raw.as_object().cloned() {
                if let Some(entries) = obj.get("entries").and_then(Value::as_array) {
                    let count = entries.len();
                    obj.entry("total".to_string()).or_insert_with(|| json!(count));
                    return Ok(Value::Object(obj));
                }
            }
            Ok(raw)
        }

        "listConnectors" => {
            require_bearer_token(host)?;
            let prefer_rest = params
                .get("via_rest")
                .and_then(Value::as_bool)
                .unwrap_or(false);

            let live_result = if prefer_rest {
                fetch_connectors_via_rest(host, req_id)
            } else {
                let rpc_body = json!({
                    "jsonrpc": "2.0",
                    "id": if req_id.is_empty() { "mcp_list_connectors" } else { req_id },
                    "method": "tools/call",
                    "params": {
                        "name": "list_connectors",
                        "arguments": {},
                    }
                });
                let headers = build_mcp_headers(params);
                match authed_http_json_with_headers(
                    host,
                    req_id,
                    Method::POST,
                    "/mcp",
                    &[],
                    Some(rpc_body),
                    &headers,
                ) {
                    Ok(resp) => {
                        let unwrapped = unwrap_mcp_jsonrpc_result(resp)?;
                        Ok(normalize_connectors_inventory(unwrapped))
                    }
                    Err(err) if matches!(err.code.as_str(), "not_found" | "unauthorized") => {
                        fetch_connectors_via_rest(host, req_id)
                    }
                    Err(err) => Err(err),
                }
            };

            match live_result {
                Ok(inventory) => {
                    let _ = cache_write_json(host, MCP_V271_CACHE_SCOPE, "connectors", &inventory);
                    Ok(inventory)
                }
                Err(err) if is_retryable_transport_error(&err) => {
                    if let Ok(Some((mut cached, updated_at_ms))) =
                        cache_read_json(host, MCP_V271_CACHE_SCOPE, "connectors")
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

        "callConnectorTool" => {
            require_bearer_token(host)?;
            let connector = req_non_empty_str(
                params,
                &["connector", "connector_id", "app_id"],
                "connector",
            )?;
            let tool_name =
                req_non_empty_str(params, &["tool_name", "toolName", "name"], "tool_name")?;
            let arguments = match params.get("arguments") {
                None | Some(Value::Null) => json!({}),
                Some(v) if v.is_object() => v.clone(),
                Some(_) => {
                    return Err(HostError::invalid_arguments(
                        "mcp.callConnectorTool 'arguments' must be a JSON object",
                    ));
                }
            };

            let rpc_body = json!({
                "jsonrpc": "2.0",
                "id": if req_id.is_empty() { "mcp_call_connector_tool" } else { req_id },
                "method": "tools/call",
                "params": {
                    "name": "call_connector_tool",
                    "arguments": {
                        "connector": connector,
                        "tool_name": tool_name,
                        "arguments": arguments,
                    }
                }
            });
            let headers = build_mcp_headers(params);
            let raw_result = match authed_http_json_with_headers(
                host,
                req_id,
                Method::POST,
                "/mcp",
                &[],
                Some(rpc_body),
                &headers,
            ) {
                Ok(resp) => unwrap_mcp_jsonrpc_result(resp)?,
                Err(err) if err.code == "not_found" => {
                    let encoded_conn = encode_path_segment(connector)?;
                    let rest_path = format!("/api/v1/mcp/connectors/{encoded_conn}/call");
                    v271_post_json(
                        host,
                        req_id,
                        &rest_path,
                        &[],
                        Some(json!({
                            "tool_name": tool_name,
                            "arguments": arguments,
                        })),
                    )?
                }
                Err(err) => return Err(err),
            };

            let mut out = match raw_result {
                Value::Object(map) => map,
                other => {
                    let mut map = Map::new();
                    map.insert("structuredContent".to_string(), other);
                    map
                }
            };
            out.entry("connector".to_string())
                .or_insert_with(|| Value::String(connector.to_string()));
            out.entry("tool_name".to_string())
                .or_insert_with(|| Value::String(tool_name.to_string()));
            out.entry("isError".to_string())
                .or_insert_with(|| Value::Bool(false));
            Ok(Value::Object(out))
        }

        _ => Err(HostError::unknown_command(&format!("mcp.{action}"))),
    }
}

#[cfg(test)]
mod unit_tests {
    use super::*;

    #[test]
    fn cron_validator_accepts_five_field_macros_and_intervals() {
        assert!(parse_and_validate_cron("0 9 1 * *").is_ok());
        assert!(parse_and_validate_cron("*/15 8-18 * * MON-FRI").is_ok());
        assert!(parse_and_validate_cron("0 0 1 JAN,JUL 7").is_ok());
        assert!(parse_and_validate_cron("@monthly").is_ok());
        assert!(parse_and_validate_cron("@daily").is_ok());
        assert!(parse_and_validate_cron("@every 1h30m").is_ok());
        assert!(parse_and_validate_cron("CRON_TZ=Asia/Shanghai 30 9 * * 1-5").is_ok());
    }

    #[test]
    fn cron_validator_rejects_malformed_expressions() {
        assert!(parse_and_validate_cron("").is_err());
        assert!(parse_and_validate_cron("* * *").is_err());
        assert!(parse_and_validate_cron("60 * * * *").is_err());
        assert!(parse_and_validate_cron("0 25 * * *").is_err());
        assert!(parse_and_validate_cron("*/0 * * * *").is_err());
        assert!(parse_and_validate_cron("10-5 * * * *").is_err());
        assert!(parse_and_validate_cron("@every 5ms").is_err());
        assert!(validate_timezone_syntax("../etc/passwd").is_err());
    }

    #[test]
    fn local_preview_generates_ascending_utc_timestamps() {
        let parsed = parse_and_validate_cron("*/15 * * * *").unwrap();
        let preview = compute_local_schedule_preview(&parsed, "*/15 * * * *", Some("UTC"), 5).unwrap();
        let runs = preview["runs"].as_array().unwrap();
        assert_eq!(runs.len(), 5);
        for pair in runs.windows(2) {
            let t0 = pair[0]["timestamp_ms"].as_i64().unwrap();
            let t1 = pair[1]["timestamp_ms"].as_i64().unwrap();
            assert_eq!(t1 - t0, 15 * 60_000);
        }
    }
}
