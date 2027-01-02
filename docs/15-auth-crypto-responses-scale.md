# Auth flows, encryption, resilient responses, observability, and scale features

This chapter covers the second wave of platform features: authenticated encryption and encrypted database sessions, self-describing password hashes, password-reset/email-verification tokens, personal API tokens, RFC 9457 problem responses, SSE/compression/ETag/request-id/maintenance middleware, custom error pages, metrics and health probes, richer queues, cache locks/tags, CTE/subquery/full-text queries, route model binding, mailables, and database notifications.

## Encryption and encrypted sessions

`Encrypter` wraps AES-256-GCM (`std.crypto` is still pre-alpha/unaudited). Payloads are `"v1." + standard-base64(nonce || ciphertext || tag)` with a fresh 12-byte nonce per call:

```blood
let enc: Encrypter = Encrypter.from_app_key(APP_KEY)?   // "base64:..." decodes; other non-empty strings are BLAKE3-derived
let payload: str = enc.encrypt("secret value")?          // needs { std.sys.Random }
assert payload.starts_with("v1.")
assert enc.decrypt(payload.clone()) == .Some("secret value")
assert enc.decrypt(tampered_payload) is .None            // tampering/wrong key returns None
```

`Encrypter.from_bytes(key)` accepts 16- or 32-byte keys; `encrypt_hex_digest(value)` is an HMAC-SHA256 keyed digest helper.

The starter enables payload encryption for database/Redis session stores in `boot_app(settings)` with `Sessions.use_encryption(settings.app_key)` (values_json and flash_json become `v1.` AES-GCM ciphertext). To wire a custom session layer manually:

```blood
provide { sql.sqlite.Open(db_path, .{}), std.sys.Random.Live, Sessions.Database } {
    Sessions.configure("laravel_session", 86_400_000, true, "Lax")?
    Sessions.use_encryption(settings.app_key)     // APP_KEY / strong secret
    // begin/commit work unchanged
}
```

Rows written before encryption was enabled (or before an `APP_KEY` rotation) are treated as empty after enabling/changing the key, so users start fresh sessions; run `Sessions.gc` or clear old rows if you want to reclaim them immediately.

## Password hashing upgrades

`PasswordHasher` still defaults to PBKDF2-HMAC-SHA256 with 600,000 iterations and now supports:

```blood
let hasher: PasswordHasher = PasswordHasher.new().with_iterations(600_000)
let encoded: str = hasher.make(password)?                      // "pbkdf2_sha256$600000$<salt>$<hex>"
assert hasher.encoded_verify(password, encoded.clone())        // uses iterations/algorithm stored in the hash
assert !hasher.needs_rehash(encoded.clone())

let stronger: PasswordHasher = PasswordHasher.new().with_sha512()
if stronger.needs_rehash(encoded) {
    // re-hash on next successful login
    let next: str = stronger.make(password)?
}
```

`PasswordHasher.encoded_hash(password, salt)` encodes with an explicit salt, and `PasswordHasher.new_salt()` returns a random 16-byte hex salt. `needs_rehash` is true for malformed hashes, different algorithms, and outdated iteration counts.

## Password reset & email verification tokens

Prefer the stateful **`ActionTokens`** API for password reset and email verification: it stores only a BLAKE3 hash of a random `at_...` token, binds purpose/user/credential fingerprint (current password hash or email), invalidates older tokens, supports revocation, and consumes a token atomically exactly once:

```blood
let token: str = ActionTokens.issue(.PasswordReset, user_id, current_password_hash, now_ms, 3_600_000)?
// send /password/reset?token=$token to the user's email
if ActionTokens.consume(.PasswordReset, token, user_id, current_password_hash, now_ms)? {
    // update password; old tokens are revoked, credential change invalidates outstanding links
}
ActionTokens.revoke(user_id, .PasswordReset, now_ms)?
```

`ActionToken` remains available for stateless HMAC-SHA256 tokens bound to a purpose, user id, expiry, and application secret (not single-use):

```blood
let token: str = ActionToken.issue(.PasswordReset, user_id, APP_KEY, now_ms, 3_600_000)
// email link: SignedUrl.temporary("/reset?token=$token", APP_KEY, 3_600_000, now_ms)

let subject: Option<i64> = ActionToken.subject(.PasswordReset, token, APP_KEY, now_ms)
if ActionToken.verify(.PasswordReset, token, user_id, APP_KEY, now_ms) {
    // allow password change, then revoke sessions / rotate APP_KEY if compromised
}
```

Use `.EmailVerification` for verification links. Tokens are rejected after their expiry, for another purpose, or with a different secret.

The starter auth scaffolding uses these tokens for password reset (`/password/forgot`, `/password/reset`) and email verification (`/email/verify`). Registration is disabled by default (`ALLOW_REGISTRATION=false`; set `true` to enable sign-ups) and sends a verification link; `REQUIRE_EMAIL_VERIFICATION=true` blocks sign-in and treats any existing unverified session as a guest (clearing it on protected routes) until the account is verified, and `/email/verify/resend` issues a fresh link for unverified accounts. The profile page (`/profile`, also reachable at `/account`) shows verified/unverified status, lets the user change their password with the current password, and lets non-admin users delete their own account. Admin accounts cannot be deleted. Password reset and verification emails use percent-encoded token/email links and are sent with `Mail.try_send`, so SMTP failures are logged and reported instead of being silently ignored. Password changes/resets/deletion invalidate other active sessions and revoke personal API tokens, and logout revokes the user's remember-me cookies.

## Personal API tokens

`ApiTokens` stores BLAKE3 hashes of random `lb_<64 hex>` bearer tokens in the `api_tokens` table (migration reserved version `900005`):

```blood
let issued: IssuedApiToken = ApiTokens.issue(7, "cli", ["posts:read", "posts:write"], now_ms, .Some(86_400_000))?
// show issued.token once; only its hash is stored

let .Some(token) = ApiTokens.verify(bearer_plaintext, now_ms)? else { /* 401 */ }
assert token.user_id == 7
assert ApiTokens.can(token, "posts:read")        // also supports "*", "posts:*", "*:read"

// In a handler (needs sql.Db):
match ApiTokens.authorize(req, "posts:write", now_ms)? {
    .Ok(token) => { /* handle request */ },
    .Err(res) => return res,                    // 401 with WWW-Authenticate or 403
}
```

Other operations: `ApiTokens.authenticate(req, now_ms)`, `ApiTokens.find(id)`, `ApiTokens.revoke(id, now_ms)`, `ApiTokens.revoke_all(user_id, now_ms)`, `ApiTokens.for_user(user_id)`, `ApiToken.is_expired(token, now_ms)`.

## Resilient HTTP responses

**Problem details (RFC 9457):**

```blood
Response.problem(422, "Unprocessable Content", "email is invalid")
// Content-Type: application/problem+json
// {"type":"about:blank","title":"Unprocessable Content","status":422,"detail":"email is invalid"}
```

**Server-Sent Events:** `sse_event(event, data)` formats frames (splitting multi-line data into `data:` lines), `sse_comment(text)` formats keep-alive comments, and `Response.sse(body)` sets `Content-Type: text/event-stream`, `Cache-Control: no-cache`, and `X-Accel-Buffering: no`.

**ETag / conditional GET:** `Response.with_etag()` computes a strong BLAKE3 ETag; `Response.conditional(req)` returns `304 Not Modified` with an empty body when `If-None-Match` matches.

**Compression:** `Middleware.Compress(CompressConfig { min_bytes: 1024 })` gzips compressible 200 responses when the request sends `Accept-Encoding: gzip`, setting `Content-Encoding: gzip` and `Vary: Accept-Encoding`.

**Request IDs:** `Middleware.RequestId(RequestIdConfig { header: "X-Request-Id" })` echoes a valid incoming id or uses `req.request_id` (generated from method/path/time when absent); `Application.dispatch` includes `request_id=<id>` in its access log line.

**Maintenance mode:** `Middleware.Maintenance(MaintenanceConfig { enabled: true, retry_after_secs: 60, allow_paths: ["/health", "/status*"] })` answers blocked requests with `503`, `Retry-After`, and `Cache-Control: no-store`.

**Custom error pages and problem JSON:**

```blood
let pages: ErrorPages = ErrorPages.new()
    .html(404, "<h1>:status</h1><p>:message</p><code>:path</code>")
    .html(500, "<h1>Something went wrong</h1>")
    .with_problem_details()
let app: Application<()> = Application.new().with_error_pages(pages)
```

`:status`, `:message`, and `:path` are HTML-escaped. With `.with_problem_details()`, JSON requests get `application/problem+json` for 404/405/500 answers; otherwise the `{ "error", "status" }` envelope is kept. Call `Application.new().with_error_pages(pages)` before registering routes (the builder consumes the app).

## Observability and health

**Metrics:** `Metrics` is a small Prometheus-text registry:

```blood
let metrics: Metrics = Metrics.new()
metrics.inc("http_requests_total", 1)
metrics.gauge("queue_pending", 7)
metrics.observe("request_ms", 12)
let body: str = Metrics.render(metrics)
let res: Response = Metrics.response(metrics)   // text/plain; version=0.0.4
```

Render counters, gauges, and `_count`/`_sum`/`_min`/`_max` summary series from a `/metrics` route.

**Debug panel:** `DebugPanel.render(records, queries)` / `DebugPanel.response(...)` render escaped HTML tables of `RequestRecord { method, path, status, elapsed_ms, request_id }` and SQL strings.

**Health probes:** `Health.live()` returns `200 {"status":"ok","checks":{}}`; `Health.ready()` runs `SELECT 1` and returns `200` or `503` with `checks.database` set to `"ok"`/`"error"`.

## Queue upgrades

Both `Queue` and `DatabaseQueue` now support:

- **Priorities:** `dispatch_priority(job, priority, now_ms)`; higher priority runs first, ties keep insertion order (`Queue.peek_due(q, now_ms)` previews the order without running).
- **Exponential backoff:** `set_backoff_exponential(true)` uses `backoff_ms * 2^(attempt-1)` instead of linear `backoff_ms * attempt`; `retry_delay_ms(base, attempt, exponential)` is public for tests.
- **Unique jobs:** `dispatch_unique(job, key, now_ms)` returns `None` while a pending job with the same key exists; the key is released when the job finishes/fails/clears.
- **Batches:** `dispatch_batch(jobs, now_ms)` returns the ids in order.

`DatabaseQueue` stores `priority` and `unique_key` via migration `900007`, which is applied automatically by `DatabaseQueue.new` and `DatabaseQueue.open`.

### Worker loops and daemons

`WorkerConfig { sleep_ms, max_iterations, duration_ms, stop_when_empty }` configures worker loops; with defaults (`sleep_ms = 500`, zero limits, `stop_when_empty = false`) the loop runs until the process stops, suitable for systemd/supervisor or a `blood run` command:

```blood
let worker: WorkerConfig = WorkerConfig { sleep_ms: 500 }
let report: WorkReport = queue.work_loop(worker)          // stored pure handler: DatabaseQueue/RedisQueue/SqsQueue/Queue
let effect_report: WorkReport = queue.work_loop_with(worker, handle_job)  // handler needs { Log, Mail, ... }
// aliases: queue.daemon(worker), queue.daemon_with(worker, handle_job)
// tests: WorkerConfig { sleep_ms: 0, stop_when_empty: true } or max_iterations/duration_ms
```

`Queue.work_loop`/`Queue.daemon` (memory), `DatabaseQueue.work_loop`/`daemon`, `RedisQueue.work_loop`/`daemon`, and `SqsQueue.work_loop`/`daemon` accumulate each tick's `WorkReport` with `WorkReport.merge`; the `*_with` variants accept a named function or inline closure that may use services (`Log`, `Mail`, `sql.Db`, ...) supplied by the caller. `std.sys.Clock` drives `worker_now_ms()`/`worker_sleep_ms()`; in production use one process per loop and let a supervisor restart it.

## Cache upgrades

New `CacheStore` service methods (available on `CacheStore.Memory` and `CacheStore.Database`):

```blood
let value: str = CacheStore.remember("settings", .Some(60_000), now_ms, load_settings)?
let created: bool = CacheStore.add("once", "1", .Some(60_000), now_ms)?
let locked: bool = CacheStore.lock_acquire("job:42", "worker-a", 30_000, now_ms)?
let released: bool = CacheStore.lock_release("job:42", "worker-a", now_ms)?
CacheStore.put_tagged("posts:1", "posts", "cached", .Some(60_000), now_ms)?
let flushed: u64 = CacheStore.flush_tag("posts", now_ms)?
```

`remember` loads through a `() -> str` closure/function. Locks are per-key ownership tokens with TTL; tags are tracked through an index key so `flush_tag` evicts every key registered under a tag. The pure `Cache` type adds the matching `add`, `remember`, `put_tagged`, `flush_tag`, and `tag_keys` functions.

## Query builder: CTEs, subqueries, full-text, and chunks

```blood
let published: QueryBuilder = QueryBuilder.table("posts").select(["user_id"]).where_eq("published", sql.bool(true))

let rows: Vec<User> = QueryBuilder.table("users")
    .with_cte("published_authors", published)
    .where_in_subquery("id", QueryBuilder.table("published_authors").select(["user_id"]))
    .get()?

QueryBuilder.table("users").where_exists(QueryBuilder.table("posts").select(["posts.id"]).where_eq("user_id", sql.int(1)))
QueryBuilder.table("users").where_not_exists(subquery)
// Correlated column-to-column predicates inside the subquery:
QueryBuilder.table("users").where_exists(
    QueryBuilder.table("posts")
        .where_column_eq("posts.user_id", "users.id")
        .where_eq("published", sql.bool(true)),
)
QueryBuilder.table("users").where_exists(
    QueryBuilder.table("posts").where_column_gt("posts.views", "users.min_views"),
)
let in_sub: Vec<User> = QueryBuilder.table("users")
    .where_in_subquery(
        "id",
        QueryBuilder.table("posts")
            .select(["posts.user_id"])
            .where_column_eq("posts.user_id", "users.id"),
    )
    .get()?
// Also: where_column, where_column_ne/gt/gte/lt/lte, or_where_column_eq/ne,
// and the WhereBuilder equivalents inside where_any/where_all.
QueryBuilder.table("users").where_not_in_subquery("id", subquery)

// dialect-aware search: SQLite LIKE across columns, PostgreSQL to_tsvector/plainto_tsquery,
// MySQL MATCH ... AGAINST (... IN NATURAL LANGUAGE MODE)
let matches: Vec<Post> = QueryBuilder.table("posts")
    .where_full_text(["title", "body"], "blood")
    .get()?

// page through results without loading everything; body returns false to stop early
let delivered: u64 = QueryBuilder.table("posts").order_by_asc("id").chunk<Post>(100, { batch => true })?
```

CTEs render before `SELECT`/`count`/`exists` with their parameters first; subqueries are validated and bound in order. Correlated predicates compare two quoted columns (`"posts"."user_id" = "users"."id"`); bsqlite 0.0.30 executes equality correlations in `EXISTS`/`IN`, while correlated `<`/`>`/`<=`/`>=` comparisons compile for every dialect and execute on PostgreSQL/MySQL (a known bsqlite limitation).

## Route model binding

`RouteBinding` turns `/{post}` parameters into rows with optional parent scoping:

```blood
routes.get("/posts/{post}", show_post)   // show_post receives Request with param "post"

pub fn show_post(req: Request) -> Response needs { sql.Db } fails { sql.Error } {
    let .Some(post) = RouteBinding.find(req, "post", post_repo())? else {
        return Response.not_found()
    }
    // scoped: only the user's own post is found, otherwise 404
    let .Some(mine) = RouteBinding.find_scoped(req, "post", post_repo(), "user_id", sql.int(user_id))? else {
        return Response.not_found()
    }
    Response.json(200, post)
}
```

Helpers: `RouteBinding.param`, `id_u64`, `id_i64`, `find`, and `find_scoped`. Soft-deletable repositories filter trashed rows in `find_scoped` as well.

## Mailables and notifications

**Mailables** render a view template into an HTML `MailMessage`:

```blood
let mailable: Mailable = Mailable.new("app@example.test", "ada@example.test", "Welcome")
    .view("Hello {{ name }}", Input.from_pairs([("name", "Ada")]))
    .with_data("name", "Ada")   // with_data mutates; returns nothing
let message: MailMessage = mailable.render()
mailable.send()                 // needs { Mail }
```

**Notifications** support mail and a database inbox (table migration reserved version `900006`):

```blood
let n: Notification = Notification.new("Welcome", "Your account is ready")
    .with_level("success")
    .with_action("/dashboard", "Open dashboard")
Notifications.send_mail(n, "app@example.test", "ada@example.test")     // needs { Mail }
let id: i64 = Notifications.push(user_id, n, now_ms)?                  // needs sql.Db
let unread: Vec<StoredNotification> = Notifications.for_user(user_id, true)?
let count: u64 = Notifications.unread_count(user_id)?
assert Notifications.mark_read(id, now_ms)?
```

`Notification.to_mail(from, to)` builds the plain-text message; `StoredNotification.notification()` restores the notification value from an inbox row.

## Real SMTP transport

`SmtpConfig` configures host, port, credentials, sender, and encryption (`None`, `StartTls`, or implicit `Tls`), and `Mail.Smtp` is the real SMTP mail layer:

```blood
let smtp: SmtpConfig = SmtpConfig.from_config(config)
    .with_credentials("user", "secret")
    .with_encryption(.StartTls)
    .with_from("app@example.test")

provide {
    std.sys.Host,
    crypto.Unaudited,
    tls.Unaudited,
    Log.File("storage/logs/laravel.log"),
    Mail.Smtp(smtp),
} {
    // Mail.send(MailMessage.new(...)) delivers over SMTP
    let outcome: Result<(), SmtpError> = Mail.try_send(message)
}
```

`Smtp.send(config, message)` runs the full conversation: `220` greeting, `EHLO`, `STARTTLS` or implicit TLS, `AUTH PLAIN`/`LOGIN`, `MAIL FROM`, one `RCPT TO` per To/Cc/Bcc recipient, dot-stuffed `DATA`, and `QUIT`; failures surface as `SmtpError`. `Mail.send` stays infallible for compatibility (it ignores a delivery failure); use `Mail.try_send` when you need the error. `Mail.Configured(SmtpConfig, mailer)` chooses `Log.info` for `MAIL_MAILER=log` and SMTP otherwise; the starter uses it (default `log` in `local`/`testing`, `smtp` elsewhere, and `log` is rejected in production). Pure helpers for tests: `smtp_envelope`, `smtp_data`, `smtp_parse_reply`, `smtp_parse_capabilities`, `smtp_auth_plain`, `smtp_auth_login_step`, and `smtp_address`.

## Redis, S3, and SQS drivers

**Redis:** `RedisConfig` (host/port/username/password/database/TLS) and `Redis.command(config, args)` implement RESP2 over TCP or TLS with `AUTH` and `SELECT`; `redis_encode_command`/`redis_decode_reply` encode and decode replies (simple, error, integer, bulk, and arrays) without a network.

```blood
let redis: RedisConfig = RedisConfig.from_config(config).with_password("default", "secret")
provide { std.sys.Host, crypto.Unaudited, tls.Unaudited, CacheStore.Redis(redis.clone()), Sessions.Redis(redis.clone()) } { ... }
let queue: RedisQueue<Job> = RedisQueue.open(redis, "jobs")
// dispatch jobs, then drain with an effect-capable handler:
let _: WorkReport = queue.work_with(now_ms, handle_job)?
```

`CacheStore.Redis` stores cache keys under the `laravel:cache:` prefix with `SET`/`GET`/`DEL`/`INCRBY`; `flush`/`len` only affect that prefix, and the service's advanced methods (`remember`, locks, tags) are preserved. `Sessions.Redis` stores sessions at `laravel_session:<id>` with a TTL and optional encryption. `RedisQueue<J>` persists JSON envelopes in `<prefix>:jobs`/`:failed` lists and provides `dispatch`, `later`, `dispatch_priority`, `dispatch_unique`, `work`, `pending`, `failed`, `retry_failed`, and `clear`.

**S3:** `S3Config` + `S3Disk.new(config)` implement S3-compatible object storage. `put`/`put_text`, `get`/`get_text`, `exists`, `delete`, `public_url`, and `presigned_get` use `HttpTransport` (`Fake` in tests, `Live` in production) with AWS SigV4 signing (`aws_sign_v4`, `aws_presign_v4`, `aws_uri_encode`, `aws_canonical_query`, `aws_dates`):

```blood
let disk: S3Disk = S3Disk.new(S3Config.from_config(config))
provide { std.sys.Host, crypto.Unaudited, tls.Unaudited, http.Client.Host, HttpTransport.Live } {
    disk.put_text("invoices/1.txt", "ok")?
    let body: Option<str> = disk.get_text("invoices/1.txt")?
    let link: Option<str> = disk.presigned_get("invoices/1.txt", 600, now_secs)
}
```

**SQS:** `SqsConfig` and `Sqs.send`, `Sqs.receive`, `Sqs.delete`, `Sqs.change_visibility`, `Sqs.approximate_count`, and `Sqs.purge` speak the SQS JSON protocol (`X-Amz-Target: AmazonSQS.*`) signed with SigV4 over `HttpTransport`. `SqsQueue<J>` wraps the job-handler contract with retries/backoff and deletes or reschedules messages; each body is an `SqsEnvelope` carrying `job_json` and `attempts`.

## WebSocket broadcasting

`Broadcast` (`Broadcast.Memory` by default) tracks per-channel subscriptions and per-connection message queues; `BroadcastHub` is the pure version for unit tests:

```blood
provide { Broadcast.Memory } {
    Broadcast.subscribe("chat", "conn-1")
    Broadcast.publish("chat", "message", "hello")
    let messages: Vec<BroadcastMessage> = Broadcast.drain("conn-1")
    let frame: Vec<u8> = WebSocket.broadcast_frame(messages[0])
    // clients can send {"action":"subscribe","channel":"chat"}
    Broadcast.handle_client("conn-1", client_text)
}
```

`WebSocket` validates upgrade requests (`is_upgrade`, `handshake_response` with `101` and `Sec-WebSocket-Accept`, `upgrade_response` with `426`/`400`), encodes RFC 6455 frames (`text_frame`, `client_text_frame`, `binary_frame`, `ping_frame`, `pong_frame`, `close_frame`, `encode_frame`, `encode_client_frame`), and decodes frames (`decode_frame` -> `WebSocketDecode`). `Broadcast.handle_client` understands JSON `subscribe`, `unsubscribe`, and `publish` commands. The hub opens no sockets: use it from an `http.Exchange`/`StreamApp` upgrade route that pumps `Broadcast.drain` as frames; `WebSocket.broadcast_frames` concatenates several ready-to-write frames.

### External Reverb / Pusher server

To scale WebSocket connections outside the app process, configure `BroadcastConfig` and use the `Broadcast.Reverb` layer (compatible with Laravel Reverb and the Pusher protocol):

```blood
let broadcast_config: BroadcastConfig = BroadcastConfig.from_config(config)
    .with_endpoint("reverb.example.test", 443, "https")
// with BROADCAST_CONNECTION=reverb and REVERB_APP_ID/KEY/SECRET/HOST/PORT/SCHEME in .env:
provide {
    std.sys.Host,
    crypto.Unaudited,
    tls.Unaudited,
    http.Client.Host,
    HttpTransport.Live,
    Broadcast.Reverb(broadcast_config),
} {
    Broadcast.publish("chat", "message", "hello")
    // or propagate errors: Broadcast.try_publish(...) -> Result<(), BroadcastError>
}
let browser_ws: str = BroadcastConfig.websocket_url(broadcast_config) // ws(s)://.../app/<key>?protocol=7...
let auth: BroadcastAuth = Reverb.channel_auth(broadcast_config, socket_id, "private-chat")
let presence: BroadcastAuth = Reverb.presence_auth(
    broadcast_config,
    socket_id,
    "presence-room",
    Reverb.presence_channel_data("42", "{\"name\":\"Ada\"}"),
) // expose auth/channel_data from /broadcasting/auth
```

`Reverb.publish_request`/`publish_request_many` build the signed `POST /apps/<app_id>/events` request (`auth_key`, `auth_timestamp`, `auth_version=1.0`, `body_md5`, `auth_signature`), and `Reverb.publish_at` accepts a deterministic timestamp for `HttpTransport.Fake` tests. `BroadcastConfig.from_config` reads `BROADCAST_CONNECTION`, `REVERB_*` (with `PUSHER_*` aliases), `BROADCAST_PATH_PREFIX`, and `BROADCAST_TIMEOUT_MS`; `BroadcastConfig.events_url`/`base_url`/`websocket_url` generate URLs. `Broadcast.Reverb` keeps no local subscriptions: connections, channels, and authorization live in the external server. It snapshots its configuration into owned immutable state, so wiring it alongside `HttpTransport.Live` and `app.Http`/`app.AppActions` passes `blood build --release` worker-access checks in HTTP apps (the starter's worker pool can publish from handlers safely).

## Known limits

`work_loop`/`daemon` loops do not include a process supervisor: run them under systemd/supervisor or a `blood run` command. The local hub opens no sockets itself (it needs an `http.Exchange`/`StreamApp` upgrade route), and on SQLite/bsqlite 0.0.30 `<`/`>` subquery correlations require PostgreSQL/MySQL for live execution.
