# 12 — Advanced patterns and shipping

This final chapter collects cross-cutting patterns and practical deployment notes.

## Pagination

`SqlRepository.paginate`, `QueryBuilder.paginate`, and `Repository.paginate` all return `Page<T>`:

```blood
let page: laravel.Page<Note> = laravel.QueryBuilder.table("notes")
    .select(["id", "title", "body", "pinned", "views"])
    .order_by_desc("id")
    .paginate<Note>(current_page, 10)?

let meta: laravel.PageMeta = page.meta() // { page, per_page, total, last_page, from, to }
let links: Vec<laravel.PageLink> = laravel.Pagination.links(page.clone(), "/notes", [("q", "blood")])
let nav_html: str = laravel.Pagination.html(page, "/notes", [("q", "blood")])
let url: str = laravel.Pagination.url("/notes", [("q", "blood")], 2) // /notes?q=blood&page=2
```

- Read `page` from `req.query("page")`, parsing with `std.num.parse_u64` and falling back to 1.
- `Page.has_previous()`, `has_next()`, `previous_page()`, `next_page()`, `is_empty()`.
- `Pagination.url` preserves query pairs except `page`; `Pagination.html` returns an escaped `<nav class="pagination">` (empty for one page). Style it with Tailwind in the parent wrapper.
- `PageMeta` derives `std.Json`; return an envelope `{ items, meta }` from API endpoints if clients need pagination metadata.

## OpenAPI emission

`laravel.OpenApi.document(app, title, version)` generates a minimal OpenAPI 3.1 JSON document from the route table (paths, methods, path parameters, operation ids from route names, generic `200` responses):

```blood
pub fn openapi_json(_req: laravel.Request, settings: laravel.AppSettings) -> laravel.Response {
    let application: laravel.Application<()> = laravel.build_app_with(settings)
    let doc: str = laravel.OpenApi.document(application, "My App API", "0.1.0")
    laravel.Response.text(200, doc).content_type("application/json; charset=utf-8")
}
```

Register it in `web` or `api`; the skeleton's `openapi.yaml` is the hand-written contract covering the starter routes (`/`, `/health`, `/api/health`, `/assets/app.css`, `/docs`, `/docs/{file}`) with schemas, status codes, and examples. Keep both in sync when routes or the API change. For the contract file:

- Use relative `servers: [{ url: / }]` (same origin; localhost URLs trigger Redocly warnings).
- Give every operation at least one `4XX` response and a `500` `ErrorEnvelope` where SQL can fail.
- OpenAPI 3.1 nullable fields use `type: [integer, "null"]`, not `nullable: true`.
- Quote YAML example strings containing colons.
- Validate with `npx --yes @redocly/cli@latest lint openapi.yaml` (goal: 0 errors, 0 warnings).

## Inertia-style pages

`laravel.Inertia.page(component, props, version)` returns `200` JSON with `X-Inertia: true`:

```blood
pub fn projects_page(_req: laravel.Request, _settings: laravel.AppSettings) -> laravel.Response needs { sql.Db } fails { sql.Error } {
    let count: i64 = laravel.QueryBuilder.table("projects").count()?
    let props: Map<str, str> = Map.new<str, str>()
    props.insert("projects", std.text.show(count))
    laravel.Inertia.page("Projects/Index", props, "0.1.0")
}
```

`InertiaPage { component, props, version }` derives `std.Json`. `Request.is_inertia(req)` checks `X-Inertia: true` if you want to branch between HTML and JSON. This is a minimal JSON/header helper; there is no bundled JS adapter.

## Resources, redirects, and named URLs

- `Router.resource` + `ResourceActions` keep RESTful action routes consistent; wrap API resources in `name_group("api.", ...)`.
- `web.redirect` / `web.redirect_permanent` answer `302`/`301` with `Location`.
- Reverse URLs: `application.url("projects.show", [("id", "7")])`; verify names in tests (`assert application.url(...) == .Some(...)`) because duplicate names overwrite lookup intent and missing names return `None`.
- Use explicit action ids and one `AppActions` layer; catch `sql.Error` in `run` and fail `HandlerError` with status 500 (logged/hidden unless debug). For expected client errors return `HandlerError.new(422, "...")` or `laravel.error_response(req, 403, "...")`.

## Middleware patterns

- Global middleware: `app.middleware(Middleware.Cors(...))`, `SecurityHeaders`, custom `Before`/`After` (runs for every outcome, including 404/405/automatic OPTIONS).
- Group middleware: `app.add_group_middleware("web", Middleware.Csrf(...))`, `app.add_group_middleware("api", Middleware.Cors(...))` (the starter mounts configured CORS only on `api`; empty `CORS_ALLOWED_ORIGINS` denies all origins).
- Route middleware: `router.with(mw, |mut r| { ... })`.
- `Before` can short-circuit a request and returns `.Some(response)`; `After` transforms responses in reverse order. Hooks receive owned snapshots. Automatic `OPTIONS`/`405` responses run only the CORS middleware of the best path-matching route (no handler runs, so CSRF/auth hooks are skipped) so group CORS applies without exposing HTML routes.
- Baseline security headers (`X-Content-Type-Options`, `X-Frame-Options`, `Referrer-Policy`, `Permissions-Policy`, and `Cache-Control: no-store` on HTML) are applied to every response including errors; override them in middleware if needed.

## Production configuration and deployment

See [Chapter 13 — Deploy](13-deploy.md) for complete Nginx and Apache configurations, systemd service setup, TLS guidance, and direct binary serving. This section summarizes the runtime layer choices and checklist.

`public/index.blood` provides production layers depending on `DB_CONNECTION`:

| Layer | Production | Tests |
| --- | --- | --- |
| Database | `sql.sqlite.Open`, `laravel.Mysql`, `sql.pg.Pooled` | `sql.sqlite.Memory` |
| Sessions | `Sessions.Database` or `Sessions.Redis` | `Sessions.Memory` |
| Cache | `CacheStore.Database` or `CacheStore.Redis` | `CacheStore.Memory` |
| Mail | `Mail.Smtp` (starter default) | `Mail.Memory` |
| Queue | `DatabaseQueue`, `RedisQueue`, or `SqsQueue` | in-memory `Queue` or `DatabaseQueue` |
| Storage | `LocalDisk` or `S3Disk` | in-memory `Storage` or `LocalDisk` |
| Broadcasting | `Broadcast.Memory` or `Broadcast.Reverb` + `WebSocket` | `BroadcastHub` / `Broadcast.Memory` |
| Log | `Log.File("storage/logs/laravel.log")` (JSON lines file + stderr) | `Log.Memory` |
| Web server | `app.Http` (`http.App`) + `serve_app` | `TestClient` / `http.call` |

Checklist before sharing/hosting:

1. Set a strong random `APP_KEY` of at least 32 bytes in `.env` (CSRF, signed cookies/URLs, and encryption; generate with `laravel-blood -k .` or `openssl rand -base64 32`, optionally prefixed with `base64:`) and keep `.env` out of version control. Boot refuses a missing/empty key, the starter placeholder, short keys, and trivially weak keys outside `local`/`testing`.
2. Run `blood check`, `blood test`, `blood lint` (0 findings), and OpenAPI lint.
3. Set `APP_ENV=production`, `APP_DEBUG=false`; configure the database driver and credentials. Debug mode is forced off automatically outside `local`/`testing`, but keep `APP_DEBUG=false` explicit for clarity.
4. Set `CORS_ALLOWED_ORIGINS` to an explicit comma-separated allowlist of browser origins that may call `/api/*`; leave it empty to deny all cross-origin requests. CORS is mounted only on the `api` group.
5. Build a standalone binary with `blood build laravel.main -o app` (or run with `blood run`). The binary reads `.env` relative to its working directory on every start.
6. Terminate TLS at a trusted proxy if using the built-in HTTP server; MySQL/PostgreSQL adapters need secure networks/TLS termination. Set `SESSION_SECURE=true` in `.env` when serving over HTTPS so the session cookie carries `Secure` (the starter passes `settings.session_secure` to `Sessions.configure`).
7. Security headers: the starter registers `Middleware.SecurityHeadersConfigured(SecurityHeadersConfig.production())` globally, sending a strict same-origin `Content-Security-Policy` (including hashes for the starter's three inline `<script>` blocks) and `Strict-Transport-Security: max-age=31536000; includeSubDomains` on every response. Adjust the policy with `with_csp`/`with_script_hash`/`with_script_nonce` when adding inline scripts or external origins; HSTS is only meaningful over TLS, so keep HTTPS redirects at the edge too.
8. Keep `/docs` disabled in production: the starter registers it only in `local`/`testing`, `DocsController` returns `404` elsewhere, and `markdown` rejects unsafe link schemes.
9. SQLite files and sidecars are created `0600` by `harden_sqlite_database`; keep database directories owner-only as well. The starter enables AES-GCM session payload encryption with `APP_KEY` in `boot_app`; keep `APP_KEY` stable (rotating it or upgrading plaintext session rows resets those sessions), and still avoid storing unnecessary secrets in session values.
10. Back up the database file or server; reset local demo/development data with `rm -f database/database.db*`.
11. Keep `package.lock` committed and run `blood pkg lock` after manifest changes (including adding vendor packages). Expired sessions are reclaimed lazily by `Sessions.gc` in the starter's boot and `start_session` paths; attach `Middleware.Throttle` (Chapter 14) or edge rate limiting if the app is exposed to untrusted traffic. Throttle keys use the request peer address by default and ignore spoofable headers; only enable `X-Forwarded-For` with `with_header` + `with_trusted_proxies` (or `APP_TRUSTED_PROXIES`) behind a trusted proxy. Use `RATE_LIMITER=redis` / `RateLimiter.Redis` or edge `limit_req` for multi-instance deployments. The starter's `http.WorkerPool` (`HTTP_WORKERS`) runs handlers in isolated worker child processes so slow I/O does not stall `/health` or unrelated requests; keep worker concurrency within host resources and prefer queue workers (`#15`) for long background jobs.
12. Put Nginx or Apache in front for TLS and proxy all traffic to `APP_HOST:APP_PORT` on loopback, or follow the direct binary setup in [Chapter 13](13-deploy.md).

## Limitations and current gaps

- Blood is pre-alpha; cryptography/TLS are unaudited. PBKDF2 password hashing uses 600,000 iterations by default and supports `needs_rehash`/SHA-512 upgrades (Chapter 15), but cookie signing and crypto are not production-hardened; bcrypt/argon2 are not available.
- No dynamic imports/reflection or proc-macros: routes use explicit action ids and one layer; `Actions`/services are explicit Blood `needs`.
- SQLite/PostgreSQL/MySQL supported; MySQL adapter is plain TCP `mysql_native_password` (plus `caching_sha2_password` for blank-password accounts only) with no TLS, compression, non-blank caching_sha2, prepared statements, or >16 MiB packets. PostgreSQL uses Blood's `crypto.Crypto`/`tls.Tls`; the starter provides the unaudited `crypto.Unaudited`/`tls.Unaudited` layers at `main`, and operators can swap in audited layers (or `tls.Disabled` to fail closed) without changing app code.
- Query builder supports groups/aggregates/upsert, CTEs, EXISTS/IN subqueries, dialect-aware full-text search, and chunked iteration; correlated column-to-column predicates are still expressed with raw SQL.
- Relationships cover numeric/string keys, pivots with string payloads, morph-many and typed morph-to; no dynamic model classes, so MorphTo targets are passed explicitly.
- Worker loops (`Queue.work_loop`, `DatabaseQueue.work_loop`, `RedisQueue.work_loop`, `SqsQueue.work_loop`) do not include a process supervisor: run them under systemd/supervisor or a `blood run` command. SMTP, Redis/S3/SQS drivers, local or external Reverb-style WebSocket broadcasting, and correlated predicates are available (Chapter 15); file log rotation and cached config are still not implemented, while `.env.{APP_ENV}` cascade and config validation are available (Chapter 14), and encrypted SQL sessions plus personal API tokens are available (Chapter 15).
- OpenAPI emission is route-table minimal; schemas/request bodies live in `openapi.yaml`. Inertia is a JSON/header helper without a JS adapter.
- Tailwind CSS is compiled at development time with the CLI and embedded into `compiled.blood`; serving requires no Node, but rebuilding CSS requires Node/npm.

## Where to look next

- Framework source: `vendor/laravel_bloodline/src/` (readable, type-checked Blood).
- Starter feature coverage and examples live in `skeleton/tests/Feature/app_tests.blood` and the `docs/` chapters; see the external audit guide for remaining parity gaps.
- Blood language reference: `blood guide`, `blood guide language`, `blood guide ownership`, `blood guide effects`, `blood guide std`, `blood guide traps`.
- Repository workflow: `README.md`, `CHANGELOG.md`, and `AGENTS.md` in the Laravel Bloodline repository.

Next: [Chapter 13 — Deploy](13-deploy.md).

You now have the full path from "Hello, world" to a tested, database-backed application with packages under `vendor/`. Happy building!
