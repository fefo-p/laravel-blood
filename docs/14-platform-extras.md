# Platform extras: throttling, signed URLs, i18n, scheduling, storage, HTTP client, and tooling

This chapter covers the framework modules added beyond the core request lifecycle: rate limiting, temporary signed URLs, localization, cron scheduling, file storage and uploads, an outbound HTTP client with a fake transport, test doubles, soft deletes, factories/seeders, scaffolding commands, and configuration validation.

All of these follow the framework's explicit style: plain functions and structs, services behind `needs { ... }`, and caller-supplied time (`now_ms`) where determinism matters.

## Rate limiting

`RateLimiter` is a service with an in-process fixed-window layer, `RateLimiter.Memory`, a cache-backed shared layer, `RateLimiter.Cache` (`CacheStore.Database`/`CacheStore.Redis`), and a dedicated Redis layer, `RateLimiter.Redis`:

```blood
provide { RateLimiter.Memory } {
    let first: RateLimitResult = RateLimiter.hit("api:1.2.3.4", 60, 60_000, 10_000)
    assert first.allowed && first.remaining == 59
    let denied: RateLimitResult = RateLimiter.hit("api:1.2.3.4", 0, 60_000, 10_000)
    assert !denied.allowed
    RateLimiter.reset("api:1.2.3.4")
    RateLimiter.clear()
}

provide {
    std.sys.Host,
    crypto.Unaudited,
    tls.Unaudited,
    RateLimiter.Redis(RedisConfig.from_config(config)),
} {
    // Counters are shared across app processes/instances; Redis errors fail closed (429).
    let shared: RateLimitResult = RateLimiter.hit("api:1.2.3.4", 60, 60_000, 10_000)
}
```

`RateLimiter.Memory` counters are per-process and reset on restart. The starter uses `RateLimiter.Cache` by default so counters survive restarts and are shared across its worker child processes (via the database-backed `CacheStore.Database`); for multiple instances set `RATE_LIMITER=redis` in `.env` (the starter wires `RateLimiter.Redis` when selected) or enforce limits at the edge (for example Nginx `limit_req`). `RateLimiter.Cache` stores counters with the configured `CacheStore` and fails closed on storage errors. `RateLimiter.Redis` uses an atomic Lua fixed-window script and fails closed when Redis is unreachable.

Attach throttling to routes with `Middleware.Throttle`:

```blood
let cfg: ThrottleConfig = ThrottleConfig.per_minute(30)
// or: ThrottleConfig { limit: 10, window_ms: 1_000, cookie: "laravel_session" }
// behind a trusted local proxy: ThrottleConfig.per_minute(30)
//     .with_header("X-Forwarded-For")
//     .with_trusted_proxies(settings.trusted_proxies)  // APP_TRUSTED_PROXIES
app.with(Middleware.Throttle(cfg), |mut r: Router<()>| {
    r.post("/login", login_handler)
})
```

Clients are keyed by the `cookie` when configured and present, otherwise by the trusted forwarded header when `header` is configured and the request peer is in `trusted_proxies`, otherwise by the request peer address (`Request.with_peer_addr` / `Request.from_http_with_peer`), otherwise `"anonymous"`. `header` is empty by default and spoofable headers such as `X-Forwarded-For` are ignored unless the peer is trusted; `X-Forwarded-For` chains are walked from right to left so client-supplied leading entries cannot reset the quota. `trusted_proxies` accepts exact IPv4/IPv6 addresses, IPv4 CIDRs, `loopback`, or explicit `"*"`. Requests created synthetically or by transports that do not expose a peer address are never trusted and key as `"anonymous"` unless a cookie is configured. When `by_route` is enabled (the default), the key also includes the route name (or path), so every route has its own quota. Denied requests get `429 Too Many Requests` with `Retry-After`, `X-RateLimit-Limit`, and `X-RateLimit-Remaining: 0`.

`Application.handle` and `Application.dispatch` require the `RateLimiter` service; the starter app provides `laravel.RateLimiter.Cache` by default (or `laravel.RateLimiter.Redis` with `RATE_LIMITER=redis`) in `public/index.blood` and `laravel.RateLimiter.Memory` in its tests.

## Temporary signed URLs

Sign a method + canonical path/query with `SignedUrl` (HMAC-SHA256 over method, query-sorted path, and expiry, verified in constant time):

```blood
let target: str = SignedUrl.temporary("/downloads/report.pdf", APP_KEY, 900_000, now_ms)
// "/downloads/report.pdf?expires=<ms>&signature=<hex>"

pub fn download(req: Request) -> Response {
    if !req.has_valid_signature(APP_KEY, now_ms) {
        return error_response(req, 403, "Invalid or expired link")
    }
    // ...
}
```

`SignedUrl.verify` checks the request's HTTP method, canonical path plus all non-reserved query parameters (sorted so reordering is harmless), `expires`, and `signature`; changing/adding/removing query parameters or using another method fails verification. `SignedUrl.sign(path, secret, expires_at_ms)` signs a GET URL, `SignedUrl.sign_method(method, path, secret, expires_at_ms)` signs another method, and `SignedUrl.signature(path, secret, expires_at_ms)` returns just the hex tag.

## Localization

`Translator` is a pure catalog with a fallback locale, `:placeholder` interpolation, and pluralization:

```blood
let t: Translator = Translator.new("en")
t.add("en", "welcome", "Hello :name")
t.add("es", "welcome", "Hola :name")
t.add("en", "apples", "apple|apples")
t.add("en", "files.one", ":count file")
t.add("en", "files.other", ":count files")

t.translate("es", "welcome")                                  // "Hola :name"
t.translate_with("es", "welcome", [("name", "Ada")])          // "Hola Ada"
t.translate("fr", "welcome")                                  // falls back to "en"
t.choice("en", "apples", 2)                                   // "apples"
t.choice("en", "files", 3)                                    // "3 files"
```

Load catalogs from JSON shaped `{"en": {"key": "value"}, "es": {...}}` with `Translator.from_json(text, "en")`. `Locale.resolve(req, "en", ["en", "es"])` picks the locale from `?lang=`, the `locale` cookie, or `Accept-Language` (exact tag or primary language prefix), falling back to the default.

## Scheduling

`Schedule` holds named 5-field cron tasks (or `@hourly`/`@daily` presets) parsed by `pkg/schedule`:

```blood
let s: Schedule = Schedule.new()
s.task("cleanup", "0 3 * * *")?
s.task("heartbeat", Schedule.every_minute())?

let due_names: Vec<str> = s.due_names(epoch_ns)              // names due at this UTC minute
let upcoming: Vec<(str, i64)> = s.upcoming(epoch_ns)         // sorted (name, next_epoch_ns)
let ran: Vec<str> = s.run_due(epoch_ns, { name, ts => run_task(name, ts) })
```

`Scheduler.new(s)` wraps a schedule and remembers the last UTC minute each task ran, so calling `run_due` repeatedly inside one minute runs each task once (`reset()` clears the guard). Helpers: `Schedule.every_minute()`, `hourly()`, `daily()`, `weekly()`, `monthly()`.

## Storage, uploads, and file responses

`Storage` is an in-memory path→bytes store; `LocalDisk` writes under a root directory and rejects traversal paths and symlink escapes by canonicalizing the root and candidate with `std.sys.Fs.resolve`:

```blood
let store: Storage = Storage.new()
store.put_text("docs/readme.md", "# Hello")
store.get_text("docs/readme.md")          // Some("# Hello")
store.put_text("../escape", "ignored")    // ignored by safe path checks
store.delete("docs/readme.md")

let disk: LocalDisk = LocalDisk.new("storage/app")
disk.write("invoices/1.pdf", bytes)?      // needs { std.sys.Fs }, fails IoError
disk.exists("invoices/1.pdf")?
disk.read("invoices/1.pdf")?
```

`Multipart.parse_with(req, MultipartConfig { max_body_bytes, max_file_bytes, max_field_bytes, max_parts })` decodes `multipart/form-data` request bodies with explicit limits (defaults: 16 MiB body, 10 MiB file, 1 MiB field, 1,000 parts). `Multipart.parse(req)` uses the defaults. Validate uploads with `UploadedFile.allowed_content_type` / `allowed_extension` and sanitize display names with `UploadedFile.safe_name`:

```blood
if Multipart.parse(req) is .Some(form) {
    let title: Option<str> = form.field("title")
    if form.file("avatar") is .Some(file) {
        let name: str = file.filename
        let bytes: Vec<u8> = file.data
        // store it with Storage or LocalDisk
    }
}
```

`FileResponse.serve(req, data, content_type)` computes a BLAKE3 `ETag`, answers `If-None-Match` with `304`, and supports single `Range: bytes=...` requests with `206`/`416`. `FileResponse.download(req, data, content_type, filename)` adds a sanitized `Content-Disposition: attachment` header.

## Outbound HTTP client

Build requests with `Http.*` and send them through the `HttpTransport` service:

```blood
let res: HttpResponse = Http.get("https://api.example.com/users")
    .header("X-Request-Id", id)
    .bearer(api_token)
    .timeout_ms(5_000)
    .retries(2)
    .send()?
if res.is_ok() {
    let user: User = res.json<User>()?
}

Http.post("https://api.example.com/events").json("{\"name\":\"signup\"}").send()?
```

The default `HttpTransport.Fake` layer records requests and returns queued canned responses for tests:

```blood
provide { HttpTransport.Fake } {
    HttpTransport.fake([Http.response(200, "pong")])
    let res: HttpResponse = Http.get("https://api.test/ping").send()?
    assert res.body == "pong"
    assert HttpTransport.recorded()[0].url == "https://api.test/ping"
    HttpTransport.clear()
}
```

For real network traffic provide the live layer with a `pkg/http` client stack (and add `http.Client.Host` to the provide list):

```blood
provide { crypto.Unaudited, tls.Unaudited, http.Client.Host, HttpTransport.Live } {
    let res: HttpResponse = Http.get("https://example.com").send()?
}
```

## Test doubles

- `EventDispatcher.record()` captures every dispatched `(name, payload)`; inspect with `recorded()`, `recorded_count()`, and `clear_recorded()`.
- `Mail.Memory` records sent messages; inspect with `Mail.messages()`, `Mail.last()`, and `Mail.len()`.
- `Queue` (in-memory) exposes `pending`, `failed`, and `failed_count`; `DatabaseQueue` persists jobs in SQL.
- `HttpTransport.Fake` records requests and serves queued responses as shown above.
- `TestClient`/`TestResponse` (Chapter 11) drive the whole application in-process.

## Soft deletes

`QueryBuilder` understands `deleted_at` when you opt in:

```blood
let live: Vec<Post> = QueryBuilder.table("posts").soft_deletes().get()?
let with_trashed: i64 = QueryBuilder.table("posts").with_trashed().count()?
let only_trashed: Vec<Post> = QueryBuilder.table("posts").only_trashed().get()?
let changed: i64 = QueryBuilder.table("posts").where_eq("id", sql.int(7)).soft_delete(now_ms)?
let restored: i64 = QueryBuilder.table("posts").with_trashed().where_eq("id", sql.int(7)).restore()?
```

`SqlRepository` supports the same guard with `SqlRepository.soft_deletes("deleted_at")`: reads (`find`, `all`, `count`, `paginate`, `where_eq`, `find_by`, `first`) exclude trashed rows, while `soft_delete(repo, id, now_ms)`, `restore(repo, id)`, `only_trashed(repo)`, and `find_with_trashed(repo, id)` manage them explicitly. `delete` remains a hard delete.

## Factories and seeders

`Faker` is a deterministic seeded generator, and `Factory<T>` builds typed records by calling a builder function:

```blood
priv fn build_user(move f: Faker) -> User {
    let rng: Faker = f
    User { id: 0, name: rng.name(), email: rng.email() }
}

let factory: Factory<User> = Factory.seeded<User>(build_user, 42)
let users: Vec<User> = factory.make_many(10)
```

Faker helpers: `next_u64`, `u64_between`, `boolean`, `pick`, `word`, `words`, `sentence`, `first_name`, `last_name`, `name`, `email`, `digits`.

`Seeder` runs named SQL blocks once and tracks applied names in the `seeders` table (reserved migration version `900004`):

```blood
let seeder: Seeder = Seeder.new("roles", [
    "INSERT INTO roles (name) VALUES ('admin')",
    "INSERT INTO roles (name) VALUES ('member')",
])
let applied: Vec<str> = Seeder.run([seeder], now_ms)?
let names: Vec<str> = Seeder.applied()?
assert Seeder.reset(["roles"])? == 1
```

## Scaffolding commands

`Make.*` writes starter files under an app root (missing parent directories are created, existing files are skipped and reported):

| Call | Output |
|---|---|
| `Make.controller(root, "blog-post")` | `app/Http/Controllers/BlogPostController.blood` |
| `Make.model(root, "blog-post")` | `app/Models/BlogPost.blood` |
| `Make.migration(root, "create_posts", 42)` | `database/migrations/42_create_posts.blood` plus registration in `app/Services/AppService.blood` |
| `Make.seeder(root, "posts")` | `database/seeders/PostsSeeder.blood` |
| `Make.factory(root, "posts")` | `database/factories/PostsFactory.blood` |
| `Make.middleware(root, "auth")` | `app/Http/Middleware/AuthMiddleware.blood` |
| `Make.request(root, "store-post")` | `app/Http/Requests/StorePostRequest.blood` |

`Console.dispatch(root, args, now_ms)` parses `make:controller NAME`, `make:model NAME`, `make:migration NAME [VERSION]`, `make:seeder NAME`, `make:factory NAME`, `make:middleware NAME`, `make:request NAME`, and `help`, returning a `ConsoleResult { code, output }`. Names are normalized to `PascalCase` / `snake_case` (`studly_case` / `snake_case`). `make:migration` also registers the generated `<NAME>_migrations()` call in `app/Services/AppService.blood` (upgrading the legacy single-expression `migrations()` shape when needed) so the next `laravel-blood migrate` sees it. The skeleton ships `console.blood` (entry `laravel.console.main`) and `laravel-blood <command>` runs app commands from the app root: `migrate`, `migrate:status`, `migrate:rollback [steps]`, `make:*`, `list`/`help`; `laravel-blood --help` lists them all.

## Configuration cascade and validation

`Config.load_cascade(".env", "production", config_keys())` loads `.env`, overlays `.env.production` when it exists, then overlays real process environment variables. `Config.check` and `Config.validate` report missing or mistyped keys without echoing secret values:

```blood
let problems: Vec<str> = config.check([
    ("APP_KEY", "required"),
    ("APP_DEBUG", "bool"),
    ("APP_PORT", "u16"),
    ("SESSION_LIFETIME", "u64"),
])
assert problems.len() == 0

let ok: Result<(), ConfigError> = try config.validate([("APP_KEY", "required")])
```

Supported rule kinds: `required`, `bool`, `u16`, `u64`, `i64`.

Next: [Chapter 13 — Deploy](13-deploy.md) covers building and serving the application in production.
