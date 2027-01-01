# 16 — External audit: gaps versus Laravel, Rust, and Go, and verification guide

Working document surveyed against **Laravel Bloodline 0.31.9** (Blood toolchain 0.0.27). Section 6 records the fixes applied in 0.32.0.
Survey date: 2026-12-30.
Test application: `/Users/fefo/Developer/Sites/testing` (disposable copy in `/tmp` or the lab's temporary directory).

> **Methodological warning.** No framework is demonstrably "100% secure." External tests produce **evidence** and let you enforce an **acceptance gate**; they do not replace a cryptographic audit, a code review, or a professional penetration test. Blood is still pre-alpha and its cryptography/TLS are **unaudited**, so using it with real data requires explicit risk acceptance or an audited layer.

---

## 1. Executive summary of what was verified

In a disposable copy of `testing`, the following were run:

| Check | Observed result |
| --- | --- |
| `blood check` | `ok: check` |
| `blood test` | `ok listed=0 picked=5 executed=5 passed=5 failed=0 skipped=0 refused=0` |
| `blood lint` | Exit code `0`, but emits `advice lint` warnings (`unmarked_copy`, `unused_fails`) because the generated `blood-lint.json` does not include all `affine` types from the repo |
| `blood build laravel.main -o /tmp/audit-app` | Produces a single binary of ~7.5 MB |
| Starter routes with `APP_ENV=testing` | `/` 200, `/health` 200, `/api/health` 200, `/assets/app.css` 200, `/docs` 302, `/docs/README.md` 200, `/docs/es/README.md` 200, `/missing` 404, `POST /api/health` 405, `OPTIONS /api/health` 204 |
| Security headers | `CSP` with inline-script hashes, `HSTS`, `nosniff`, `X-Frame-Options: DENY`, `Referrer-Policy`, `Permissions-Policy`, `Cache-Control: no-store` on HTML |
| Cookies | `HttpOnly`, `SameSite=Lax`, `Max-Age=86400`; also `Secure` in production/HTTPS; random base64url IDs of 43 characters |
| `/docs` traversal | Payloads `../`, `..%2f`, `%2e%2e%2f`, `%00`, `.env.md`, uppercase, and double encoding return 400/404 without leaking `APP_KEY` |
| CSRF on lab route | Without token: 419; with token and session cookie: 201; tampered token: 419 |
| Validation | Invalid: 422 with `message` and `errors`; valid: 201 |
| Session rotation on login | The old cookie stops authenticating (`user:0`); the new one returns `user:7` |
| Throttle on lab route | 3 responses 200 and the 4th 429 with `Retry-After: 60`, `X-RateLimit-Limit: 3`, `X-RateLimit-Remaining: 0` |
| Weak `APP_KEY` in production | Empty, placeholder, short, repetitive, invalid base64, or low-entropy key: the binary exits with code 1 and `laravel.ConfigError` |
| SQLite | `database/database.db`, `-wal`, and `-shm` with `0600` permissions |
| `/docs` in production | 404 and no link on the home page |
| CORS | Empty allowlist returns no `Access-Control-Allow-Origin`; with `https://spa.test` returns the exact origin, `Vary: Origin`, and `Access-Control-Allow-Credentials: true`; unlisted origins get no CORS headers |

Concrete findings that require correction before using the framework with real data:

1. **`SignedUrl` does not sign the query string.** It signs only `path + expires`; changing `?file=report-one` to `?file=secret` while keeping `expires` and `signature` still validates (confirmed in the lab: `signed-ok:secret`). It is documented as intentional in the code, but it is a serious security trap if the signed URL authorizes a resource whose identifier travels in the query string.
2. **Throttle without client identity in the starter.** `skeleton/app/Http/Kernel.blood` uses `Request.from_http(raw)` and `Request.from_http_with_peer` is never called; `peer_addr` remains empty. On a route with `Middleware.Throttle` and no cookie, all real requests are grouped under the key `"anonymous"`: one client exhausts everyone's quota. In addition, the starter does not mount `Throttle` on any route (neither login nor API).
3. **Mail in production is not wired to SMTP.** `skeleton/public/index.blood` always provides `laravel.Mail.Log`; `MAIL_*` is not used in the starter. Emails (including possible reset tokens) are written in full to `storage/logs/laravel.log` and stderr, and the log was created with `0644` permissions.
4. **Outbound clients in Fake mode.** The starter does not provide `HttpTransport.Live`, `http.Client.Host`, `S3Disk`, `SqsQueue`, `RedisQueue`, `Broadcast.Reverb`, or `Storage`; outbound calls use the default `HttpTransport.Fake` (empty 200) unless the developer wires them manually.
5. **MySQL is not production-ready as-is.** Plain TCP without TLS, only `mysql_native_password`, no server-side prepared statements (values are escaped and interpolated in `mysql_bind`), no pooling (one connection per worker/process), and a 16 MiB packet limit. The network must be isolated or TLS terminated at a trusted proxy, and escaping/injection must be audited with real payloads.
6. **Opaque worker errors.** A request child that fails before responding with JSON returns `500 Worker response was not valid JSON` with no correlation or detail in logs. In the `testing` app with `APP_ENV=production` and `DB_CONNECTION=mysql` with no MySQL available, Herd went from that opaque 500 to `blood failure: sql.Error` on restart. It fails closed, but makes diagnosis difficult.
7. **Incomplete production configuration.** Only `APP_KEY` is validated at boot; `SESSION_SECURE=false` is accepted in production, `SameSite="Lax"` is hardcoded in `boot_app`, and the starter uses `Config.load` instead of `Config.load_cascade`, so `.env.production` is not applied even though the function exists.
8. **Auth primitives, not a complete flow.** There is no wired registration/login/logout/reset/verification, nor `auth`/`guest`/`can` middleware; `login_remember` only stores a flag in the session; the reset/verification `ActionToken` is stateless HMAC, **reusable** until expiry, and is not bound to the password hash or revoked on use; only PBKDF2 (no Argon2id/bcrypt) and no key rotation.
9. **`/health` is liveness, not readiness.** `HealthController.health()` always responds with `{"status":"ok"}`; `laravel.Health.ready()` (which actually runs `SELECT 1` and returns 503) exists but the starter does not use it.
10. **Incomplete functional parity** with Laravel PHP, Rust, and Go (details in section 2).

---

## 2. What is missing compared to Laravel PHP, Rust, and Go

### 2.1 Comparative matrix by area

| Area | Laravel Bloodline 0.31.9 | Laravel (PHP) | Rust (Axum/Loco/Actix + ecosystem) | Go (net/http, Gin/Echo/Fiber + ecosystem) |
| --- | --- | --- | --- | --- |
| HTTP server | `pkg/http` + per-request worker pool; plain HTTP, no built-in TLS/HTTP2/3; no real streaming | PHP-FPM/Octane/RoadRunner; TLS at proxy | `hyper`/`axum`/`actix-web`: HTTP/1.1, HTTP/2, TLS with `rustls`, timeouts, graceful shutdown, tower layers | `net/http`: TLS, HTTP/2, timeouts, graceful shutdown, mature `http.Server` |
| Routing | Own router with params, wildcards, groups, resources, redirects; no regex constraints or route:list | Full router with constraints, implicit bindings, resources, route cache | `axum` extractors/typed state, `tower` middleware, `matchit`; Loco with Rails/Laravel-style routes | `chi`/Gin/Echo with params, groups, middleware; `http.ServeMux` 1.22+ with patterns |
| Middleware | CORS, CSRF, security headers, throttle, compress, ETag, request-id, maintenance, hooks | Full pipeline + auth/guest/can/verified/signed/throttle/bindings/trust proxies | `tower`/`tower-http`: CORS, compression, limits, timeout, tracing, auth; extractors | Mature middleware chains (Gin/Echo/Chi), standard `http.Handler` |
| Validation | Pipe rules (required, email, min/max, in, confirmed, etc.) + custom rules; no unique/exists, nested arrays, files, dates, regex, conditionals | Very complete validation (DB rules, arrays, files, dates, regex, conditionals, Form Requests) | `validator`/`garde`, typed extractors, `serde` + validation; validators in Loco | `go-playground/validator`, Gin/Echo binding; manual validation with `encoding/json` |
| Views | Minimal engine with escaped `{{ }}`, `#if/#unless`, partials, sections; no loops/components/slots/cache; raw triple braces | Blade with components, slots, directives, layouts, cache, stacks | `askama`/`maud`/`tera`/`leptos` with types, autoescape, components; Loco templates | `html/template` with contextual autoescape, `templ`, Jet, Pongo2 |
| Authentication | `Auth`, PBKDF2, `ApiTokens`, `ActionToken` helpers; no complete flows or middleware | Breeze/Fortify/Jetstream, guards, real remember-me, reset/verification, 2FA, passkeys, Socialite | Audited `argon2`/`bcrypt`, `jsonwebtoken`, `oauth2`, extractors; Loco auth included | `golang.org/x/crypto/bcrypt/argon2`, JWT/OAuth2, mature sessions/middleware |
| Authorization | `Gate` with per-ability functions and resource strings; no policies/models/roles/teams | Policies, Gates, roles/permissions, multi-guard, teams (Jetstream), multi-tenancy | `casbin`, extractors/custom policies; Loco policies | `casbin`, role/permission middleware, per-handler authorization |
| Sessions/CSRF | SQL/Redis sessions (starter SQL only), AES-GCM payload, per-session HMAC CSRF, `HttpOnly`/`SameSite=Lax`/optional `Secure` cookies | file/cookie/database/redis/dynamodb drivers, remember token, configurable SameSite, rotating CSRF with masks, cookie encryption | `tower-sessions`, `axum-sessions`, `private`/`signed` cookies (cookies crate), CSRF crates | `gorilla/sessions`, `scs`, signed/encrypted cookies, CSRF (`gorilla/csrf`, `nosurf`) |
| Cryptography | AES-256-GCM and PBKDF2 on `std.crypto` **unaudited**; no key rotation/Key IDs | OpenSSL/libsodium audited via PHP; bcrypt/argon2 | `rustls`/`ring`/`RustCrypto`, `argon2`, `age`, `ring` widely audited and used | `crypto/*` stdlib, `x/crypto`, mature/audited TLS/bcrypt/argon2 |
| Database/ORM | Typed repositories, QueryBuilder, relationships with eager loading, SQLite/PostgreSQL/MySQL; no dynamic model layer | Full Eloquent ORM (casts, accessors, observers, scopes, events, morphs, factories) | `sqlx` (compile-time verification), `diesel`, `sea-orm`; pooling; migrations | `database/sql` + `pgx`/`sqlc`/GORM; standard pooling; goose/atlas migrations |
| Migrations/seeders | SQLite/PostgreSQL/MySQL DSL with checksum, limited alter; seeders/factories as a library; no `db:seed` | Reversible migrations, schema dump, seeders, factories, `migrate:fresh` | `sqlx::migrate!`, `diesel_migrations`, `sea-orm-migration`; custom seeders | `goose`, `golang-migrate`, `atlas`; custom seeders |
| Cache | Memory/DB/Redis; locks/tags/remember; increment and DB locks non-atomic (read-modify-write) | file/database/redis/memcached/dynamodb drivers, atomic locks, tags, rate limiting | `moka`, Redis crates, `deadpool`; atomic locks | `bigcache`/`ristretto`/`go-redis`; atomic locks |
| Queues | Memory/DB/Redis/SQS with priorities, backoff, unique jobs, batches, `work_loop`; no `queue:work` CLI or supervisor/Horizon | Queue + workers, Horizon, retries, batches, chains, failed jobs UI, supervisor | `apalis`, `sqlx`/Redis queues, `tokio` tasks; Loco jobs with workers | `asynq`, `machinery`, `river`; workers and dashboards |
| Scheduler | Cron library + `Scheduler.run_due`; no runner/daemon or command | `schedule:run`/`schedule:work`, timezone, overlap locks | `tokio-cron-scheduler`, `clokwerk`; Loco tasks | `robfig/cron`, `gocron`; daemons |
| Mail | Real SMTP (STARTTLS/TLS/AUTH), Mailables, `Mail.Log` by default; no attachments, providers (SES/Mailgun/Postmark), queues, DKIM, bounce handling | Mail with drivers, Markdown mail, attachments, queues, notifications, DKIM/SES, bounce events | `lettre`, `askama`/`tera` mail, providers; Loco mailer | `net/smtp`, `gomail`, AWS SES/SendGrid providers; queues |
| Notifications | Mail + DB inbox; no broadcast/SMS/push/queue | mail/database/broadcast/SMS/push channels, queues, preferences | Custom/third-party crates | Libraries/custom implementations |
| Storage/uploads | `Storage` memory, `LocalDisk`, basic `S3Disk`, in-memory `Multipart.parse`; no streaming/S3 multipart/presigned PUT/MIME scan | Flysystem (local, S3, etc.), uploads, file validation, `Storage::fake` | `aws-sdk-s3`, `object_store`, `tower-http` limits/body streaming | AWS SDK, `minio`, multipart upload, streaming |
| Realtime/streaming | Local WebSocket frames/hub without sockets; external Reverb/Pusher; non-streaming SSE helper | Reverb/Echo, broadcasting, SSE, Octane | `tokio-tungstenite`, `axum` WebSocket/SSE, gRPC/Tonic | `gorilla/websocket`, `nhooyr`, SSE, gRPC |
| Observability | Manual Prometheus metrics, `DebugPanel`, liveness health; no automatic instrumentation, tracing/OTel, log rotation, audit log | Telescope/Pulse/Horizon, rotated logs, Sentry/Bugsnag, OpenTelemetry | `tracing` + `tracing-subscriber`, `opentelemetry`, `metrics`, `pprof`/flamegraph | `slog`/`zap`, Prometheus, OpenTelemetry, `pprof` |
| Config/secrets | `.env`, partial validation, `APP_KEY` validated; no config cache, cascade unused in starter | Config cache, `.env.{env}`, secrets, `config:cache` | `figment`/`config`, `envy`, secret managers | `viper`/`env`, secret managers |
| CLI/tooling | Installer + `migrate*`, `make:*`; no `route:list`, `queue:work`, `schedule:work`, `db:seed`, `config:cache`, `tinker`, `down/up`, `storage:link` | Complete Artisan | Cargo + `cargo audit/deny`, migrations, Loco CLI | `go tool`, `govulncheck`, `go test -race/-fuzz`, `pprof`, migrations |
| API/OpenAPI | Minimal OpenAPI emission from route table; manual `openapi.yaml`; no runtime validation or problem+json by default; no GraphQL/gRPC/JWT/OAuth2 | OpenAPI/Scramble, Sanctum/Passport, GraphQL (Lighthouse), validation | `utoipa`/`aide`, `serde`, gRPC/Tonic, OpenAPI codegen | `swaggo`, `oapi-codegen`, gRPC, GraphQL (`gqlgen`) |
| i18n | `Translator` with fallback, interpolation, and `one/other` plural; no per-locale rules or middleware/routing | Full localization with files, locale pluralization, middleware | `fluent`, `rust-i18n`, `gettext` | `go-i18n`, `golang.org/x/text` |
| Testing | Zero-socket `TestClient`/`TestResponse`, extensive framework tests; no E2E, fuzzing, mutation, integrated coverage | PHPUnit/Pest, Dusk, extensive mocking, parallel | `cargo test`, `proptest`, `loom`, `insta`, `mockall`; `cargo llvm-cov` | `testing`, `testify`, `httptest`, `-race`, `-fuzz`, `go-cov` |
| Supply chain | `package.lock` with hashes, installer with `SHASUMS256.txt`; no binary signing/SBOM/vulnerability audit | Composer audit, Dependabot, SBOM | `cargo audit`, `cargo deny`, `cargo vet`, SBOM | `govulncheck`, `go mod verify`, SBOM, artifact signing (cosign) |
| Ecosystem | Small in-house library, `vendor/*` by path/local | Huge (packages, Filament/Nova, Livewire, Inertia, Cashier, Scout, Socialite) | Growing ecosystem mature in infrastructure; Loco.rs as a "batteries included" framework | Huge standard ecosystem in backend/cloud |

### 2.2 Prioritized gaps

**P0 — blockers for production with real data**

- Unaudited cryptography/TLS (stated in README and docs). No Argon2id/bcrypt, no `APP_KEY`/`previous_keys` rotation, no envelope encryption (KEK/DEK) or key versioning; `Encrypter.encrypt_hex_digest` is actually HMAC and the name is misleading.
- `SignedUrl` signs only `path + expires`; it does not cover the query string, HTTP method, host, or scheme. Do not use it to authorize downloads/resources with query parameters.
- Throttling: not mounted by default; in the starter empty `peer_addr` ⇒ shared `"anonymous"` bucket; no limits for login/API; `CacheStore.Database` and `RateLimiter.Cache` do `has`→`put` and `increment` in separate steps (non-atomic under concurrency); use Redis/edge for multi-instance.
- Mail: `Mail.Log` is the starter default and logs the full message; no SMTP wired via `.env`; logs `0644`; no attachments or providers.
- MySQL: plain TCP, no TLS, no `caching_sha2_password`, no server-side prepared statements, custom escaping (`mysql_bind`), one connection per process; isolate network/TLS and audit injection.
- Missing authentication flows: registration, login, logout, single-use/revocable password reset, email verification, 2FA, passkeys, OAuth/OIDC/SAML, persistent remember-me, auth/guest middleware.
- In-memory uploads with no configurable maximum size in the app, no MIME/extension/antivirus/streaming validation; `LocalDisk` validates `..` but does not resolve symlinks inside the root.
- HTTP/S3/SQS/Reverb clients without a `Live` layer in the starter (Fake default), no documented SSRF/destination allowlist policy.
- `/health` is not readiness; it does not check DB/cache/queue; worker failures return an opaque 500.
- No production configuration validation beyond `APP_KEY`; `SESSION_SECURE=false` and other insecure defaults do not block boot.

**P1 — functional and operational parity**

- Starter does not wire Redis/S3/SQS/queues/broadcast/storage/SMTP or configurable session/cache drivers; several `.env` keys (`MAIL_*`, `REDIS_*`, `AWS_*`, `REVERB_*`, `BROADCAST_CONNECTION`) are inert unless the developer provides the layers manually. `BROADCAST_CONNECTION=memory` does not mount a service.
- No Eloquent-like ORM: no dynamic models, casts/accessors, observers, global scopes, model events, controlled lazy loading; relationships only through explicit functions.
- QueryBuilder without `group_by`/`having`, `union`, `FOR UPDATE`/locking, JSON operators, `whereRaw`/typed expressions; `<`/`>` correlations limited in SQLite.
- Migrations: no type change/full index/FK alter, no schema dump; seeders/factories without a `db:seed` command.
- Views: no loops (`each`), components/slots, template cache, or contextual escaping (URL/JS/CSS); raw `{{{ }}}` is a footgun; no Inertia/Livewire/Vite JS adapter; Tailwind requires a manual rebuild with Node.
- Validation: missing `unique`/`exists`, nested arrays/objects (the JSON parser ignores arrays and `null`), `file`/`image`/`mimes`, `regex`, `date`/`timezone`, `ip`, `mac`, `json`, conditional rules (`required_if`, etc.).
- Authorization: `Gate` with no per-model policies, roles/permissions, teams, or multi-tenancy.
- Sessions/cookies: no absolute timeout, IP/UA binding, concurrent session limit, global revocation, `SameSite` configurable from `.env`, `__Host-` cookie prefix; deterministic CSRF without mask (consider BREACH) and no Origin/Referer fallback.
- API/HTTP: no HTTP/2/3/TLS in the binary, no real streaming (SSE helper is buffered), no gRPC/GraphQL, no versioning/content negotiation, no runtime OpenAPI validation, no `problem+json` by default (opt-in), no body/header/request-time limits documented in the starter.
- Cache: no file/dynamodb, non-atomic locks/tags/remember in DB, no stampede protection; queues without supervisor, UI/Horizon, or `queue:work` in the console; scheduler without daemon/command; synchronous events only, no queued listeners or subscribers.
- Mail/notifications: no attachments, providers, queue, DKIM, bounce handling; notifications only mail+DB without broadcast/SMS/push.
- Observability: manual metrics without automatic middleware, no tracing/OpenTelemetry, no log rotation, no audit log, no pprof; liveness health only.
- i18n limited to an in-memory catalog with `one/other` plural; no per-locale rules, locale routing, or loading from files.
- CLI: missing `route:list`, `config:cache/clear`, `queue:work`, `schedule:work/run`, `db:seed`, `storage:link`, `down/up` (maintenance middleware only), `tinker`, `optimize`, generators for jobs/listeners/mail/policies/rules/tests/commands/observers, and a dependency audit command.
- Testing/quality: no browser E2E, fuzzing, property testing, mutation, integrated coverage, or external HTTP suite against the binary/worker pool; starter `blood lint` emits warnings (though exit 0) and its `blood-lint.json` is outdated relative to the repo.
- Outdated documentation: chapters mention a missing `demo/`, `docs/08-sql-and-migrations` when the file is `08-database-migrations-repositories`, "16 environment keys" when `config_keys()` lists 62, production tables that do not match `skeleton/public/index.blood`, and chapter 12 limits that contradict later improvements (rehash exists in chapter 15).

**P2 — ecosystem differences to accept**

- Laravel PHP: the main gap is the package and product ecosystem (Blade/Livewire/Inertia, Sanctum/Passport, Breeze/Fortify/Jetstream, Horizon, Telescope/Pulse, Scout, Cashier, Filament/Nova, Dusk).
- Rust: missing the maturity of the async/HTTP stack (`tokio`/`hyper`/`axum`/`tower`), audited crypto (`rustls`/`ring`/`argon2`), `sqlx` with compile-time verified SQL, `serde`/`utoipa`/`tracing`/OTel, gRPC/HTTP2/3, and `cargo audit/deny/vet` tooling.
- Go: missing the robustness of `net/http` (TLS/HTTP2/timeouts/graceful shutdown), `database/sql`/`pgx`/`sqlc`/GORM, goose/atlas migrations, contextual `html/template`, `gorilla/websocket`/gRPC/OTel/pprof, and `govulncheck`/race/fuzz.

### 2.3 What is already good and worth preserving

- Statically typed Blood with explicit effects/capabilities and no dynamic dispatch; the `needs`/`fails` contract makes service access visible.
- Parameterized values in the `sql`/`SqlRepository`/`QueryBuilder` API (although the MySQL adapter interpolates them after escaping); identifiers quoted per dialect.
- Default security headers on all responses, including 404/405/OPTIONS; CSP with hashes for the starter's inline scripts; HSTS in production.
- CSRF in the `web` group, `HttpOnly`/`SameSite` cookies, session rotation on login/logout, AES-GCM encrypted DB sessions, required and validated `APP_KEY` outside `local`/`testing`, `0600` SQLite and sidecars, `/docs` disabled in production, strict name validation with traversal blocking.
- Zero-socket `TestClient`/`TestResponse`, extensive framework test suite (security, crypto, transport, scale), and 5xx error details hidden from the client in production.

---

## 3. External lab preparation

Do not modify the real app during destructive tests. Work on a copy:

```sh
export PATH="$HOME/.blood/bin:$PATH"
APPSRC=/Users/fefo/Developer/Sites/testing
LAB=/tmp/testing-audit-$(date +%s)
cp -R "$APPSRC" "$LAB"
rm -f "$LAB"/database/database.db* "$LAB"/.env.swp
cd "$LAB"

blood --version
blood check
blood test
blood lint || true   # in 0.31.9 returns 0 but prints advice warnings
```

If `/docs` or `/health` fail in the real app with `blood failure: sql.Error`, inspect `.env`: the observed state in `testing` was `APP_ENV=production` + `DB_CONNECTION=mysql` with no MySQL service listening. For the lab, force environment variables (they take precedence over `.env`):

```sh
export BASE='http://127.0.0.1:18080'
export STRONG_KEY="base64:$(openssl rand -base64 32)"
export APP_ENV=testing
export APP_HOST=127.0.0.1
export APP_PORT=18080
export DB_CONNECTION=sqlite
export DB_DATABASE=./audit.db
export APP_KEY="$STRONG_KEY"
export SESSION_SECURE=false
blood run
```

On macOS/Linux use another terminal for `curl`. **Do not use `path` as a variable name in zsh** (it breaks `PATH`); use `u`, `p`, or `url`.

For the production profile, build the binary and start it on another port:

```sh
blood build laravel.main -o /tmp/audit-app
APP_ENV=production APP_HOST=127.0.0.1 APP_PORT=18081 \
DB_CONNECTION=sqlite DB_DATABASE=./audit-prod.db \
APP_KEY="$STRONG_KEY" SESSION_SECURE=true \
/tmp/audit-app
```

---

## 4. Step-by-step external tests

### 4.1 Build, tests, and binary gate

```sh
blood check
blood test
blood lint
blood build laravel.main -o /tmp/audit-app
/tmp/audit-app --help >/dev/null 2>&1 || true
```

**Expected:** `blood check` ok; `blood test` with no failures; `blood build` produces an executable binary. **Record:** test count, lint warnings (do not ignore `advice` without reviewing it), binary SHA-256 if published.

### 4.2 Base HTTP functionality (`testing` profile)

```sh
for u in / /health /api/health /assets/app.css /docs /docs/README.md /docs/es/README.md /missing; do
  code=$(curl -sS -o /dev/null -w '%{http_code}' --max-time 5 "$BASE$u")
  loc=$(curl -sSI --max-time 5 "$BASE$u" | awk 'tolower($1)=="location:"{print $2}' | tr -d '\r')
  printf '%-24s %s %s\n' "$u" "$code" "$loc"
done

curl -sS --max-time 5 "$BASE/health"
curl -sS -D - -o /dev/null --max-time 5 "$BASE/api/health" | grep -iE '^(HTTP|content-type)'
curl -sS -D - -o /dev/null -X POST --max-time 5 "$BASE/api/health" | grep -iE '^(HTTP|allow)'
curl -sS -D - -o /dev/null -X OPTIONS --max-time 5 "$BASE/api/health" | grep -iE '^(HTTP|allow)'
```

**Expected:** `200 /health` with `{"status":"ok"}`; `302 /docs` to `/docs/README.md`; `404 /missing`; `405` with `Allow` for wrong method; `204` with `Allow` for OPTIONS. **Record** any difference.

### 4.3 Security headers, CSP, and cookies

```sh
curl -sSI --max-time 5 "$BASE/" | grep -iE '^(HTTP|content-security-policy|strict-transport-security|x-content-type-options|x-frame-options|referrer-policy|permissions-policy|cache-control|set-cookie)'
```

**Expected on HTML:** `X-Content-Type-Options: nosniff`, `X-Frame-Options: DENY`, `Referrer-Policy: strict-origin-when-cross-origin`, `Permissions-Policy` with camera/microphone/geolocation/payment disabled, `Cache-Control: no-store`, CSP with `default-src 'self'`, `object-src 'none'`, `base-uri 'self'`, `frame-ancestors 'none'`, and `sha256-...` hashes of the three inline scripts, `Strict-Transport-Security: max-age=31536000; includeSubDomains`.

Verify that the CSP hashes match the actual inline script content:

```sh
python3 - <<'PY'
import re, hashlib, base64, urllib.request
base = 'http://127.0.0.1:18080'
html = urllib.request.urlopen(base + '/').read().decode()
csp = urllib.request.urlopen(base + '/').headers.get('Content-Security-Policy', '')
body = re.sub(r'^\s*|\s*$', '', html, flags=re.S)
# Extract each <script> without src and compare sha256 with the CSP
scripts = re.findall(r'<script>(.*?)</script>', body, flags=re.S)
for s in scripts:
    digest = base64.b64encode(hashlib.sha256(s.encode()).digest()).decode()
    print('script hash', digest, 'present=', digest in csp)
PY
```

Cookies and session entropy:

```sh
for i in 1 2 3 4 5; do
  curl -sS -D - -o /dev/null --max-time 5 "$BASE/" | grep -i '^set-cookie:'
done

# Reuse a valid cookie and a forged one
JAR=$(mktemp)
curl -sS -c "$JAR" -o /dev/null --max-time 5 "$BASE/"
COOKIE=$(awk '$6=="laravel_session"{print $7}' "$JAR")
echo "cookie_len=${#COOKIE}"
curl -sS -D - -o /dev/null --max-time 5 -H "Cookie: laravel_session=attacker-id" "$BASE/" | grep -i '^set-cookie:'
```

**Expected:** different session values on each start without a cookie, length ~43 base64url, flags `HttpOnly; SameSite=Lax; Max-Age=86400` (and `Secure` in the HTTPS profile); an invented cookie is not reused, the server issues a new one. **Record:** whether `Secure` appears on local HTTP (it would be expected only if `SESSION_SECURE=true`) or whether `SameSite` is not the desired value.

Production profile (port 18081): repeat §4.3 and check `Secure` in `Set-Cookie` and that `/docs`, `/docs/README.md`, `/docs/es/README.md` return 404 and the home page contains no `href="/docs"`.

### 4.4 CORS

With `CORS_ALLOWED_ORIGINS` empty (base profile):

```sh
curl -sS -D - -o /dev/null -H 'Origin: https://evil.example' --max-time 5 "$BASE/api/health" | grep -iE '^(HTTP|access-control|vary)'
curl -sS -D - -o /dev/null -X OPTIONS -H 'Origin: https://evil.example' \
  -H 'Access-Control-Request-Method: GET' --max-time 5 "$BASE/api/health" | grep -iE '^(HTTP|access-control|vary)'
curl -sS -D - -o /dev/null -H 'Origin: https://evil.example' --max-time 5 "$BASE/" | grep -iE '^(HTTP|access-control|vary)'
```

**Expected:** no `Access-Control-Allow-Origin` header. Then restart with `CORS_ALLOWED_ORIGINS=https://spa.test` and verify:

```sh
curl -sS -D - -o /dev/null -H 'Origin: https://spa.test' --max-time 5 "$BASE/api/health" | grep -iE '^(HTTP|access-control|vary)'
curl -sS -D - -o /dev/null -X OPTIONS -H 'Origin: https://spa.test' \
  -H 'Access-Control-Request-Method: GET' --max-time 5 "$BASE/api/health" | grep -iE '^(HTTP|access-control|vary|allow)'
curl -sS -D - -o /dev/null -H 'Origin: https://spa.test' --max-time 5 "$BASE/health" | grep -iE '^(HTTP|access-control|vary)'
```

**Expected:** `Access-Control-Allow-Origin: https://spa.test`, `Vary: Origin`, `Access-Control-Allow-Credentials: true` only on allowed `/api/*`; the HTML route `/health` must not receive CORS; an unlisted `Origin` must not receive `Access-Control-Allow-Origin`.

### 4.5 Traversal, sensitive files, and information leakage

```sh
for u in \
  '/docs/../.env' '/docs/..%2f.env' '/docs/%2e%2e%2f.env' \
  '/docs/README.md%00.txt' '/docs/.env.md' '/docs/README.MD' \
  '/docs/..%252f.env' '/docs/es/../.env' \
  '/.env' '/../.env' '/database/database.db' '/storage/logs/laravel.log' \
  '/docs/missing.md' '/docs/es/missing.md'; do
  code=$(curl -sS --path-as-is -o /tmp/audit_trav.html -w '%{http_code}' --max-time 5 "$BASE$u")
  leak=$(grep -cE 'APP_KEY|DB_PASSWORD|MAIL_PASSWORD|SECRET' /tmp/audit_trav.html || true)
  printf '%-30s %s leak=%s\n' "$u" "$code" "$leak"
done

curl -sS --path-as-is -o /dev/null -w '/docs/%%52EADME.md -> %{http_code}\n' --max-time 5 "$BASE/docs/%52EADME.md"
```

**Expected:** all dangerous variants return 400/404 and `leak=0`; `/docs/%52EADME.md` 200 (correct decoding); the contents of `.env`, DB, or logs never appear. In production, `/docs/*` must be 404 even for valid files. Repeat with `APP_DEBUG=true` in `APP_ENV=production` to verify that debug is still forced off (generic 5xx messages, no stack traces).

### 4.6 Safe startup with an invalid `APP_KEY`

```sh
cd "$LAB"
for k in '' 'laravel-bloodline-dev-key-change-me' 'x' \
         'production-key-0123456789abcdef' 'xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx' \
         'base64:eHh4eHh4eHh4eHh4eHh4eA==' 'base64:not-base64!!'; do
  out=$(APP_ENV=production APP_KEY="$k" DB_CONNECTION=sqlite DB_DATABASE=./k.db \
        APP_PORT=18099 /tmp/audit-app 2>&1)
  code=$?
  printf 'key=%-45q exit=%s msg=%s\n' "$k" "$code" "$(echo "$out" | tail -1 | cut -c1-120)"
done
```

**Expected:** all weak keys exit with a non-zero code (`laravel.ConfigError`) before listening. A strong key starts the server. Also verify that the error message does not print the full key.

### 4.7 SQLite database and DB failures

SQLite profile:

```sh
stat -f '%Lp %N' audit.db audit.db-wal audit.db-shm 2>/dev/null || stat -c '%a %n' audit.db audit.db-wal audit.db-shm
curl -sS --path-as-is -o /dev/null -w 'GET /database/database.db -> %{http_code}\n' --max-time 5 "$BASE/database/database.db"
```

**Expected:** permissions `600` for DB and sidecars; GET 404. Delete `audit.db*` with the server stopped, restart, and verify that it recreates the schema/sessions and works again. Test an unavailable DB (for example a MySQL profile with a closed port or `DB_CONNECTION=mysql DB_PORT=1`): the process must fail at startup or return a generic 5xx without credentials/stack trace, never serve data with a dead connection. If MySQL/PostgreSQL is used, also test invalid credentials, private network/TLS, and concurrency.

SQL injection test (only on a real or lab application route that queries the DB; never against third parties): send `' OR 1=1 --`, `\`, NUL, double quotes, and multibyte UTF-8 in parameters; the repository/QueryBuilder must treat everything as data (`?`/binding). In MySQL, since there are no prepared statements, specifically review `mysql_bind` escaping and the connection charset.

### 4.8 Lab for CSRF, XSS, validation, session/auth, throttle, and signed URL

Add the lab routes and controller from **Appendix A** to the disposable copy, run `blood check`, restart the server, and run:

```sh
BASE=http://127.0.0.1:18080
JAR=$(mktemp)
rm -f "$JAR"

# Reflected XSS through the escaped view engine
curl -sS --max-time 5 "$BASE/lab/reflect?q=%3Cscript%3Ealert(1)%3C%2Fscript%3E"; echo

# CSRF + validation + session
curl -sS -c "$JAR" -o /tmp/audit_home.html --max-time 5 "$BASE/"
TOKEN=$(python3 -c "import re;print(re.search(r'name=\"_token\" value=\"([^\"]+)\"',open('/tmp/audit_home.html').read()).group(1))")
printf 'token_len=%s\n' "${#TOKEN}"

curl -sS -o /tmp/out.txt -w 'no token: %{http_code} ' -b "$JAR" -X POST -d 'name=Ada' --max-time 5 "$BASE/lab/echo"; cat /tmp/out.txt; echo
curl -sS -o /tmp/out.txt -w 'with token: %{http_code} ' -b "$JAR" -X POST -H "X-CSRF-Token: $TOKEN" -d 'name=Ada' --max-time 5 "$BASE/lab/echo"; cat /tmp/out.txt; echo
curl -sS -o /dev/null -w 'tampered token: %{http_code}\n' -b "$JAR" -X POST -H "X-CSRF-Token: 00${TOKEN:2}" -d 'name=Ada' --max-time 5 "$BASE/lab/echo"

curl -sS -o /tmp/val.json -w 'invalid validation: %{http_code}\n' -b "$JAR" -X POST \
  -H "X-CSRF-Token: $TOKEN" -H 'Accept: application/json' -d 'name=A&email=nope' --max-time 5 "$BASE/lab/validate"; cat /tmp/val.json; echo
curl -sS -o /tmp/val.txt -w 'valid validation: %{http_code} ' -b "$JAR" -X POST \
  -H "X-CSRF-Token: $TOKEN" -d 'name=Ada&email=ada%40example.com' --max-time 5 "$BASE/lab/validate"; cat /tmp/val.txt; echo

# Session rotation on authentication
OLD=$(awk '$6=="laravel_session"{print $7}' "$JAR")
RESP=$(curl -sS -D - -o /dev/null -b "$JAR" -X POST -H "X-CSRF-Token: $TOKEN" -d '' --max-time 5 "$BASE/lab/login")
echo "$RESP" | grep -iE '^(HTTP|location|set-cookie)'
NEW=$(echo "$RESP" | awk 'tolower($1)=="set-cookie:"{print $2}' | cut -d';' -f1)
curl -sS -o /tmp/me_new.txt -w 'new me: %{http_code} ' -H "Cookie: $NEW" --max-time 5 "$BASE/lab/me"; cat /tmp/me_new.txt; echo
curl -sS -o /tmp/me_old.txt -w 'old me: %{http_code} ' -H "Cookie: $OLD" --max-time 5 "$BASE/lab/me"; cat /tmp/me_old.txt; echo

# Throttle: 3 allowed, 4th denied
for i in 1 2 3 4; do curl -sS -o /dev/null -w "throttle $i: %{http_code}\n" --max-time 5 "$BASE/lab/throttle"; done
curl -sS -D - -o /dev/null --max-time 5 "$BASE/lab/throttle" | grep -iE '^(HTTP|retry-after|x-ratelimit)' || true

# Signed URL: path, expiry, and query integrity
URL=$(curl -sS --max-time 5 "$BASE/lab/signed?issue=1"); echo "url=$URL"
curl -sS --max-time 5 "$BASE$URL"; echo
TAMPERED=$(echo "$URL" | sed 's/file=report-one/file=secret/')
curl -sS --max-time 5 "$BASE$TAMPERED"; echo
BADSIG=$(echo "$URL" | sed 's/signature=./signature=0/')
curl -sS -o /dev/null -w 'tampered signature: %{http_code}\n' --max-time 5 "$BASE$BADSIG"
```

**Expected and observed result in 0.31.9:**

| Test | Expected | Observed |
| --- | --- | --- |
| XSS reflection | `<script>` escaped as `&lt;script&gt;` | OK |
| CSRF without token / tampered | 419 | 419 |
| CSRF with token + cookie | 201 `ok:Ada` | OK |
| Invalid validation | 422 with `message`/`errors` | OK |
| Valid validation | 201 | OK |
| Login rotates session | new cookie valid and old one invalid (`user:0`) | OK (`old != new`) |
| Throttle | 3×200, 4th 429 + `Retry-After`/`X-RateLimit-*` | OK |
| Signed URL with intact query | 200 `signed-ok:report-one` | OK |
| **Signed URL with `file` altered** | **403** | **FAIL: 200 `signed-ok:secret`** |
| Tampered signature | 403 | OK |

The `SignedUrl` query failure is reproducible: do not use `SignedUrl` to authorize query parameters until it signs the full path with canonical query and the HTTP method (or change the design to include that data in the signed path).

Additional throttle/proxy test: the starter leaves `peer_addr` empty (`Request.from_http` in `Kernel.blood`), so a route with `Throttle` and no cookie uses the key `"anonymous"`. Send 3 requests with different cookies/`X-Forwarded-For` headers and check that the 4th is already 429: this confirms that the quota is global per route, not per client. To fix it temporarily in the app, use `Request.from_http_with_peer` with the real peer IP (or an identity cookie) and do not trust `X-Forwarded-For` unless `APP_TRUSTED_PROXIES` is configured correctly.

### 4.9 Logs, observability, and errors

```sh
tail -n 20 storage/logs/laravel.log
grep -nE 'APP_KEY|DB_PASSWORD|MAIL_PASSWORD|Authorization|Bearer' storage/logs/laravel.log || true
stat -f '%Lp %N' storage/logs/laravel.log 2>/dev/null || stat -c '%a %n' storage/logs/laravel.log
curl -sS -D - --max-time 5 "$BASE/missing" | head -20
```

**Expected:** JSON lines with `level`, `message`, `request_id`; no secrets or tokens in logs; restricted log permissions (the starter created `0644`; harden to `0600`/`0640` or use journald); `404` keeps headers; `5xx` does not expose details in production. Check that `/health` does not serve as readiness if the DB is down: today `HealthController` always returns 200; add a route that uses `Health.ready()` or expand the contract.

### 4.10 Robustness and limits tests

- **Methods and protocol:** `TRACE /` must be 405/404 without echo; send malformed raw requests with `nc`/`printf` (invalid request line, headers without `Host`, contradictory `Content-Length` and `Transfer-Encoding`, path with `%00`/invalid UTF-8) and verify 400/431/closed without server crash.
- **Size limits:** send 1 MB, 10 MB, and >20 MB bodies to a lab route that reads them; verify that the proxy (`client_max_body_size`) and the app reject them in a controlled way and that the worker does not consume unbounded memory. `Multipart.parse` loads everything into memory: do not expose large uploads without a limit.
- **Worker pool availability:** run load with `hey`/`ab`/`k6` against `/` and `/health`; confirm that `/health` keeps responding while slow handlers run (if a lab handler with `sleep` is added), that workers are not exhausted, and that child errors do not break the parent process.
- **Resilience:** kill a child worker during a burst of requests, fill the log disk, remove permissions on `storage/logs`, and confirm that the server keeps responding or fails explicitly and is logged; it must not silently return 200 on DB/mail/queue failures.
- **Optional scanners:** on your own authorized environment, `nmap -sV -p 18080 127.0.0.1` (it must be loopback-only), OWASP ZAP baseline (`docker run --rm -t zaproxy/zap-stable zap-baseline.py -t "$BASE" -r zap.html` with `host.docker.internal` if applicable), and `curl`/route-fuzzing scripts. Do not run scanners against third-party systems.

### 4.11 Deployment, TLS, and operations

- Build the release binary and run it under systemd with a dedicated user, `NoNewPrivileges`, `ProtectSystem`, `ReadWritePaths` only for `storage` and DB, `.env` `0600`, `SESSION_SECURE=true`, `APP_DEBUG=false`, `APP_ENV=production`.
- Expose only Nginx/Apache TLS on 443 in front of `127.0.0.1:8080`; verify with `openssl s_client -connect host:443 -tls1_2` and `-tls1_3`, HTTP→HTTPS redirect, HSTS at the edge or in the app (do not duplicate), and that the app port is not reachable from the Internet.
- Test DB and `.env` backup/restore, `APP_KEY` rotation (invalidates sessions/encrypted data: plan for it), update with `laravel-blood --update` reviewing the file list before overwriting, and startup after reboot with persistent DB sessions.
- If Redis/S3/SQS/SMTP/broadcast are used: explicitly wire the `Live`/`Smtp`/`S3Disk`/`SqsQueue`/`Broadcast.Reverb` layers (the starter does not do so today), with TLS/credentials outside versioned `.env` and failure tests (fail-closed or defined degradation).

### 4.12 Dependencies, supply, and contracts

- Verify `package.lock` with `blood pkg fetch`/commit and hash review; there is no `blood audit`/SBOM/release signing yet, so document manual review and verify the installed release's `SHASUMS256.txt` (`grep` + `shasum -a 256`).
- `npx --yes @redocly/cli@latest lint openapi.yaml` (0 errors/warnings) and compare `openapi.yaml` against the actually registered routes; today OpenAPI emission is minimal and the contract is manual.
- Search for accidentally committed secrets (`git grep -nE 'APP_KEY=|DB_PASSWORD=|SECRET='`), check `.env` permissions (`600`), and ensure `.gitignore` excludes `.env` and `database/*.db*`.

---

## 5. Exit criteria ("100% functional" and security gate)

Do not declare production readiness until every one of these points has attached evidence (commands, output, date, commit/tag):

**Functionality**
- [ ] `blood check`, `blood test`, `blood build` green; `blood lint` with no unjustified warnings.
- [ ] Every route in `openapi.yaml` responds with the expected codes/bodies/headers in `local/testing` and `production`.
- [ ] Migrations apply from scratch, are idempotent, and rollback/backup has been tested.
- [ ] Login/logout/session/CSRF/validation/404/405/5xx errors tested end to end; sessions survive restart with DB.
- [ ] `/health` (liveness) and real readiness with DB/cache/queue verified; a DB failure does not return a false 200.
- [ ] Concurrent load with a stable worker pool; JSON logs with `request_id`; no orphan workers.

**Security**
- [ ] Strong `APP_KEY`, `.env` `0600`, DB/SQLite `0600`, restricted logs, secrets out of git.
- [ ] `SignedUrl` fixed to sign query/method/host (or forbidden for authorization parameters).
- [ ] Throttle per real client with `peer_addr`/trusted proxy and limits on login/API; tested with concurrency and restarts.
- [ ] Mail/SMTP/Redis/S3/SQS/broadcast wired with TLS/credentials; no `Mail.Log` leaking emails in production.
- [ ] MySQL/PostgreSQL with TLS or private network; SQL injection and multibyte test passed; no `mysql_native_password` exposed.
- [ ] Complete auth with single-use/revocable reset, email verification, Argon2id/bcrypt hashing or documented acceptance of PBKDF2, and audited crypto or formally accepted risk.
- [ ] Headers/CSP/HSTS/cookies/CORS/traversal/XSS/CSRF verified over real HTTPS; ZAP/pen-test with no open high/critical findings.
- [ ] Uploads with maximum size, type validation, storage outside webroot, and no traversal/symlink; body/header/time limits in proxy and app.
- [ ] Dependencies and binaries verified; `blood audit`/SBOM/signing incorporated or risk accepted; update and incident response procedure documented.

**Residual limitation**
- Unaudited Blood/TLS/crypto and the framework ecosystem remain the main risk; external tests reduce known risk, but they do not replace a formal audit or guarantee absolute security.

---

## Appendix A — Lab harnesses (disposable copy only)

These files were used to verify CSRF, validation, session/auth, throttle, and signed URL. **Do not include them in production.**

### A.1 `app/Http/Controllers/LabController.blood`

`now_ms()` is the helper from `app/Http/Controllers/WebHelpers.blood` in `namespace app`.

```blood
namespace app

pub fn lab_reflect(req: laravel.Request) -> laravel.Response {
    let q: str = req.query("q") ?? ""
    let data: laravel.Input = laravel.Input.from_pairs([("q", q)])
    let template: str = r#"<div id="reflect">{{ q }}</div>"#
    laravel.Response.html(200, laravel.View.render(template, data))
}

pub fn lab_echo(req: laravel.Request) -> laravel.Response {
    let name: str = req.input_value("name") ?? ""
    let body: str = "ok:$name"
    laravel.Response.text(201, body)
}

pub fn lab_validate(req: laravel.Request) -> laravel.Response {
    let result: laravel.ValidationResult = laravel.FormRequest.new(req).validate([
        ("name", "required|string|min:2|max:20"),
        ("email", "required|email"),
    ])
    if result.failed() {
        return result.to_response()
    }
    laravel.Response.text(201, "valid")
}

pub fn lab_throttle(req: laravel.Request, _settings: laravel.AppSettings) -> laravel.Response {
    let _ = req
    laravel.Response.text(200, "throttled-ok")
}

pub fn lab_signed(req: laravel.Request, settings: laravel.AppSettings) -> laravel.Response needs { std.sys.Clock } {
    let now: u64 = now_ms()
    if req.query("issue") is .Some(_) {
        let url: str = laravel.SignedUrl.temporary("/lab/signed?file=report-one", settings.app_key, 600_000, now)
        return laravel.Response.text(200, url)
    }
    if laravel.SignedUrl.verify(req, settings.app_key, now) {
        let file: str = req.query("file") ?? ""
        return laravel.Response.text(200, "signed-ok:$file")
    }
    laravel.Response.text(403, "invalid-signature")
}

pub fn lab_login(req: laravel.Request, _settings: laravel.AppSettings) -> laravel.Response needs { laravel.Sessions, std.sys.Clock } fails { sql.Error } {
    let now: u64 = now_ms()
    let session: laravel.Session = laravel.Sessions.begin(req, now)?
    laravel.Auth.login(mut session, 7)
    let cookie: laravel.Cookie = laravel.Sessions.commit(session, now)?
    laravel.Response.see_other("/lab/me").with_cookie(cookie)
}

pub fn lab_me(req: laravel.Request, _settings: laravel.AppSettings) -> laravel.Response needs { laravel.Sessions, std.sys.Clock } fails { sql.Error } {
    let now: u64 = now_ms()
    let session: laravel.Session = laravel.Sessions.begin(req, now)?
    let user: u64 = laravel.Auth.id(session) ?? 0
    let cookie: laravel.Cookie = laravel.Sessions.commit(session, now)?
    laravel.Response.text(200, "user:$user").with_cookie(cookie)
}
```

### A.2 `app/Http/Actions.blood` — add IDs

```blood
pub const ACTION_LAB_REFLECT: u32 = 10
pub const ACTION_LAB_ECHO: u32 = 11
pub const ACTION_LAB_VALIDATE: u32 = 12
pub const ACTION_LAB_THROTTLE: u32 = 13
pub const ACTION_LAB_SIGNED: u32 = 14
pub const ACTION_LAB_LOGIN: u32 = 15
pub const ACTION_LAB_ME: u32 = 16
```

### A.3 `app/Http/Kernel.blood` — add branches in `AppActions.run`

Inside `match action { ... }`, before `_ =>`:

```blood
ACTION_LAB_REFLECT => lab_reflect(req),
ACTION_LAB_ECHO => lab_echo(req),
ACTION_LAB_VALIDATE => lab_validate(req),
ACTION_LAB_THROTTLE => lab_throttle(req, settings),
ACTION_LAB_SIGNED => lab_signed(req, settings),
ACTION_LAB_LOGIN => lab_login(req, settings)?,
ACTION_LAB_ME => lab_me(req, settings)?,
```

### A.4 `routes/web.blood` — add routes inside `with_group("web", ...)`

```blood
web.get_action("/lab/reflect", app.ACTION_LAB_REFLECT)
web.name("lab.reflect")
web.post_action("/lab/echo", app.ACTION_LAB_ECHO)
web.name("lab.echo")
web.post_action("/lab/validate", app.ACTION_LAB_VALIDATE)
web.name("lab.validate")
web.get_action("/lab/signed", app.ACTION_LAB_SIGNED)
web.name("lab.signed")
web.get_action("/lab/me", app.ACTION_LAB_ME)
web.name("lab.me")
web.post_action("/lab/login", app.ACTION_LAB_LOGIN)
web.name("lab.login")
web.with(laravel.Middleware.Throttle(laravel.ThrottleConfig.per_minute(3)), |mut lab: laravel.Router<()>| {
    lab.get_action("/lab/throttle", app.ACTION_LAB_THROTTLE)
    lab.name("lab.throttle")
})
```

After editing: `blood check` must say `ok: check`. To clean up the lab, stop `blood run` and delete the `/tmp/testing-audit-*` copy; never copy these routes to the real project.

---

## 6. Fix status (0.32.0)

The P0/P1 gaps detected in the audit were fixed or mitigated in 0.32.0 and tracked as issues #10–#23:

- **#10 `SignedUrl`**: now signs HTTP method + path with canonical sorted query + expiration; added `sign_method` / `temporary_method` and tampering tests.
- **#11 throttle**: the starter resolves the peer from proxy headers only if `APP_TRUSTED_PROXIES` is configured, mounts route limiting (`RATE_LIMIT_PER_MINUTE`, default 120), and documents that the port must stay on loopback behind the proxy.
- **#12 mail**: the starter wires `Mail.Smtp(SmtpConfig.from_config(config))` on all database branches and `Log.File` creates/adjusts the log to `0600`; `Mail.Log` remains only as an explicit development/test layer.
- **#13 drivers**: the starter provides `HttpTransport.Live`/`http.Client.Live`/`http.DnsLookup` and `Broadcast.Configured` (Memory or Reverb/Pusher depending on `.env`), plus SMTP; S3/SQS/Redis queue/storage remain configurable constructors for application code.
- **#14 cache/rate limit**: `CacheStore.Database` uses transactions with locking/atomic updates for `put`/`increment`/locks/tags; `RateLimiter.Cache` uses `increment_with_ttl`; `CacheStore.Memory` serializes compound operations.
- **#15 readiness**: the starter exposes `/ready` and `/api/ready` through `Health.ready()` with `SELECT 1` and safe 503.
- **#16 worker errors**: the child captures status/stderr; the parent logs the failure with method/path and returns a safe structured error instead of `Worker response was not valid JSON`.
- **#17 configuration**: `validate_app_settings` requires `SESSION_SECURE=true` and a valid `SESSION_SAME_SITE` outside `local`/`testing`; the starter uses `Config.load_cascade`; SameSite is configurable.
- **#18 action tokens**: added `ActionTokens` with SQL storage, BLAKE3 hash, atomic single-use consumption, credential fingerprint, revocation, and cleanup; the starter reset/verification flow uses it.
- **#19 auth**: the starter includes registration, login, logout, protected account, signed remember-me, password reset, email verification, and `Auth.require_user`/`require_guest` guards; auth/guest/can middleware remain documented as handler guards due to kernel service restrictions.
- **#20 MySQL**: the explicit warning in README and docs about plain TCP, `mysql_native_password` authentication, and escaping-based interpolation is kept; production requires TLS at a trusted proxy and a private network. Native TLS, server prepared statements, and full pooling remain outside 0.32.0 and are documented as a known limitation of this layer.
- **#21 uploads/storage**: `MultipartConfig` with body/file/field/part limits, type/extension/safe-name helpers, and `LocalDisk` with canonical resolution that rejects symlinks outside the root.
- **#22 parity**: added `ip`/`ipv4`/`ipv6`/`mac`/`date`/`json` validation rules and `route:list`/`config:validate` commands; the rest of the backlog is inventoried in section 2.
- **#23 docs**: documentation updated (keys, cascade, SignedUrl, ActionTokens, uploads, auth, links) and `skeleton/blood-lint.json` synchronized with the repo.
