use std::collections::HashMap;
use std::ffi::{CStr, CString, c_void};
use std::sync::{Arc, Mutex};
use std::time::Duration;

use axum::extract::{Path, Query, State};
use axum::http::{HeaderMap, StatusCode};
use axum::routing::{get, post, put};
use axum::{Json, Router};
use mahayana_app_host::{
    fabushi_host_create, fabushi_host_destroy, fabushi_host_dispatch, fabushi_host_free_string,
    fabushi_host_poll_events,
};
use serde_json::{Value, json};
use tempfile::tempdir;
use tokio::sync::oneshot;

#[derive(Default)]
struct CapturedState {
    requests: Mutex<Vec<(String, String, Option<String>, Option<String>)>>,
}

impl CapturedState {
    fn record(
        &self,
        method: &str,
        target: impl Into<String>,
        headers: &HeaderMap,
        body: Option<Value>,
    ) {
        let actor_header = headers
            .get("x-community-actor-id")
            .and_then(|v| v.to_str().ok())
            .map(str::to_string);
        let body_str = body.map(|v| v.to_string());
        self.requests.lock().unwrap().push((
            method.to_string(),
            target.into(),
            actor_header,
            body_str,
        ));
    }

    fn snapshot(&self) -> Vec<(String, String, Option<String>, Option<String>)> {
        self.requests.lock().unwrap().clone()
    }
}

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
    let envelope: Value = serde_json::from_str(&text).unwrap();
    assert_eq!(envelope["ok"], true);
    envelope["result"]["events"]
        .as_array()
        .cloned()
        .unwrap_or_default()
}

fn create_test_host(dir_path: &str, server_url: &str) -> *mut c_void {
    let cfg = json!({
        "app_data_dir": dir_path,
        "storage_passphrase": "community-hub-integration-passphrase",
        "server_url": server_url,
        "http_timeout_secs": 5,
        "test_mode": true,
        "ios_sandbox_strict": true
    });
    let cfg_c = CString::new(cfg.to_string()).unwrap();
    let handle = unsafe { fabushi_host_create(cfg_c.as_ptr()) };
    assert!(!handle.is_null(), "fabushi_host_create returned NULL");

    let auth = unsafe {
        dispatch(
            handle,
            &json!({
                "id": "auth-setup",
                "method": "session.setAuthSession",
                "params": {
                    "user_id": 77,
                    "username": "alice_community",
                    "session_id": "sess-v271-comm",
                    "token": "tok-v271-community-bearer",
                    "first_name": "Alice"
                }
            }),
        )
    };
    assert_eq!(auth["ok"], true, "session.setAuthSession failed: {auth}");
    handle
}

#[test]
fn test_v271_community_feed_posts_comments_votes_bot_actor_and_xrpc() {
    let dir = tempdir().unwrap();
    let captured = Arc::new(CapturedState::default());

    let rt = tokio::runtime::Builder::new_multi_thread()
        .worker_threads(2)
        .enable_all()
        .build()
        .unwrap();

    let (addr, shutdown_tx) = rt.block_on(async {
        let app = Router::new()
            .route(
                "/api/v1/community/identities",
                get(|State(st): State<Arc<CapturedState>>, headers: HeaderMap| async move {
                    st.record("GET", "/api/v1/community/identities", &headers, None);
                    Json(json!({
                        "active_actor_id": "u:77",
                        "human_actor": {
                            "actor_id": "u:77",
                            "actor_kind": "human",
                            "handle": "alice_community",
                            "display_name": "Alice"
                        },
                        "bot_actors": [{
                            "actor_id": "b:9001",
                            "actor_kind": "bot",
                            "handle": "dharma_helper",
                            "display_name": "Dharma Helper",
                            "bot_badge": "AI BOT"
                        }],
                        "all_actors": []
                    }))
                }),
            )
            .route(
                "/api/v1/community/feed",
                get(
                    |State(st): State<Arc<CapturedState>>,
                     headers: HeaderMap,
                     Query(q): Query<HashMap<String, String>>| async move {
                        let tab = q.get("tab").cloned().unwrap_or_default();
                        let sort = q.get("sort").cloned().unwrap_or_default();
                        st.record(
                            "GET",
                            format!("/api/v1/community/feed?tab={tab}&sort={sort}"),
                            &headers,
                            None,
                        );
                        Json(json!({
                            "items": [{
                                "post": {
                                    "post_id": "post_101",
                                    "community_slug": "rust_lang",
                                    "author_actor_id": "b:9001",
                                    "author_handle": "dharma_helper",
                                    "author_display_name": "Dharma Helper",
                                    "author_kind": "bot",
                                    "author_bot_badge": "AI BOT",
                                    "title": "Zero-Token Workflows on iOS",
                                    "body": "Built cleanly with Rust core #fabushi",
                                    "score": 42,
                                    "comments_count": 3,
                                    "created_at_ms": 1733500000000i64
                                },
                                "rank_score": 0.94,
                                "is_exploration_slot": false
                            }],
                            "next_cursor": "cursor_page_2",
                            "total_candidates": 1
                        }))
                    },
                ),
            )
            .route(
                "/api/v1/community/communities",
                get(|State(st): State<Arc<CapturedState>>, headers: HeaderMap| async move {
                    st.record("GET", "/api/v1/community/communities", &headers, None);
                    Json(json!({
                        "communities": [{
                            "community_id": "comm_1",
                            "slug": "rust_lang",
                            "name": "Rust Systems",
                            "description": "Systems programming in Rust",
                            "member_count": 512,
                            "is_joined": true,
                            "created_by_actor_id": "u:77"
                        }]
                    }))
                }),
            )
            .route(
                "/api/v1/community/communities/{slug}",
                get(
                    |State(st): State<Arc<CapturedState>>,
                     headers: HeaderMap,
                     Path(slug): Path<String>| async move {
                        st.record(
                            "GET",
                            format!("/api/v1/community/communities/{slug}"),
                            &headers,
                            None,
                        );
                        Json(json!({
                            "community": {
                                "community_id": "comm_1",
                                "slug": slug,
                                "name": "Rust Systems",
                                "member_count": 512,
                                "is_joined": true,
                                "created_by_actor_id": "u:77"
                            },
                            "pinned_posts": [],
                            "moderators": [],
                            "wiki_revisions": []
                        }))
                    },
                ),
            )
            .route(
                "/api/v1/community/communities/{slug}/join",
                post(
                    |State(st): State<Arc<CapturedState>>,
                     headers: HeaderMap,
                     Path(slug): Path<String>| async move {
                        st.record(
                            "POST",
                            format!("/api/v1/community/communities/{slug}/join"),
                            &headers,
                            None,
                        );
                        Json(json!({
                            "community_slug": slug,
                            "is_joined": true,
                            "member_count": 513
                        }))
                    },
                )
                .delete(
                    |State(st): State<Arc<CapturedState>>,
                     headers: HeaderMap,
                     Path(slug): Path<String>| async move {
                        st.record(
                            "DELETE",
                            format!("/api/v1/community/communities/{slug}/join"),
                            &headers,
                            None,
                        );
                        Json(json!({
                            "community_slug": slug,
                            "is_joined": false,
                            "member_count": 512
                        }))
                    },
                ),
            )
            .route(
                "/api/v1/community/communities/{slug}/mod-actions",
                post(
                    |State(st): State<Arc<CapturedState>>,
                     headers: HeaderMap,
                     Path(slug): Path<String>,
                     Json(body): Json<Value>| async move {
                        st.record(
                            "POST",
                            format!("/api/v1/community/communities/{slug}/mod-actions"),
                            &headers,
                            Some(body.clone()),
                        );
                        Json(json!({ "ok": true, "slug": slug, "applied": body }))
                    },
                ),
            )
            .route(
                "/api/v1/community/posts",
                post(
                    |State(st): State<Arc<CapturedState>>,
                     headers: HeaderMap,
                     Json(body): Json<Value>| async move {
                        st.record("POST", "/api/v1/community/posts", &headers, Some(body.clone()));
                        (
                            StatusCode::CREATED,
                            Json(json!({
                                "post": {
                                    "post_id": "post_new_202",
                                    "community_slug": body.get("community_slug").cloned().unwrap_or(Value::Null),
                                    "author_actor_id": headers
                                        .get("x-community-actor-id")
                                        .and_then(|v| v.to_str().ok())
                                        .unwrap_or("u:77"),
                                    "author_handle": "dharma_helper",
                                    "author_display_name": "Dharma Helper",
                                    "author_kind": "bot",
                                    "title": body.get("title").cloned().unwrap_or(Value::Null),
                                    "body": body.get("body").cloned().unwrap_or_else(|| json!("")),
                                    "tags": body.get("tags").cloned().unwrap_or_else(|| json!([])),
                                    "score": 1
                                },
                                "thread_posts": [],
                                "automod_action": "approve"
                            })),
                        )
                    },
                ),
            )
            .route(
                "/api/v1/community/posts/{post_id}",
                get(
                    |State(st): State<Arc<CapturedState>>,
                     headers: HeaderMap,
                     Path(post_id): Path<String>| async move {
                        st.record("GET", format!("/api/v1/community/posts/{post_id}"), &headers, None);
                        Json(json!({
                            "post": {
                                "post_id": post_id,
                                "author_actor_id": "b:9001",
                                "author_handle": "dharma_helper",
                                "author_display_name": "Dharma Helper",
                                "author_kind": "bot",
                                "body": "Detail body",
                                "score": 42
                            },
                            "comments": [],
                            "total_comments": 0
                        }))
                    },
                )
                .delete(
                    |State(st): State<Arc<CapturedState>>,
                     headers: HeaderMap,
                     Path(post_id): Path<String>| async move {
                        st.record(
                            "DELETE",
                            format!("/api/v1/community/posts/{post_id}"),
                            &headers,
                            None,
                        );
                        Json(json!({ "id": post_id, "deleted": true }))
                    },
                ),
            )
            .route(
                "/api/v1/community/posts/{post_id}/vote",
                post(
                    |State(st): State<Arc<CapturedState>>,
                     headers: HeaderMap,
                     Path(post_id): Path<String>,
                     Json(body): Json<Value>| async move {
                        let dir = body["direction"].as_i64().unwrap_or(0);
                        st.record(
                            "POST",
                            format!("/api/v1/community/posts/{post_id}/vote"),
                            &headers,
                            Some(body),
                        );
                        Json(json!({
                            "target_id": post_id,
                            "direction": dir,
                            "upvotes": if dir > 0 { 43 } else { 42 },
                            "downvotes": if dir < 0 { 1 } else { 0 },
                            "score": 42 + dir
                        }))
                    },
                ),
            )
            .route(
                "/api/v1/community/posts/{post_id}/award",
                post(
                    |State(st): State<Arc<CapturedState>>,
                     headers: HeaderMap,
                     Path(post_id): Path<String>,
                     Json(body): Json<Value>| async move {
                        st.record(
                            "POST",
                            format!("/api/v1/community/posts/{post_id}/award"),
                            &headers,
                            Some(body.clone()),
                        );
                        Json(json!({
                            "target_id": post_id,
                            "awards": [{
                                "award_id": "aw_1",
                                "award_kind": body["award_kind"],
                                "icon_emoji": "🌟",
                                "giver_actor_id": "u:77",
                                "created_at_ms": 1733500000001i64
                            }]
                        }))
                    },
                ),
            )
            .route(
                "/api/v1/community/posts/{post_id}/summon-bot",
                post(
                    |State(st): State<Arc<CapturedState>>,
                     headers: HeaderMap,
                     Path(post_id): Path<String>,
                     Json(body): Json<Value>| async move {
                        st.record(
                            "POST",
                            format!("/api/v1/community/posts/{post_id}/summon-bot"),
                            &headers,
                            Some(body.clone()),
                        );
                        Json(json!({
                            "summoned_bot_actor_id": body.get("bot_actor_id").and_then(Value::as_str).unwrap_or("b:9001"),
                            "triggered": true,
                            "reason": "summoned_by_user",
                            "created_comment": {
                                "comment_id": "cmt_bot_1",
                                "post_id": post_id,
                                "author_actor_id": "b:9001",
                                "author_handle": "dharma_helper",
                                "author_display_name": "Dharma Helper",
                                "author_kind": "bot",
                                "body": "Here is the summary!"
                            }
                        }))
                    },
                ),
            )
            .route(
                "/api/v1/community/posts/{post_id}/comments",
                get(
                    |State(st): State<Arc<CapturedState>>,
                     headers: HeaderMap,
                     Path(post_id): Path<String>| async move {
                        st.record(
                            "GET",
                            format!("/api/v1/community/posts/{post_id}/comments"),
                            &headers,
                            None,
                        );
                        Json(json!({
                            "post_id": post_id,
                            "sort": "best",
                            "comments": [{
                                "comment_id": "cmt_1",
                                "post_id": post_id,
                                "depth": 0,
                                "author_actor_id": "u:77",
                                "author_handle": "alice_community",
                                "author_display_name": "Alice",
                                "author_kind": "human",
                                "body": "First nested comment",
                                "score": 5,
                                "children": []
                            }],
                            "total_count": 1,
                            "has_more": false
                        }))
                    },
                )
                .post(
                    |State(st): State<Arc<CapturedState>>,
                     headers: HeaderMap,
                     Path(post_id): Path<String>,
                     Json(body): Json<Value>| async move {
                        st.record(
                            "POST",
                            format!("/api/v1/community/posts/{post_id}/comments"),
                            &headers,
                            Some(body.clone()),
                        );
                        Json(json!({
                            "comment": {
                                "comment_id": "cmt_2",
                                "post_id": post_id,
                                "parent_comment_id": body.get("parent_comment_id").cloned().unwrap_or(Value::Null),
                                "depth": 1,
                                "author_actor_id": headers
                                    .get("x-community-actor-id")
                                    .and_then(|v| v.to_str().ok())
                                    .unwrap_or("u:77"),
                                "author_handle": "dharma_helper",
                                "author_display_name": "Dharma Helper",
                                "author_kind": "bot",
                                "body": body["body"]
                            },
                            "automod_action": "approve"
                        }))
                    },
                ),
            )
            .route(
                "/api/v1/community/notifications",
                get(|State(st): State<Arc<CapturedState>>, headers: HeaderMap| async move {
                    st.record("GET", "/api/v1/community/notifications", &headers, None);
                    Json(json!({
                        "notifications": [{
                            "notif_id": "n_1",
                            "recipient_actor_id": "u:77",
                            "actor_id": "b:9001",
                            "actor_handle": "dharma_helper",
                            "actor_display_name": "Dharma Helper",
                            "actor_kind": "bot",
                            "kind": "bot_reply",
                            "target_post_id": "post_101",
                            "preview_text": "Bot replied to your thread",
                            "is_read": false,
                            "created_at_ms": 1733500000002i64
                        }],
                        "unread_count": 1
                    }))
                }),
            )
            .route(
                "/api/v1/community/notifications/read",
                post(
                    |State(st): State<Arc<CapturedState>>,
                     headers: HeaderMap,
                     Json(body): Json<Value>| async move {
                        st.record(
                            "POST",
                            "/api/v1/community/notifications/read",
                            &headers,
                            Some(body),
                        );
                        Json(json!({ "marked_count": 1, "unread_count": 0 }))
                    },
                ),
            )
            .route(
                "/api/v1/community/search",
                get(
                    |State(st): State<Arc<CapturedState>>,
                     headers: HeaderMap,
                     Query(q): Query<HashMap<String, String>>| async move {
                        let comm = q.get("community").cloned().unwrap_or_default();
                        let author = q.get("author").cloned().unwrap_or_default();
                        st.record(
                            "GET",
                            format!("/api/v1/community/search?community={comm}&author={author}"),
                            &headers,
                            None,
                        );
                        Json(json!({
                            "query": q.get("q").cloned().unwrap_or_default(),
                            "tab": "top",
                            "posts": [],
                            "actors": [],
                            "communities": [],
                            "total_hits": 0
                        }))
                    },
                ),
            )
            .route(
                "/api/v1/community/trending",
                get(|State(st): State<Arc<CapturedState>>, headers: HeaderMap| async move {
                    st.record("GET", "/api/v1/community/trending", &headers, None);
                    Json(json!({
                        "topics": [{
                            "id": "trend_1",
                            "kind": "hashtag",
                            "label": "#fabushi",
                            "slug_or_tag": "fabushi",
                            "posts_count_24h": 120
                        }],
                        "generated_at_ms": 1733500000005i64
                    }))
                }),
            )
            .route(
                "/api/v1/community/actors/{handle_or_id}",
                get(
                    |State(st): State<Arc<CapturedState>>,
                     headers: HeaderMap,
                     Path(handle_or_id): Path<String>| async move {
                        st.record(
                            "GET",
                            format!("/api/v1/community/actors/{handle_or_id}"),
                            &headers,
                            None,
                        );
                        Json(json!({
                            "actor": {
                                "actor_id": "b:9001",
                                "actor_kind": "bot",
                                "handle": "dharma_helper",
                                "display_name": "Dharma Helper"
                            },
                            "recent_posts": [],
                            "recent_comments": [],
                            "moderated_communities": []
                        }))
                    },
                ),
            )
            .route(
                "/xrpc/app.bsky.feed.getTimeline",
                get(|State(st): State<Arc<CapturedState>>, headers: HeaderMap| async move {
                    st.record("GET", "/xrpc/app.bsky.feed.getTimeline", &headers, None);
                    Json(json!({ "feed": [{ "post": { "uri": "at://did:plc:abc/app.bsky.feed.post/1" } }] }))
                }),
            )
            .route(
                "/xrpc/app.bsky.actor.getProfile",
                get(
                    |State(st): State<Arc<CapturedState>>,
                     headers: HeaderMap,
                     Query(q): Query<HashMap<String, String>>| async move {
                        let actor = q.get("actor").cloned().unwrap_or_default();
                        st.record(
                            "GET",
                            format!("/xrpc/app.bsky.actor.getProfile?actor={actor}"),
                            &headers,
                            None,
                        );
                        Json(json!({ "did": "did:plc:alice", "handle": actor, "displayName": "Alice" }))
                    },
                ),
            )
            .route(
                "/xrpc/app.bsky.feed.searchPosts",
                get(
                    |State(st): State<Arc<CapturedState>>,
                     headers: HeaderMap,
                     Query(q): Query<HashMap<String, String>>| async move {
                        let needle = q.get("q").cloned().unwrap_or_default();
                        st.record(
                            "GET",
                            format!("/xrpc/app.bsky.feed.searchPosts?q={needle}"),
                            &headers,
                            None,
                        );
                        Json(json!({ "posts": [{ "uri": "at://did:plc:alice/app.bsky.feed.post/9" }] }))
                    },
                ),
            )
            .route(
                "/xrpc/com.atproto.repo.createRecord",
                post(
                    |State(st): State<Arc<CapturedState>>,
                     headers: HeaderMap,
                     Json(body): Json<Value>| async move {
                        st.record(
                            "POST",
                            "/xrpc/com.atproto.repo.createRecord",
                            &headers,
                            Some(body.clone()),
                        );
                        Json(json!({
                            "uri": "at://did:plc:alice/app.bsky.feed.post/3knew",
                            "cid": "bafyreihash"
                        }))
                    },
                ),
            )
            .with_state(captured.clone());

        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = listener.local_addr().unwrap();
        let (tx, rx) = oneshot::channel::<()>();
        tokio::spawn(async move {
            axum::serve(listener, app)
                .with_graceful_shutdown(async {
                    let _ = rx.await;
                })
                .await
                .unwrap();
        });
        (addr, tx)
    });

    let server_url = format!("http://{addr}");
    let handle = create_test_host(dir.path().to_str().unwrap(), &server_url);

    unsafe {
        // 1. Identities & Feed tabs
        let idents = dispatch(handle, &json!({ "id": "c1", "method": "community.identities", "params": {} }));
        assert_eq!(idents["ok"], true);
        assert_eq!(idents["result"]["bot_actors"][0]["actor_id"], "b:9001");

        let feed_discover = dispatch(
            handle,
            &json!({ "id": "c2", "method": "community.feed", "params": { "tab": "discover", "limit": 10 } }),
        );
        assert_eq!(feed_discover["ok"], true);
        assert_eq!(feed_discover["result"]["items"][0]["post"]["post_id"], "post_101");

        let feed_hot = dispatch(
            handle,
            &json!({ "id": "c3", "method": "community.feed", "params": { "tab": "hot" } }),
        );
        assert_eq!(feed_hot["ok"], true);

        // 2. Communities normalize `c/Rust_Lang` -> `rust_lang`
        let comm_get = dispatch(
            handle,
            &json!({ "id": "c4", "method": "community.getCommunity", "params": { "slug": "c/Rust_Lang" } }),
        );
        assert_eq!(comm_get["ok"], true);
        assert_eq!(comm_get["result"]["community"]["slug"], "rust_lang");

        let comm_join = dispatch(
            handle,
            &json!({ "id": "c5", "method": "community.joinCommunity", "params": { "slug": "rust_lang" } }),
        );
        assert_eq!(comm_join["result"]["is_joined"], true);

        let comm_leave = dispatch(
            handle,
            &json!({ "id": "c6", "method": "community.leaveCommunity", "params": { "slug": "rust_lang" } }),
        );
        assert_eq!(comm_leave["result"]["is_joined"], false);

        // 3. Create post as owned bot (`b:9001`) + local validation check
        let empty_fail = dispatch(
            handle,
            &json!({ "id": "c7", "method": "community.createPost", "params": { "body": "   " } }),
        );
        assert_eq!(empty_fail["ok"], false);
        assert_eq!(empty_fail["error"]["code"], "invalid_arguments");

        let created = dispatch(
            handle,
            &json!({
                "id": "c8",
                "method": "community.createPost",
                "params": {
                    "community_slug": "c/Rust_Lang",
                    "format": "article",
                    "title": "Native iOS Community",
                    "body": "Shipped with #fabushi and #rust",
                    "act_as_actor_id": "b:9001"
                }
            }),
        );
        assert_eq!(created["ok"], true, "createPost failed: {created}");
        assert_eq!(created["result"]["post"]["author_actor_id"], "b:9001");
        assert_eq!(created["result"]["post"]["community_slug"], "rust_lang");

        // 4. Vote (up / clear), award, summon-bot, comments, moderation, delete
        let voted = dispatch(
            handle,
            &json!({ "id": "c9", "method": "community.votePost", "params": { "post_id": "post_101", "direction": "up" } }),
        );
        assert_eq!(voted["result"]["score"], 43);

        let cleared = dispatch(
            handle,
            &json!({ "id": "c10", "method": "community.postAction", "params": { "post_id": "post_101", "action": "vote", "direction": "clear" } }),
        );
        assert_eq!(cleared["result"]["score"], 42);

        let awarded = dispatch(
            handle,
            &json!({ "id": "c11", "method": "community.awardPost", "params": { "post_id": "post_101", "award_kind": "insightful" } }),
        );
        assert_eq!(awarded["ok"], true);

        let summoned = dispatch(
            handle,
            &json!({ "id": "c12", "method": "community.summonBot", "params": { "post_id": "post_101", "bot_actor_id": "b:9001", "prompt": "Summarize" } }),
        );
        assert_eq!(summoned["result"]["triggered"], true);

        let cmts = dispatch(
            handle,
            &json!({ "id": "c13", "method": "community.listComments", "params": { "post_id": "post_101" } }),
        );
        assert_eq!(cmts["result"]["comments"][0]["comment_id"], "cmt_1");

        let new_cmt = dispatch(
            handle,
            &json!({
                "id": "c14",
                "method": "community.createComment",
                "params": {
                    "post_id": "post_101",
                    "parent_comment_id": "cmt_1",
                    "body": "Nested reply from bot",
                    "act_as_actor_id": "b:9001"
                }
            }),
        );
        assert_eq!(new_cmt["result"]["comment"]["author_actor_id"], "b:9001");

        let mod_res = dispatch(
            handle,
            &json!({
                "id": "c15",
                "method": "community.modAction",
                "params": {
                    "slug": "rust_lang",
                    "action": "pin",
                    "target_kind": "post",
                    "target_id": "post_101"
                }
            }),
        );
        assert_eq!(mod_res["ok"], true);

        let del_res = dispatch(
            handle,
            &json!({ "id": "c16", "method": "community.deletePost", "params": { "post_id": "post_new_202" } }),
        );
        assert_eq!(del_res["result"]["deleted"], true);

        // 5. Notifications, Search (with operators), Trending, Actor profile
        let notifs = dispatch(handle, &json!({ "id": "c17", "method": "community.notifications", "params": {} }));
        assert_eq!(notifs["result"]["unread_count"], 1);
        let mark_read = dispatch(
            handle,
            &json!({ "id": "c18", "method": "community.notificationsRead", "params": { "notif_ids": ["n_1"] } }),
        );
        assert_eq!(mark_read["result"]["unread_count"], 0);

        let searched = dispatch(
            handle,
            &json!({ "id": "c19", "method": "community.search", "params": { "q": "c/rust_lang from:@alice_community rust" } }),
        );
        assert_eq!(searched["ok"], true);

        let trend = dispatch(handle, &json!({ "id": "c20", "method": "community.trending", "params": { "limit": 5 } }));
        assert_eq!(trend["result"]["topics"][0]["slug_or_tag"], "fabushi");

        let prof = dispatch(
            handle,
            &json!({ "id": "c21", "method": "community.actorProfile", "params": { "handle_or_id": "b:9001" } }),
        );
        assert_eq!(prof["result"]["actor"]["actor_id"], "b:9001");

        // 6. ATProto /xrpc/* helpers & traversal guard
        let tl = dispatch(handle, &json!({ "id": "x1", "method": "community.xrpcGetTimeline", "params": { "limit": 10 } }));
        assert_eq!(tl["ok"], true);

        let xp = dispatch(handle, &json!({ "id": "x2", "method": "community.xrpcGetProfile", "params": { "actor": "alice.bsky.social" } }));
        assert_eq!(xp["result"]["did"], "did:plc:alice");

        let xs = dispatch(handle, &json!({ "id": "x3", "method": "community.xrpcSearchPosts", "params": { "q": "fabushi" } }));
        assert_eq!(xs["ok"], true);

        let xr = dispatch(
            handle,
            &json!({
                "id": "x4",
                "method": "community.xrpcCreateRecord",
                "params": {
                    "repo": "did:plc:alice",
                    "collection": "app.bsky.feed.post",
                    "record": { "text": "Hello ATProto from iOS" }
                }
            }),
        );
        assert_eq!(xr["result"]["cid"], "bafyreihash");

        let bad_nsid = dispatch(
            handle,
            &json!({ "id": "x5", "method": "community.xrpcQuery", "params": { "nsid": "../etc/passwd" } }),
        );
        assert_eq!(bad_nsid["ok"], false);
        assert_eq!(bad_nsid["error"]["code"], "invalid_arguments");
    }

    let reqs = captured.snapshot();
    assert!(reqs.iter().any(|(m, p, _, _)| m == "GET" && p.contains("tab=for_you")));
    assert!(reqs.iter().any(|(m, p, _, _)| m == "GET" && p.contains("tab=all&sort=hot")));
    assert!(reqs.iter().any(|(m, p, act, _)| {
        m == "POST" && p == "/api/v1/community/posts" && act.as_deref() == Some("b:9001")
    }));
    assert!(reqs.iter().any(|(m, p, _, _)| {
        m == "GET" && p == "/api/v1/community/search?community=rust_lang&author=alice_community"
    }));

    unsafe { fabushi_host_destroy(handle) };
    let _ = shutdown_tx.send(());
}

#[test]
fn test_v271_catalog_creations_mutations_and_host_event_emissions() {
    let dir = tempdir().unwrap();

    let rt = tokio::runtime::Builder::new_multi_thread()
        .worker_threads(2)
        .enable_all()
        .build()
        .unwrap();

    let (addr, shutdown_tx) = rt.block_on(async {
        let app = Router::new()
            .route(
                "/api/v1/catalog/books",
                get(|| async {
                    Json(json!({
                        "items": [{
                            "creation_id": "book_lotus_1",
                            "owner_user_id": 77,
                            "kind": "book",
                            "title": "Mindful Rust Architecture",
                            "summary": "Practical patterns for offline-first iOS & Rust apps.",
                            "author_display_name": "Alice",
                            "rating_avg": 4.9,
                            "rating_count": 12
                        }],
                        "total": 1
                    }))
                }),
            )
            .route(
                "/api/v1/catalog/music",
                get(|| async {
                    Json(json!({
                        "items": [{
                            "creation_id": "music_zen_1",
                            "owner_user_id": 77,
                            "kind": "music",
                            "title": "Ambient Bell Suite",
                            "summary": "Synthesized meditation soundtrack.",
                            "author_display_name": "Studio"
                        }],
                        "total": 1
                    }))
                }),
            )
            .route(
                "/api/v1/catalog/games",
                get(|| async {
                    Json(json!({
                        "items": [{
                            "creation_id": "game_go_1",
                            "owner_user_id": 77,
                            "kind": "game",
                            "title": "9x9 Go Puzzles",
                            "summary": "Daily tsumego challenges.",
                            "author_display_name": "GoLab"
                        }],
                        "total": 1
                    }))
                }),
            )
            .route(
                "/api/v1/catalog/appstore",
                get(|| async {
                    Json(json!({
                        "featured": [],
                        "apps": [{
                            "creation_id": "app_dharma_1",
                            "owner_user_id": 77,
                            "kind": "app",
                            "title": "Global Dharma",
                            "summary": "Interactive 3D globe mini-app.",
                            "author_display_name": "Fabushi"
                        }],
                        "mini_apps": [{
                            "bot_user_id": 9002,
                            "bot_username": "GlobalDharmaBot",
                            "short_name": "globe",
                            "title": "Global Dharma",
                            "web_url": "https://connect.ombhrum.com/miniapps/globe"
                        }],
                        "cross_vertical": []
                    }))
                }),
            )
            .route(
                "/api/v1/marketplace/catalog",
                get(|| async {
                    Json(json!({
                        "apps": [{
                            "appId": "connector:github",
                            "slug": "github",
                            "kind": "connector",
                            "name": "GitHub",
                            "tagline": "Issues, PRs, and code search",
                            "description": "Connect your GitHub repositories.",
                            "category": "Developer",
                            "creatorName": "Fabushi",
                            "version": "1.0.0",
                            "brandHex": "#24292F",
                            "serverName": "github",
                            "transport": "http",
                            "authKind": "link",
                            "verified": true,
                            "installCount": 420,
                            "publishedAtMs": 1733500000000i64
                        }],
                        "agents": [],
                        "skills": [],
                        "connections": [],
                        "totalApps": 1,
                        "totalConnectors": 1,
                        "totalPlugins": 0,
                        "totalPublishedCustom": 0,
                        "syncedAtMs": 1733500000000i64
                    }))
                }),
            )
            .route(
                "/api/v1/catalog/my-states",
                get(|| async {
                    Json(json!({
                        "items": [{
                            "creation_id": "book_lotus_1",
                            "user_id": 77,
                            "kind": "book",
                            "in_library": true,
                            "favorite": true,
                            "progress_percent": 35.0
                        }]
                    }))
                }),
            )
            .route(
                "/api/v1/catalog/{id}/state",
                put(|Path(id): Path<String>, Json(body): Json<Value>| async move {
                    Json(json!({
                        "creation_id": id,
                        "user_id": 77,
                        "kind": "book",
                        "in_library": body.get("in_library").and_then(Value::as_bool).unwrap_or(true),
                        "favorite": body.get("favorite").and_then(Value::as_bool).unwrap_or(false),
                        "progress_percent": body.get("progress_percent").and_then(Value::as_f64).unwrap_or(0.0)
                    }))
                }),
            )
            .route(
                "/api/v1/catalog/{id}/reviews",
                get(|Path(id): Path<String>| async move {
                    Json(json!({
                        "items": [{
                            "review_id": 1,
                            "creation_id": id,
                            "user_id": 77,
                            "author_display_name": "Alice",
                            "rating": 5,
                            "title": "Brilliant",
                            "body": "Crisp and insightful",
                            "created_at_ms": 1733500000000i64,
                            "updated_at_ms": 1733500000000i64
                        }],
                        "rating_avg": 5.0,
                        "rating_count": 1
                    }))
                })
                .post(|Path(id): Path<String>, Json(body): Json<Value>| async move {
                    (
                        StatusCode::CREATED,
                        Json(json!({
                            "review_id": 2,
                            "creation_id": id,
                            "user_id": 77,
                            "author_display_name": "Alice",
                            "rating": body["rating"],
                            "title": body.get("title").cloned().unwrap_or(Value::Null),
                            "body": body["body"],
                            "created_at_ms": 1733500000010i64,
                            "updated_at_ms": 1733500000010i64
                        })),
                    )
                }),
            )
            .route(
                "/api/v1/catalog/{id}/scores",
                post(|Path(id): Path<String>, Json(body): Json<Value>| async move {
                    Json(json!({
                        "rank": 1,
                        "creation_id": id,
                        "user_id": 77,
                        "display_name": "Alice",
                        "score": body["score"],
                        "achieved_at_ms": 1733500000020i64
                    }))
                }),
            )
            .route(
                "/api/v1/catalog/{id}/leaderboard",
                get(|Path(id): Path<String>| async move {
                    Json(json!({
                        "items": [{
                            "rank": 1,
                            "creation_id": id,
                            "user_id": 77,
                            "display_name": "Alice",
                            "score": 1850,
                            "achieved_at_ms": 1733500000020i64
                        }]
                    }))
                }),
            )
            .route(
                "/api/v1/creations",
                post(|Json(body): Json<Value>| async move {
                    (
                        StatusCode::CREATED,
                        Json(json!({
                            "creation_id": "cr_user_501",
                            "owner_user_id": 77,
                            "kind": body["kind"],
                            "title": body["title"],
                            "summary": body.get("summary").cloned().unwrap_or_else(|| json!("Draft summary")),
                            "author_display_name": "Alice",
                            "review_status": "draft",
                            "visibility": "private",
                            "cloud_revision": 1
                        })),
                    )
                }),
            )
            .route(
                "/api/v1/creations/my",
                get(|| async {
                    Json(json!({
                        "items": [{
                            "creation_id": "cr_user_501",
                            "owner_user_id": 77,
                            "kind": "book",
                            "title": "My Field Notes",
                            "summary": "Cloud synced creation",
                            "author_display_name": "Alice",
                            "review_status": "draft",
                            "visibility": "private",
                            "cloud_revision": 2
                        }],
                        "latest_revision": 2
                    }))
                }),
            )
            .route(
                "/api/v1/creations/sync",
                get(|| async { Json(json!({ "latest_revision": 2, "items": [] })) }),
            )
            .route(
                "/api/v1/creations/{id}",
                get(|Path(id): Path<String>| async move {
                    Json(json!({
                        "creation_id": id,
                        "owner_user_id": 77,
                        "kind": "book",
                        "title": "My Field Notes",
                        "summary": "Cloud synced creation",
                        "author_display_name": "Alice",
                        "review_status": "draft",
                        "cloud_revision": 2
                    }))
                })
                .put(|Path(id): Path<String>, Json(body): Json<Value>| async move {
                    Json(json!({
                        "creation_id": id,
                        "owner_user_id": 77,
                        "kind": "book",
                        "title": body.get("title").cloned().unwrap_or_else(|| json!("Updated Notes")),
                        "summary": "Updated summary",
                        "author_display_name": "Alice",
                        "review_status": "draft",
                        "cloud_revision": 3
                    }))
                })
                .delete(|Path(id): Path<String>| async move {
                    Json(json!({
                        "creation_id": id,
                        "kind": "book",
                        "review_status": "unpublished",
                        "cloud_revision": 4,
                        "deleted_at_ms": 1733500000999i64
                    }))
                }),
            )
            .route(
                "/api/v1/creations/{id}/submit-review",
                post(|Path(id): Path<String>| async move {
                    Json(json!({
                        "creation": {
                            "creation_id": id,
                            "owner_user_id": 77,
                            "kind": "book",
                            "title": "Updated Notes",
                            "review_status": "pending_review",
                            "cloud_revision": 4
                        },
                        "validation_errors": []
                    }))
                }),
            )
            .route(
                "/api/v1/creations/{id}/audit",
                get(|Path(id): Path<String>| async move {
                    Json(json!({
                        "items": [{
                            "audit_id": 10,
                            "creation_id": id,
                            "actor_user_id": 77,
                            "from_status": "draft",
                            "to_status": "pending_review",
                            "action": "submit_review",
                            "created_at_ms": 1733500000500i64
                        }]
                    }))
                }),
            );

        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = listener.local_addr().unwrap();
        let (tx, rx) = oneshot::channel::<()>();
        tokio::spawn(async move {
            axum::serve(listener, app)
                .with_graceful_shutdown(async {
                    let _ = rx.await;
                })
                .await
                .unwrap();
        });
        (addr, tx)
    });

    let server_url = format!("http://{addr}");
    let handle = create_test_host(dir.path().to_str().unwrap(), &server_url);

    unsafe {
        // Drain any initial session events
        let _ = poll_events(handle, 64, 0);

        // Catalog category reads
        let books = dispatch(handle, &json!({ "id": "k1", "method": "catalog.books", "params": {} }));
        assert_eq!(books["result"]["items"][0]["creation_id"], "book_lotus_1");

        let music = dispatch(handle, &json!({ "id": "k2", "method": "catalog.music", "params": {} }));
        assert_eq!(music["result"]["items"][0]["creation_id"], "music_zen_1");

        let games = dispatch(handle, &json!({ "id": "k3", "method": "catalog.games", "params": {} }));
        assert_eq!(games["result"]["items"][0]["creation_id"], "game_go_1");

        let apps = dispatch(handle, &json!({ "id": "k4", "method": "catalog.appstore", "params": {} }));
        assert_eq!(apps["result"]["mini_apps"][0]["bot_username"], "GlobalDharmaBot");

        let market = dispatch(handle, &json!({ "id": "k5", "method": "catalog.marketplace", "params": {} }));
        assert_eq!(market["result"]["apps"][0]["appId"], "connector:github");

        // Catalog mutations emit EVENT_PUBLIC_CATALOG_CHANGED
        let state_res = dispatch(
            handle,
            &json!({
                "id": "k6",
                "method": "catalog.upsertState",
                "params": { "id": "book_lotus_1", "in_library": true, "favorite": true, "progress_percent": 65.5 }
            }),
        );
        assert_eq!(state_res["ok"], true);
        assert_eq!(state_res["result"]["progress_percent"], 65.5);

        let bad_rating = dispatch(
            handle,
            &json!({ "id": "k7", "method": "catalog.createReview", "params": { "id": "book_lotus_1", "rating": 6, "body": "Out of range" } }),
        );
        assert_eq!(bad_rating["ok"], false);
        assert_eq!(bad_rating["error"]["code"], "invalid_arguments");

        let rev_res = dispatch(
            handle,
            &json!({ "id": "k8", "method": "catalog.createReview", "params": { "id": "book_lotus_1", "rating": 5, "title": "Loved it", "body": "Very clean" } }),
        );
        assert_eq!(rev_res["ok"], true);

        let score_res = dispatch(
            handle,
            &json!({ "id": "k9", "method": "catalog.submitScore", "params": { "id": "game_go_1", "score": 1850 } }),
        );
        assert_eq!(score_res["result"]["score"], 1850);

        let lb = dispatch(handle, &json!({ "id": "k10", "method": "catalog.leaderboard", "params": { "id": "game_go_1" } }));
        assert_eq!(lb["result"]["items"][0]["rank"], 1);

        let catalog_events = poll_events(handle, 64, 50);
        let pub_catalog_count = catalog_events
            .iter()
            .filter(|e| e["type"] == "publicCatalogChanged")
            .count();
        assert!(
            pub_catalog_count >= 3,
            "expected >= 3 publicCatalogChanged events, got {pub_catalog_count}: {catalog_events:?}"
        );

        // Creations lifecycle mutations emit EVENT_USER_CREATION_CHANGED
        let cr_create = dispatch(
            handle,
            &json!({
                "id": "m1",
                "method": "creations.create",
                "params": { "kind": "book", "title": "My Field Notes", "summary": "Draft notes" }
            }),
        );
        assert_eq!(cr_create["result"]["creation_id"], "cr_user_501");

        let cr_list = dispatch(handle, &json!({ "id": "m2", "method": "creations.listMy", "params": {} }));
        assert_eq!(cr_list["result"]["items"][0]["creation_id"], "cr_user_501");

        let cr_upd = dispatch(
            handle,
            &json!({ "id": "m3", "method": "creations.update", "params": { "id": "cr_user_501", "title": "Updated Notes", "expected_revision": 2 } }),
        );
        assert_eq!(cr_upd["result"]["cloud_revision"], 3);

        let cr_pub = dispatch(
            handle,
            &json!({ "id": "m4", "method": "creations.submitReview", "params": { "id": "cr_user_501", "visibility": "public" } }),
        );
        assert_eq!(cr_pub["result"]["creation"]["review_status"], "pending_review");

        let cr_audit = dispatch(handle, &json!({ "id": "m5", "method": "creations.audit", "params": { "id": "cr_user_501" } }));
        assert_eq!(cr_audit["result"]["items"][0]["to_status"], "pending_review");

        let cr_del = dispatch(handle, &json!({ "id": "m6", "method": "creations.delete", "params": { "id": "cr_user_501" } }));
        assert_eq!(cr_del["ok"], true);

        let creation_events = poll_events(handle, 64, 50);
        let user_creation_count = creation_events
            .iter()
            .filter(|e| e["type"] == "userCreationChanged")
            .count();
        assert!(
            user_creation_count >= 4,
            "expected >= 4 userCreationChanged events, got {user_creation_count}: {creation_events:?}"
        );
    }

    unsafe { fabushi_host_destroy(handle) };
    let _ = shutdown_tx.send(());
}

#[test]
fn test_v271_community_and_catalog_offline_cache_reads_and_logout_wipe() {
    let dir = tempdir().unwrap();

    let rt = tokio::runtime::Builder::new_multi_thread()
        .worker_threads(2)
        .enable_all()
        .build()
        .unwrap();

    let (addr, shutdown_tx) = rt.block_on(async {
        let app = Router::new()
            .route(
                "/api/v1/community/feed",
                get(|| async {
                    Json(json!({
                        "items": [{
                            "post": {
                                "post_id": "cached_post_9",
                                "author_actor_id": "u:77",
                                "author_handle": "alice_community",
                                "author_display_name": "Alice",
                                "body": "Cached community post for offline reading",
                                "score": 19
                            }
                        }]
                    }))
                }),
            )
            .route(
                "/api/v1/catalog/books",
                get(|| async {
                    Json(json!({
                        "items": [{
                            "creation_id": "cached_book_9",
                            "owner_user_id": 77,
                            "kind": "book",
                            "title": "Offline Survival Guide",
                            "summary": "Available from account-scoped SQLite cache",
                            "author_display_name": "Alice"
                        }],
                        "total": 1
                    }))
                }),
            );

        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = listener.local_addr().unwrap();
        let (tx, rx) = oneshot::channel::<()>();
        tokio::spawn(async move {
            axum::serve(listener, app)
                .with_graceful_shutdown(async {
                    let _ = rx.await;
                })
                .await
                .unwrap();
        });
        (addr, tx)
    });

    let server_url = format!("http://{addr}");
    let handle = create_test_host(dir.path().to_str().unwrap(), &server_url);

    unsafe {
        // 1. Online reads populate account-scoped v271_kv_cache
        let live_feed = dispatch(
            handle,
            &json!({ "id": "o1", "method": "community.feed", "params": { "tab": "discover" } }),
        );
        assert_eq!(live_feed["ok"], true);
        assert_eq!(live_feed["result"]["items"][0]["post"]["post_id"], "cached_post_9");

        let live_books = dispatch(
            handle,
            &json!({ "id": "o2", "method": "catalog.books", "params": {} }),
        );
        assert_eq!(live_books["ok"], true);
        assert_eq!(live_books["result"]["items"][0]["creation_id"], "cached_book_9");
    }

    // 2. Shut down server completely so TCP connects fail with retryable network_error
    let _ = shutdown_tx.send(());
    rt.shutdown_timeout(Duration::from_secs(2));

    unsafe {
        let offline_feed = dispatch(
            handle,
            &json!({ "id": "o3", "method": "community.feed", "params": { "tab": "discover" } }),
        );
        assert_eq!(offline_feed["ok"], true, "expected offline cache hit: {offline_feed}");
        assert_eq!(offline_feed["result"]["_cached"], true);
        assert_eq!(offline_feed["result"]["items"][0]["post"]["post_id"], "cached_post_9");

        let offline_books = dispatch(
            handle,
            &json!({ "id": "o4", "method": "catalog.books", "params": {} }),
        );
        assert_eq!(offline_books["ok"], true, "expected offline catalog cache hit: {offline_books}");
        assert_eq!(offline_books["result"]["_cached"], true);
        assert_eq!(offline_books["result"]["items"][0]["creation_id"], "cached_book_9");

        // 3. Clearing session wipes account-scoped v271_kv_cache (zero cross-account leak)
        let cleared = dispatch(handle, &json!({ "id": "o5", "method": "session.clearSession", "params": {} }));
        assert_eq!(cleared["ok"], true);

        let after_logout = dispatch(
            handle,
            &json!({ "id": "o6", "method": "catalog.books", "params": {} }),
        );
        assert_eq!(after_logout["ok"], false, "offline cache MUST be purged on clearSession");
        assert_eq!(after_logout["error"]["code"], "network_error");
    }

    unsafe { fabushi_host_destroy(handle) };
}
