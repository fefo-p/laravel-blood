# 10 — Services, cache, queue, mail, events, and logging

This chapter covers the supporting services available to controllers and helpers.

## CacheStore

The `laravel.CacheStore` service stores string values with optional TTL. Time is always explicit (`now_ms`) so tests are deterministic.

```blood
let now: u64 = now_ms()   // Unix epoch milliseconds from the wall clock

laravel.CacheStore.put("stats:projects", "12", .Some(15_000), now)?  // 15s TTL
laravel.CacheStore.forever("site:tagline", "Plan work. Ship with clarity.")?
let cached: Option<str> = laravel.CacheStore.get("stats:projects", now)?
let exists: bool = laravel.CacheStore.has("stats:projects", now)?
let hits: i64 = laravel.CacheStore.increment("api:requests", 1, now)?
let removed: bool = laravel.CacheStore.forget("stats:projects")?
laravel.CacheStore.flush()?
let size: u64 = laravel.CacheStore.len()?
let expired: u64 = laravel.CacheStore.gc(now)?
```

- Production uses `CacheStore.Database` (`cache_entries` table, migration 900002 auto-applied at boot); tests use `CacheStore.Memory`.
- All operations declare `fails { sql.Error }`; callers use `?` or handle errors.
- Cache JSON or simple strings; decode with `std.json.decode<T>(text)` inside `try`/`catch` when the cached shape might change (see Helix `dashboard_stats`).
- Invalidate keys when writes change the computed value. Do not cache per-user secrets unless the key includes the user id.
- `.Memory` layers are shared via `Shared<Mutex<...>>` within one `provide` scope and reset per test/process.

## Queue and DatabaseQueue

`laravel.Queue<J>` is an in-memory FIFO queue with delayed dispatch, retries, and failed-job inspection. `laravel.DatabaseQueue<J>` persists jobs as JSON rows in `queue_jobs` (migration 900003, auto-applied by `DatabaseQueue.new` and `DatabaseQueue.open`). Use `DatabaseQueue` in production, or `RedisQueue`/`SqsQueue` (Chapter 15) for Redis or SQS.

```blood
@derive(std.Json, Eq, Show)
pub struct TaskNotification {
    pub task_id: u64,
    pub project_id: u64,
    pub title: str,
}

fn handle_notification(job: TaskNotification, _attempt: u64) -> laravel.JobResult needs { laravel.Log } {
    laravel.Log.info("notify task ${job.task_id}: ${job.title}")
    .Done
}

pub fn enqueue(task: TaskNotification, now_ms: u64) -> () needs { sql.Db } fails { sql.Error } {
    let queue: laravel.DatabaseQueue<TaskNotification> = laravel.DatabaseQueue.open()?
    queue.set_max_attempts(3)
    queue.set_backoff_ms(1_000)
    let _id: i64 = queue.dispatch(task, now_ms)?
}

pub fn drain(now_ms: u64) -> laravel.WorkReport needs { sql.Db, laravel.Log } fails { sql.Error } {
    let queue: laravel.DatabaseQueue<TaskNotification> = laravel.DatabaseQueue.open()?
    queue.work_with(now_ms, handle_notification)?
}
```

- Handler signature: `(J, u64) -> JobResult` (or a plain `fn(J, u64) -> JobResult`) where attempt starts at 1. Return `.Done`, `.Retry(reason)` (retried until `max_attempts`, waiting `backoff_ms * attempt` ms), or `.Fail(reason)`.
- Effect-capable handlers: a stored `fn` cannot carry ambient services, so `new(handler)` only stores pure named handlers. Use `open()` (no stored handler, applies migrations) with `work_with(now_ms, handler)` when the handler needs `Log`, `Mail`, `sql.Db`, etc. The callback is supplied at the call site, so its effects belong to the caller's `needs` (see `drain` above). Inline closures work too: `queue.work_with(now_ms, { job, attempt => ... })`.
- `dispatch(job, now_ms)` runs immediately (available now); `later(job, delay_ms, now_ms)` schedules; `pending()`, `failed_count()`, `failed()`, `retry_failed(now_ms)`, `work(now_ms)`, `clear()`.
- `WorkReport { processed, succeeded, released, failed }`.
- In-memory `Queue` has the same handler/retry semantics plus `work_until_empty(q, now)` and `work_for(q, start, duration, tick)` for simulated time, and their `_with` variants (`work_until_empty_with`, `work_for_with`) for effect-capable handlers; tests cover both drivers.
- A request/controller action should enqueue work and let a worker process drain it. Use `queue.work(now_ms)`/`work_with(now_ms, handler)` in a loop or the `Queue.work_loop`/`DatabaseQueue.work_loop`/`RedisQueue.work_loop`/`SqsQueue.work_loop` daemons (or their `work_loop_with(config, handler)` variants for effect-capable handlers) with `WorkerConfig` (Chapter 15); run them as a supervised process (systemd/supervisor or `blood run`).

All four drivers (`Queue`, `DatabaseQueue`, `RedisQueue`, `SqsQueue`) expose the same `open()` + `work_with(now, handler)` and `work_loop_with(config, handler)`/`daemon_with(config, handler)` APIs.

## Mail

`laravel.Mail` is a service:

```blood
pub fn notify_task(task: Task, recipient: str) -> () needs { laravel.Mail } {
    let subject: str = "New task: ${task.title}"
    let body: str = "Task #${task.id} was added to project #${task.project_id}."
    laravel.Mail.send(
        laravel.MailMessage.new("noreply@example.com", recipient, subject).text(body)
    )
}
```

`MailMessage` supports `.text(body)`, `.html(body)` (both render `multipart/alternative`), `.cc`, `.bcc`, `.reply_to`, and optional `.with_date` / `.with_message_id` header overrides. `render()` generates an RFC 5322 UTC `Date` and a unique `<random@from-domain>` `Message-ID` when not supplied. Header values are sanitized against CR/LF injection. `send`, `len`, `is_empty`, `messages`, `last`, `clear` are service operations.

Layers: `Mail.Memory` keeps an in-memory outbox for tests (`Mail.len()`, `Mail.last()`, `Mail.messages()`); `Mail.Log` renders each message through `Log.info` and keeps no outbox; `Mail.Smtp(SmtpConfig)` delivers over real SMTP with TLS/STARTTLS, authentication; and `Mail.Configured(SmtpConfig, mailer)` selects between `log` and `smtp` at runtime. The starter wires `Mail.Configured` from `MAIL_MAILER`: `log` is the default in `local`/`testing` (rendered to `storage/logs/laravel.log` so password-reset and verification links are visible without an SMTP server), `smtp` is the default elsewhere, and production rejects `MAIL_MAILER=log`. Use `Mail.try_send` to propagate `SmtpError` (Chapter 15).

## Notifications

Notifications fan out to one or more channels, configured globally through
`NOTIFICATION_CHANNELS` (comma-separated; default `mail,database`) or per notification with
`Notification.via([...])`. Built-in channels are `mail` (alias `email`), `database` (alias `db`),
`sms`, `broadcast`, and `log`; aliases are normalized and duplicates removed.

```blood
let cfg: laravel.NotificationConfig = laravel.NotificationConfig.from_config(config)
let recipient: laravel.NotificationRecipient = laravel.NotificationRecipient.new(user_id)
    .with_email("ada@example.test")
    .with_phone("+5491100000000")
    .with_broadcast_channel("users.$user_id")
let n: laravel.Notification = laravel.Notification.new("Invoice", "Payment received")
    .via(["email", "db", "sms"])   // omit .via to use NOTIFICATION_CHANNELS
let report: laravel.NotificationReport = laravel.Notifications.send(n, recipient, cfg, now_ms)?
```

`Notifications.send` needs `Mail`, `Sms`, `Broadcast`, `Log`, and `sql.Db`. Each channel attempt is
recorded in `NotificationReport` (`delivered_channels()`, `failed_channels()`, `all_delivered()`,
`database_id`); missing recipient routing data (email/phone/broadcast channel) or an unsupported
channel name is reported as undelivered without aborting other channels. The database channel
stores the same `notifications` inbox rows as `Notifications.push`; `sms` uses the `Sms` service
layers (`Sms.Memory`, `Sms.Log`, `Sms.Null`, or a custom provider layer); `broadcast` publishes a
`"notification"` event with the JSON notification payload; `log` writes the notification at its
mapped PSR-3 level through `Log.write` (`warning`/`warn` -> `warning`, `error` -> `error`,
`info`/`success` -> `info`, so `success` remains subject to `LOG_LEVEL`). Per-channel helpers
remain available: `Notifications.send_mail(n, from, to)`,
`Notification.to_mail(...)`, `Notification.to_sms(...)`, and `Notifications.push(...)`.

## Events

`laravel.EventDispatcher` is a pure synchronous event bus. Listeners are function pointers `fn(event: str, payload: str) -> str` that transform the payload in registration order:

```blood
fn add_prefix(event: str, payload: str) -> str {
    let out: str = ""
    out.push(event)
    out.push(": ")
    out.push(payload)
    out
}

fn add_check_mark(_event: str, payload: str) -> str {
    let out: str = ""
    out.push(payload)
    out.push(" ✓")
    out
}

pub fn record_activity(event: str, payload: str) -> str needs { laravel.Log } {
    let dispatcher: laravel.EventDispatcher = laravel.EventDispatcher.new()
    dispatcher.listen(event.clone(), add_prefix)
    dispatcher.listen(event.clone(), add_check_mark)
    let line: str = dispatcher.dispatch(event, payload)
    laravel.Log.info(line)
    line
}
```

`forget(event)`, `has_listeners`, `listener_count`, `event_names`, and `clear` are available. Because function-pointer listener lists cannot be stored in a `Shared<Mutex<...>>` service in Blood 0.0.27, construct/build an `EventDispatcher` where it is used (or keep it as a pure value passed through helpers).

## Logging

Deployments write request and error lines to `storage/logs/laravel.log` (and stderr), so give the service user a writable `storage/logs/` directory and ship it to systemd journal or a log rotator; see [Chapter 13 — Deploy](13-deploy.md).

`laravel.Log` service operations: `write(level, message)`, `debug`, `info`, `notice`, `warn`/`warning`, `error`, `critical`, `alert`, `emergency`, `min_level()`, `set_min_level(level)`, `configure(level)`, `entries()`, `clear()`. Levels follow Laravel/PSR-3 ordering (`debug < info < notice < warning < error < critical < alert < emergency`; `warn` is accepted as an alias for `warning`). Entries below the minimum level are dropped before reaching any layer. The minimum defaults to `info` and is read from `LOG_LEVEL` in `.env` (invalid or missing values fall back to `info`); the starter calls `Log.set_min_level(settings.log_level)` at boot.

- `Log.Stdio` (default; needs `std.sys.Stdio`) writes `[level] message` to stderr.
- `Log.Json` (needs `std.sys.Stdio`) writes `{"level":...,"message":...}` one JSON line per record to stderr.
- `Log.File(path)` (needs `std.sys.Fs` and `std.sys.Stdio`) appends the same JSON lines to `path`, creating parent directories and the file on demand, and mirrors each line to stderr. The starter production app uses `Log.File("storage/logs/laravel.log")`, so request lines also appear in `storage/logs/laravel.log` (`storage/logs/` was previously empty because `Log.Json` only wrote to stderr).
- `Log.Memory` records `LogRecord` values for tests (`Log.entries()`, `Log.clear()`).
- `Log.Null` discards everything.

`Application.dispatch` logs one `info` request line per request (`GET / -> 200 (1ms)`) and logs 5xx handler errors through `Log.error`. Use `Log.info`/`warn`/`error` in controllers to record domain events.

The application console (`laravel-blood migrate`, `migrate:status`, `migrate:rollback`, `route:list`, `config:validate`, and `make:*`) also provides `Log.File("storage/logs/laravel.log")` and applies `LOG_LEVEL` from `.env`. Every console error path (configuration load/validation, route-table errors, unknown commands, generator failures, and SQL connection or migration failures with `connection`, `host`, `port`, and `database` context) is written through `Log.error` in addition to stderr, so failures never appear only as a raw `blood failure: sql.Error` line.

## Service-bound example: cached dashboard

```blood
@derive(Copy, std.Json, Eq, Show)
pub struct DashboardStats {
    pub projects: u64,
    pub tasks: u64,
    pub done: u64,
}

pub fn dashboard_stats(now_ms: u64) -> DashboardStats needs { sql.Db, laravel.CacheStore } fails { sql.Error } {
    if laravel.CacheStore.get("stats:dashboard", now_ms) is .Some(text) {
        let cached: Option<DashboardStats> = try {
            .Some(std.json.decode<DashboardStats>(text)?)
        } catch {
            std.json.Bad { .. } => .None,
        }
        if cached is .Some(stats) {
            return stats
        }
    }
    let projects: u64 = laravel.QueryBuilder.table("projects").count()?.to_u64()
    let tasks: u64 = laravel.QueryBuilder.table("tasks").count()?.to_u64()
    let done: u64 = laravel.QueryBuilder.table("tasks").where_eq("status", sql.text("done")).count()?.to_u64()
    let stats: DashboardStats = DashboardStats { projects, tasks, done }
    laravel.CacheStore.put("stats:dashboard", std.json.encode(stats), .Some(15_000), now_ms)?
    stats
}

pub fn invalidate_dashboard() -> () needs { laravel.CacheStore } fails { sql.Error } {
    let _ = laravel.CacheStore.forget("stats:dashboard")?
}
```

Steps to add a cached page or API:
1. Create a stats struct deriving `std.Json` (plus `Copy` if all fields copy and lint asks for it).
2. Implement a helper with `needs { sql.Db, laravel.CacheStore }` that reads cache, decodes defensively, recomputes with `QueryBuilder`, and stores with a TTL.
3. Call `invalidate` on project/task mutations.
4. Add the service(s) to the controller `needs`, to `AppActions`'s `needs`, and to every `provide` block (production and tests).
5. Test cache hits/misses and invalidation by checking outputs before/after writes.

The starter also ships interactive demo pages that exercise these services end to end and display their effective configuration: [mail](/docs/demo/mail), [queued event](/docs/demo/event), [queued email](/docs/demo/queued-mail), and [queued notification](/docs/demo/notification); see [Chapter 17](17-demo-playground.md).

Next: [Chapter 11 — Testing](11-testing.md).
