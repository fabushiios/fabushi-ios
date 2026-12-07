use std::collections::HashMap;
use std::ffi::{c_void, CStr, CString};
use std::sync::{Arc, Mutex};

use axum::extract::{Path, Query};
use axum::http::StatusCode;
use axum::routing::{delete, get, post};
use axum::{Json, Router};
use chrono::Utc;
use gpui_telegram_proto::message::MessageContent;
use mahayana_app_host::{
    fabushi_host_create, fabushi_host_destroy, fabushi_host_dispatch, fabushi_host_free_string,
    fabushi_host_poll_events,
};
use serde_json::{json, Value};
use tempfile::tempdir;

unsafe fn dispatch(handle: *mut c_void, payload: &Value) -> Value {
    let req_c = CString::new(payload.to_string()).unwrap();
    let ptr = unsafe { fabushi_host_dispatch(handle, req_c.as_ptr()) };
    assert!(!ptr.is_null(), "fabushi_host_dispatch returned NULL");
    let text = unsafe { CStr::from_ptr(ptr) }.to_str().unwrap().to_string();
    unsafe { fabushi_host_free_string(ptr) };
    serde_json::from_str(&text).unwrap()
}

unsafe fn poll_events(handle: *mut c_void, max_count: u32, timeout_ms: u32) -> Vec<Value> {
    let ptr = unsafe { fabushi_host_poll_events(handle, max_count, timeout_ms) };
    assert!(!ptr.is_null(), "fabushi_host_poll_events returned NULL");
    let text = unsafe { CStr::from_ptr(ptr) }.to_str().unwrap().to_string();
    unsafe { fabushi_host_free_string(ptr) };
    let val: Value = serde_json::from_str(&text).unwrap();
    assert_eq!(val["ok"], true, "poll_events failed: {val}");
    val["result"]["events"]
        .as_array()
        .cloned()
        .unwrap_or_default()
}

#[test]
fn test_document_and_audio_caption_serde_and_send_propagation() {
    // 1. Direct protocol serde round-trip + backward compatibility (omitted caption -> None)
    let doc = MessageContent::Document {
        file_id: "file_doc_99".to_string(),
        file_name: "architecture.pdf".to_string(),
        mime_type: "application/pdf".to_string(),
        size_bytes: 16_384,
        caption: Some("Attached v2.7.1 architecture notes".to_string()),
    };
    let doc_json = serde_json::to_value(&doc).unwrap();
    assert_eq!(
        doc_json["data"]["caption"],
        "Attached v2.7.1 architecture notes"
    );
    let doc_roundtrip: MessageContent = serde_json::from_value(doc_json).unwrap();
    assert_eq!(doc_roundtrip, doc);

    let doc_no_caption = MessageContent::Document {
        file_id: "file_doc_100".to_string(),
        file_name: "plain.txt".to_string(),
        mime_type: "text/plain".to_string(),
        size_bytes: 12,
        caption: None,
    };
    let doc_no_cap_json = serde_json::to_value(&doc_no_caption).unwrap();
    assert!(doc_no_cap_json["data"].get("caption").is_none());

    let audio = MessageContent::Audio {
        file_id: "file_audio_77".to_string(),
        duration: 42,
        title: Some("Standup Recap".to_string()),
        performer: Some("Engineering".to_string()),
        caption: Some("Key action items at 0:20".to_string()),
    };
    let audio_json = serde_json::to_value(&audio).unwrap();
    assert_eq!(audio_json["data"]["caption"], "Key action items at 0:20");
    let audio_roundtrip: MessageContent = serde_json::from_value(audio_json).unwrap();
    assert_eq!(audio_roundtrip, audio);

    let legacy_audio: MessageContent = serde_json::from_value(json!({
        "type": "Audio",
        "data": {
            "file_id": "legacy_a1",
            "duration_seconds": 15,
            "title": "Clip"
        }
    }))
    .unwrap();
    match legacy_audio {
        MessageContent::Audio {
            duration, caption, ..
        } => {
            assert_eq!(duration, 15);
            assert_eq!(caption, None);
        }
        other => panic!("Expected Audio, got {other:?}"),
    }

    // 2. End-to-end loopback messages.sendDurable preserving Document & Audio captions
    let captured_sends: Arc<Mutex<Vec<Value>>> = Arc::new(Mutex::new(Vec::new()));
    let captured_for_srv = Arc::clone(&captured_sends);

    let rt = tokio::runtime::Builder::new_multi_thread()
        .worker_threads(2)
        .enable_all()
        .build()
        .unwrap();

    let addr = rt.block_on(async move {
        let app = Router::new()
            .route(
                "/api/v1/auth/login",
                post(|| async {
                    Json(json!({
                        "user_id": 801,
                        "username": "caption_user",
                        "session_id": "sess-cap-1",
                        "token": "tok-cap-secret",
                        "first_name": "Caption"
                    }))
                }),
            )
            .route(
                "/api/v1/messages/send",
                post(move |Json(body): Json<Value>| {
                    let sink = Arc::clone(&captured_for_srv);
                    async move {
                        sink.lock().unwrap().push(body.clone());
                        let now = Utc::now();
                        Json(json!({
                            "message_id": 9101,
                            "id": 9101,
                            "pts": 11,
                            "pts_count": 1,
                            "duplicate": false,
                            "date_ms": now.timestamp_millis(),
                            "date": now.to_rfc3339(),
                            "sender_id": 801,
                            "chat_id": body.get("chat_id").and_then(|v| v.as_i64()).unwrap_or(500),
                            "text": body.get("text").and_then(|v| v.as_str()).unwrap_or(""),
                            "client_nonce": body.get("client_nonce").and_then(|v| v.as_u64()),
                            "status": "sent"
                        }))
                    }
                }),
            );
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let local_addr = listener.local_addr().unwrap();
        tokio::spawn(async move {
            let _ = axum::serve(listener, app).await;
        });
        local_addr
    });

    let dir = tempdir().unwrap();
    let cfg_c = CString::new(
        json!({
            "app_data_dir": dir.path().to_string_lossy(),
            "server_url": format!("http://{addr}")
        })
        .to_string(),
    )
    .unwrap();

    unsafe {
        let host = fabushi_host_create(cfg_c.as_ptr());
        assert!(!host.is_null());

        let login = dispatch(
            host,
            &json!({
                "id": "cap-login",
                "method": "auth.login",
                "params": { "username": "caption_user", "password": "pw" }
            }),
        );
        assert_eq!(login["ok"], true, "login failed: {login}");

        // Send Document where text provides fallback caption -> must propagate into content.data.caption
        let doc_send = dispatch(
            host,
            &json!({
                "id": "cap-doc-1",
                "method": "messages.sendDurable",
                "params": {
                    "chat_id": 500,
                    "text": "Quarterly report attached",
                    "content": {
                        "type": "Document",
                        "data": {
                            "file_id": "fid_q4",
                            "file_name": "q4.pdf",
                            "mime_type": "application/pdf",
                            "size_bytes": 2048
                        }
                    },
                    "client_nonce": 55001
                }
            }),
        );
        assert_eq!(doc_send["ok"], true, "doc sendDurable failed: {doc_send}");

        // Send Audio with explicit content.data.caption -> must propagate into both content.data.caption and text
        let audio_send = dispatch(
            host,
            &json!({
                "id": "cap-aud-1",
                "method": "messages.sendDurable",
                "params": {
                    "chat_id": 500,
                    "content": {
                        "type": "Audio",
                        "data": {
                            "file_id": "fid_aud_55",
                            "duration": 64,
                            "title": "Voice Note",
                            "performer": "Alice",
                            "caption": "Listen to the ending"
                        }
                    },
                    "client_nonce": 55002
                }
            }),
        );
        assert_eq!(audio_send["ok"], true, "audio sendDurable failed: {audio_send}");

        let sends = captured_sends.lock().unwrap();
        assert_eq!(sends.len(), 2);
        assert_eq!(
            sends[0]["content"]["data"]["caption"],
            "Quarterly report attached"
        );
        assert_eq!(sends[0]["text"], "Quarterly report attached");
        assert_eq!(
            sends[1]["content"]["data"]["caption"],
            "Listen to the ending"
        );
        assert_eq!(sends[1]["text"], "Listen to the ending");

        fabushi_host_destroy(host);
    }
}

#[test]
fn test_auth_2fa_v260_http200_challenge_and_verify_two_factor_flow() {
    let verify_bodies: Arc<Mutex<Vec<Value>>> = Arc::new(Mutex::new(Vec::new()));
    let verify_for_srv = Arc::clone(&verify_bodies);

    let rt = tokio::runtime::Builder::new_multi_thread()
        .worker_threads(2)
        .enable_all()
        .build()
        .unwrap();

    let addr = rt.block_on(async move {
        let app = Router::new()
            .route(
                "/api/v1/auth/login",
                post(|Json(body): Json<Value>| async move {
                    let username = body.get("username").and_then(|v| v.as_str()).unwrap_or("");
                    if username == "legacy_401_user" {
                        return (
                            StatusCode::UNAUTHORIZED,
                            Json(json!({
                                "code": "two_factor_required",
                                "requires_2fa": true,
                                "challenge_token": "legacy_401_tok",
                                "hint": "orchid"
                            })),
                        );
                    }
                    (
                        StatusCode::OK,
                        Json(json!({
                            "requires_2fa": true,
                            "challenge_token": "v260_challenge_tok_99",
                            "hint": "lotus pond",
                            "user_id": 7001
                        })),
                    )
                }),
            )
            .route(
                "/api/v1/auth/phone/verify",
                post(|| async {
                    Json(json!({
                        "requires_2fa": true,
                        "challenge_token": "v260_phone_2fa_tok",
                        "hint": "sms hint"
                    }))
                }),
            )
            .route(
                "/api/v1/auth/2fa/verify",
                post(move |Json(body): Json<Value>| {
                    let sink = Arc::clone(&verify_for_srv);
                    async move {
                        sink.lock().unwrap().push(body.clone());
                        let pwd = body
                            .get("cloud_password")
                            .and_then(|v| v.as_str())
                            .unwrap_or("");
                        if pwd != "MyCloudSecret!260" {
                            return (
                                StatusCode::UNAUTHORIZED,
                                Json(json!({ "error": "invalid_2fa_password" })),
                            );
                        }
                        (
                            StatusCode::OK,
                            Json(json!({
                                "user_id": 7001,
                                "username": "alice_2fa",
                                "session_id": "sess-2fa-7001",
                                "token": "tok-2fa-verified",
                                "first_name": "Alice"
                            })),
                        )
                    }
                }),
            );
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let local_addr = listener.local_addr().unwrap();
        tokio::spawn(async move {
            let _ = axum::serve(listener, app).await;
        });
        local_addr
    });

    let dir = tempdir().unwrap();
    let cfg_c = CString::new(
        json!({
            "app_data_dir": dir.path().to_string_lossy(),
            "server_url": format!("http://{addr}")
        })
        .to_string(),
    )
    .unwrap();

    unsafe {
        let host = fabushi_host_create(cfg_c.as_ptr());
        assert!(!host.is_null());

        let gen_before = dispatch(
            host,
            &json!({ "id": "g0", "method": "generation.current" }),
        )["result"]["generation"]
            .as_u64()
            .unwrap();

        // 1. v2.6.0 HTTP 200 OK requires_2fa envelope on auth.login
        let login_2fa = dispatch(
            host,
            &json!({
                "id": "tfa-1",
                "method": "auth.login",
                "params": { "username": "alice_2fa", "password": "pw" }
            }),
        );
        assert_eq!(login_2fa["ok"], true, "2FA 200 envelope should return ok: {login_2fa}");
        assert_eq!(login_2fa["result"]["requires_2fa"], true);
        assert_eq!(login_2fa["result"]["challenge_token"], "v260_challenge_tok_99");
        assert_eq!(login_2fa["result"]["hint"], "lotus pond");
        assert_eq!(login_2fa["result"]["user_id"], 7001);

        // Generation MUST NOT advance and NO session may be active until 2FA succeeds!
        let gen_mid = dispatch(
            host,
            &json!({ "id": "g1", "method": "generation.current" }),
        )["result"]["generation"]
            .as_u64()
            .unwrap();
        assert_eq!(gen_mid, gen_before);
        let ws_status = dispatch(host, &json!({ "id": "ws1", "method": "session.wsStatus" }));
        assert!(ws_status["result"]["user_id"].is_null());

        // 2. HTTP 200 OK requires_2fa envelope on auth.phoneVerify too
        let phone_2fa = dispatch(
            host,
            &json!({
                "id": "tfa-phone",
                "method": "auth.phoneVerify",
                "params": { "phone": "+14155550199", "code": "123456" }
            }),
        );
        assert_eq!(phone_2fa["ok"], true);
        assert_eq!(phone_2fa["result"]["requires_2fa"], true);
        assert_eq!(phone_2fa["result"]["challenge_token"], "v260_phone_2fa_tok");

        // 3. Legacy HTTP 401 two_factor_required envelope still returns structured unauthorized error
        let legacy_401 = dispatch(
            host,
            &json!({
                "id": "tfa-401",
                "method": "auth.login",
                "params": { "username": "legacy_401_user", "password": "pw" }
            }),
        );
        assert_eq!(legacy_401["ok"], false);
        assert_eq!(legacy_401["error"]["code"], "unauthorized");
        assert!(legacy_401["error"]["message"]
            .as_str()
            .unwrap()
            .contains("legacy_401_tok"));

        // 4. Complete 2FA via auth.verifyTwoFactor (alias for twoFactorVerify)
        let verified = dispatch(
            host,
            &json!({
                "id": "tfa-verify",
                "method": "auth.verifyTwoFactor",
                "params": {
                    "challenge_token": "v260_challenge_tok_99",
                    "cloud_password": "MyCloudSecret!260",
                    "device_name": "Fabushi iOS"
                }
            }),
        );
        assert_eq!(verified["ok"], true, "verifyTwoFactor failed: {verified}");
        assert_eq!(verified["result"]["user_id"], 7001);
        assert_eq!(verified["result"]["token"], "tok-2fa-verified");

        let gen_after = dispatch(
            host,
            &json!({ "id": "g2", "method": "generation.current" }),
        )["result"]["generation"]
            .as_u64()
            .unwrap();
        assert!(gen_after > gen_before, "verified 2FA must advance generation");

        let bodies = verify_bodies.lock().unwrap();
        assert_eq!(bodies.len(), 1);
        assert_eq!(bodies[0]["challenge_token"], "v260_challenge_tok_99");

        fabushi_host_destroy(host);
    }
}

#[test]
fn test_im_v2_loopback_parity_routes_and_streaming_drafts() {
    let captured_extended_send: Arc<Mutex<Option<Value>>> = Arc::new(Mutex::new(None));
    let send_sink = Arc::clone(&captured_extended_send);

    let rt = tokio::runtime::Builder::new_multi_thread()
        .worker_threads(2)
        .enable_all()
        .build()
        .unwrap();

    let addr = rt.block_on(async move {
        let app = Router::new()
            .route(
                "/api/v1/auth/login",
                post(|| async {
                    Json(json!({
                        "user_id": 901,
                        "username": "im_v2_tester",
                        "session_id": "sess-imv2",
                        "token": "tok-imv2-live",
                        "first_name": "IM"
                    }))
                }),
            )
            .route(
                "/api/v1/messages/translate",
                post(|Json(body): Json<Value>| async move {
                    Json(json!({
                        "translated_text": format!("[{}] {}", body["to_lang"].as_str().unwrap_or("en"), body["text"].as_str().unwrap_or("")),
                        "to_lang": body["to_lang"]
                    }))
                }),
            )
            .route(
                "/api/v1/messages/transcribe",
                post(|Json(body): Json<Value>| async move {
                    Json(json!({
                        "file_id": body["file_id"],
                        "text": "Server speech transcript ok",
                        "language": body.get("language").and_then(|v| v.as_str()).unwrap_or("en")
                    }))
                }),
            )
            .route(
                "/api/v1/media/webpage-preview",
                post(|Json(body): Json<Value>| async move {
                    let url = body["url"].as_str().unwrap_or("");
                    if url.contains("legacy-alias.example") {
                        return (StatusCode::NOT_FOUND, Json(json!({ "error": "not_found" })));
                    }
                    (
                        StatusCode::OK,
                        Json(json!({
                            "url": url,
                            "title": "Fabushi Docs",
                            "site_name": "Fabushi"
                        })),
                    )
                }),
            )
            .route(
                "/api/v1/link-preview",
                post(|Json(body): Json<Value>| async move {
                    Json(json!({
                        "url": body["url"],
                        "title": "Alias Preview"
                    }))
                }),
            )
            .route(
                "/api/v1/iv/fetch",
                get(|Query(q): Query<HashMap<String, String>>| async move {
                    Json(json!({
                        "url": q.get("url").cloned().unwrap_or_default(),
                        "title": "Instant View Article",
                        "blocks": [{ "type": "paragraph", "text": "Readable offline" }]
                    }))
                }),
            )
            .route(
                "/api/v1/messages/send",
                post(move |Json(body): Json<Value>| {
                    let sink = Arc::clone(&send_sink);
                    async move {
                        *sink.lock().unwrap() = Some(body.clone());
                        Json(json!({
                            "scheduled": true,
                            "status": "scheduled",
                            "message_id": 9901,
                            "chat_id": body["chat_id"]
                        }))
                    }
                }),
            )
            .route(
                "/api/v1/chats/{chat_id}/export",
                get(
                    |Path(chat_id): Path<i64>, Query(q): Query<HashMap<String, String>>| async move {
                        Json(json!({
                            "chat_id": chat_id,
                            "format": q.get("format").cloned().unwrap_or_else(|| "json".to_string()),
                            "messages": []
                        }))
                    },
                ),
            )
            .route(
                "/api/v1/chats/{chat_id}/mark-unread",
                post(|Path(chat_id): Path<i64>, Json(body): Json<Value>| async move {
                    Json(json!({
                        "chat_id": chat_id,
                        "unread": body["unread"]
                    }))
                }),
            )
            .route(
                "/api/v1/chats/{chat_id}/join-requests",
                get(|Path(chat_id): Path<i64>| async move {
                    Json(json!({
                        "chat_id": chat_id,
                        "requests": [{ "user_id": 55, "status": "pending" }]
                    }))
                }),
            )
            .route(
                "/api/v1/chats/{chat_id}/join-requests/{user_id}/approve",
                post(|Path((chat_id, user_id)): Path<(i64, u64)>| async move {
                    Json(json!({ "chat_id": chat_id, "user_id": user_id, "approved": true }))
                }),
            )
            .route(
                "/api/v1/chats/{chat_id}/admin-log",
                get(|Path(chat_id): Path<i64>| async move {
                    Json(json!({ "chat_id": chat_id, "entries": [{ "entry_id": "log-1" }] }))
                }),
            )
            .route(
                "/api/v1/chats/{chat_id}/messages/{msg_id}/todo/toggle",
                post(|Path((chat_id, msg_id)): Path<(i64, i64)>| async move {
                    Json(json!({ "chat_id": chat_id, "message_id": msg_id, "toggled": true }))
                }),
            )
            .route(
                "/api/v1/saved/tags",
                get(|| async { Json(json!({ "tags": ["work", "reading"] })) })
                    .post(|Json(body): Json<Value>| async move {
                        Json(json!({ "added": true, "tag": body["tag"] }))
                    }),
            )
            .route(
                "/api/v1/saved/tags/{tag}",
                delete(|Path(tag): Path<String>| async move {
                    Json(json!({ "deleted": true, "tag": tag }))
                }),
            );

        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let local_addr = listener.local_addr().unwrap();
        tokio::spawn(async move {
            let _ = axum::serve(listener, app).await;
        });
        local_addr
    });

    let dir = tempdir().unwrap();
    let cfg_c = CString::new(
        json!({
            "app_data_dir": dir.path().to_string_lossy(),
            "server_url": format!("http://{addr}")
        })
        .to_string(),
    )
    .unwrap();

    unsafe {
        let host = fabushi_host_create(cfg_c.as_ptr());
        assert!(!host.is_null());

        // Fail closed when unauthenticated
        let unauthed = dispatch(
            host,
            &json!({
                "id": "im-0",
                "method": "imV2.translate",
                "params": { "text": "hello", "to_lang": "zh-Hans" }
            }),
        );
        assert_eq!(unauthed["ok"], false);
        assert_eq!(unauthed["error"]["code"], "unauthorized");

        // Authenticate
        let login = dispatch(
            host,
            &json!({
                "id": "im-login",
                "method": "auth.login",
                "params": { "username": "im_v2_tester", "password": "pw" }
            }),
        );
        assert_eq!(login["ok"], true);

        // 1. Translate + invalid lang guard
        let translated = dispatch(
            host,
            &json!({
                "id": "im-1",
                "method": "imV2.translate",
                "params": { "text": "Hello Fabushi", "to_lang": "zh-Hans" }
            }),
        );
        assert_eq!(translated["ok"], true, "translate failed: {translated}");
        assert_eq!(translated["result"]["translated_text"], "[zh-Hans] Hello Fabushi");

        let bad_lang = dispatch(
            host,
            &json!({
                "id": "im-1b",
                "method": "messages.translate",
                "params": { "text": "Hello", "to_lang": "!" }
            }),
        );
        assert_eq!(bad_lang["ok"], false);
        assert_eq!(bad_lang["error"]["code"], "invalid_arguments");

        // 2. Transcribe
        let transcribed = dispatch(
            host,
            &json!({
                "id": "im-2",
                "method": "imV2.transcribe",
                "params": { "file_id": "voice_file_42", "language": "en" }
            }),
        );
        assert_eq!(transcribed["ok"], true, "transcribe failed: {transcribed}");
        assert_eq!(transcribed["result"]["text"], "Server speech transcript ok");

        // 3. Link / Webpage Preview + legacy alias fallback + URL scheme guard
        let preview = dispatch(
            host,
            &json!({
                "id": "im-3a",
                "method": "imV2.webpagePreview",
                "params": { "url": "https://connect.ombhrum.com/docs" }
            }),
        );
        assert_eq!(preview["ok"], true);
        assert_eq!(preview["result"]["title"], "Fabushi Docs");

        let preview_alias = dispatch(
            host,
            &json!({
                "id": "im-3b",
                "method": "imV2.linkPreview",
                "params": { "url": "https://legacy-alias.example/article" }
            }),
        );
        assert_eq!(preview_alias["ok"], true);
        assert_eq!(preview_alias["result"]["title"], "Alias Preview");

        let bad_url = dispatch(
            host,
            &json!({
                "id": "im-3c",
                "method": "imV2.linkPreview",
                "params": { "url": "file:///etc/passwd" }
            }),
        );
        assert_eq!(bad_url["ok"], false);
        assert_eq!(bad_url["error"]["code"], "invalid_arguments");

        // 4. Instant View fetch
        let iv = dispatch(
            host,
            &json!({
                "id": "im-4",
                "method": "imV2.instantView",
                "params": { "url": "https://connect.ombhrum.com/post/1" }
            }),
        );
        assert_eq!(iv["ok"], true);
        assert_eq!(iv["result"]["title"], "Instant View Article");

        // 5. Extended send options (scheduled, silent, TTL, spoiler, effect_id, Document caption)
        let ext_send = dispatch(
            host,
            &json!({
                "id": "im-5",
                "method": "imV2.sendExtended",
                "params": {
                    "chat_id": 777,
                    "text": "Spoiler document caption",
                    "content": {
                        "type": "Document",
                        "data": {
                            "file_id": "fid_ext_1",
                            "file_name": "plan.pdf",
                            "mime_type": "application/pdf",
                            "size_bytes": 512
                        }
                    },
                    "silent": true,
                    "scheduled_at_ms": 1_800_000_000_000_i64,
                    "ttl_seconds": 3600,
                    "media_spoiler": true,
                    "effect_id": 5104841245755180586_i64
                }
            }),
        );
        assert_eq!(ext_send["ok"], true, "sendExtended failed: {ext_send}");
        assert_eq!(ext_send["result"]["scheduled"], true);
        let captured = captured_extended_send.lock().unwrap().clone().unwrap();
        assert_eq!(captured["silent"], true);
        assert_eq!(captured["ttl_seconds"], 3600);
        assert_eq!(captured["media_spoiler"], true);
        assert_eq!(captured["effect_id"], 5104841245755180586_i64);
        assert_eq!(
            captured["content"]["data"]["caption"],
            "Spoiler document caption"
        );

        // 6. Streaming Bot Draft emission + completion clear
        let draft_step = dispatch(
            host,
            &json!({
                "id": "im-6a",
                "method": "imV2.streamingDraft",
                "params": {
                    "chat_id": 777,
                    "bot_user_id": 4200,
                    "draft_id": 12,
                    "text": "Streaming response chunk 1..."
                }
            }),
        );
        assert_eq!(draft_step["ok"], true);
        assert_eq!(draft_step["result"]["state"], "streaming_draft");

        let events = poll_events(host, 16, 100);
        assert!(events.iter().any(|ev| {
            ev["type"] == "botActivityChanged"
                && ev["payload"]["state"] == "streaming_draft"
                && ev["payload"]["detail"] == "Streaming response chunk 1..."
        }));
        assert!(events.iter().any(|ev| {
            ev["type"] == "draftUpdated"
                && ev["payload"]["draft"]["text"] == "Streaming response chunk 1..."
        }));

        let draft_done = dispatch(
            host,
            &json!({
                "id": "im-6b",
                "method": "messages.streamingDraft",
                "params": {
                    "chat_id": 777,
                    "bot_user_id": 4200,
                    "done": true
                }
            }),
        );
        assert_eq!(draft_done["ok"], true);
        assert_eq!(draft_done["result"]["state"], "idle");

        // 7. Chat export & chats.*/messages.* v2.7.1 extension fallbacks
        let exported = dispatch(
            host,
            &json!({
                "id": "im-7",
                "method": "imV2.chatExport",
                "params": { "chat_id": 777, "format": "json" }
            }),
        );
        assert_eq!(exported["ok"], true);
        assert_eq!(exported["result"]["chat_id"], 777);

        let mark_unread = dispatch(
            host,
            &json!({
                "id": "im-8",
                "method": "chats.markUnread",
                "params": { "chat_id": 777, "unread": true }
            }),
        );
        assert_eq!(mark_unread["ok"], true);
        assert_eq!(mark_unread["result"]["unread"], true);

        let jr_list = dispatch(
            host,
            &json!({
                "id": "im-9a",
                "method": "chats.joinRequestsList",
                "params": { "chat_id": 777 }
            }),
        );
        assert_eq!(jr_list["ok"], true);
        assert_eq!(jr_list["result"]["requests"][0]["user_id"], 55);

        let jr_approve = dispatch(
            host,
            &json!({
                "id": "im-9b",
                "method": "chats.joinRequestApprove",
                "params": { "chat_id": 777, "user_id": 55 }
            }),
        );
        assert_eq!(jr_approve["ok"], true);
        assert_eq!(jr_approve["result"]["approved"], true);

        let admin_log = dispatch(
            host,
            &json!({
                "id": "im-10",
                "method": "chats.adminLog",
                "params": { "chat_id": 777 }
            }),
        );
        assert_eq!(admin_log["ok"], true);
        assert_eq!(admin_log["result"]["entries"][0]["entry_id"], "log-1");

        let todo_toggle = dispatch(
            host,
            &json!({
                "id": "im-11",
                "method": "messages.todoToggle",
                "params": { "chat_id": 777, "message_id": 1001, "item_id": "t1" }
            }),
        );
        assert_eq!(todo_toggle["ok"], true);
        assert_eq!(todo_toggle["result"]["toggled"], true);

        let tags_add = dispatch(
            host,
            &json!({
                "id": "im-12a",
                "method": "messages.savedTagsAdd",
                "params": { "tag": "work", "message_id": 1001 }
            }),
        );
        assert_eq!(tags_add["ok"], true);
        let tags_list = dispatch(
            host,
            &json!({
                "id": "im-12b",
                "method": "messages.savedTagsList",
                "params": {}
            }),
        );
        assert_eq!(tags_list["ok"], true);
        assert_eq!(tags_list["result"]["tags"][0], "work");
        let tags_rm = dispatch(
            host,
            &json!({
                "id": "im-12c",
                "method": "messages.savedTagsRemove",
                "params": { "tag": "work" }
            }),
        );
        assert_eq!(tags_rm["ok"], true);
        assert_eq!(tags_rm["result"]["deleted"], true);

        fabushi_host_destroy(host);
    }
}
