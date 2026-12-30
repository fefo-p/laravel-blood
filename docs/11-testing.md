# 11 — Testing

Blood has first-class tests: `blood test` discovers `test "..." { ... }` blocks in package files and `*_tests.blood` files across the workspace. Laravel Bloodline provides `Test`, `TestClient`, and `TestResponse` for zero-socket HTTP testing, plus `http.call` for real wire parsing.

## Test structure

```blood
namespace laravel

test "home page responds with security headers" {
    provide {
        std.sys.Clock.Fixed,
        std.sys.Random.Fixed,
        sql.sqlite.Memory,
        laravel.Sessions.Memory,
        laravel.CacheStore.Memory,
        laravel.Mail.Memory,
        laravel.Log.Memory,
        laravel.RateLimiter.Memory,
        app.AppActions(AppSettings.default()),
        app.Http(AppSettings.default()),
    } {
        let application: laravel.Application<()> = laravel.build_app()
        let client: laravel.TestClient = laravel.TestClient.new()
        let res: laravel.TestResponse = client.get(application, "/")
        assert res.status_is(200)
        assert res.has_header_value("X-Frame-Options", "DENY")
    }
}
```

- `provide { ... }` wires explicit layers for each test. Do not rely on default service layers in tests; provide `Log.Memory`, `RateLimiter.Memory`, `Sessions.Memory` or `Sessions.Database`, `CacheStore.Memory` or `CacheStore.Database`, `Mail.Memory`, the DB layer, `app.AppActions(settings)`, and (for wire checks) `app.Http(settings)`.
- `std.sys.Clock.Fixed` is required by `Application.dispatch`/`TestClient` (`std.perf.now_ns`), and `std.sys.Random.Fixed` by `Sessions.Memory`/`Sessions.Database`, `sql.sqlite.Memory`, and `sql.sqlite.Open` (SQLite seeds `random()`/`randomblob()`).
- PostgreSQL layers also need `crypto.Crypto` and `tls.Tls`; provide `crypto.Unaudited`/`tls.Unaudited` (or `tls.Disabled` to fail closed) around `sql.pg` setup and `Pooled`.
- Tests omit `fails` rows; `?` inside a test fails the test on error. Tests can use `std.r#test.TempDir` and `std.sys.Fs` with `provide { std.sys.SystemFs, std.sys.SystemEnv }`.
- Test files should not be compiled into the production binary; keep them in `tests/` or `*_tests.blood` sibling files (the starter test lives in `tests/Feature/app_tests.blood`).

Run commands:

```sh
blood test                 # all workspace tests
blood test -k "contact"    # filter by test name substring
blood test --list          # list tests
blood test 'test name'     # exact/substring selection
```

## TestResponse assertions

`TestClient` remembers cookies and default headers across requests (`with_header`, `set_cookie`, `clear_cookies`, `cookie(name)`, `follow`). `TestResponse` exposes:

- `status`, `headers`, `body`
- `header(name)`, `header_values(name)`, `text()`
- `json<T>() fails { std.json.Bad }` (call once with `?`: `let health: app.Health = res.json<app.Health>()?`)
- `cookie(name)`, `cookies()`
- `is_ok`, `is_redirect`, `is_client_error`, `is_server_error`
- `status_is(code)`, `see(needle)`, `location()`, `redirects_to(location)`, `has_header_value(name, value)`
- `TestResponse.from_response(response)`

`Test.get/post_json/post_form/put_json/patch_json/delete/request` drive pure `Application<S>` apps through `Application.handle` with explicit state (no services, no action routes). `Test.dispatch(app, state, req)` drives `Application.dispatch` and needs `{ Actions, Log }`. `TestClient` is for `Application<()>` with action routes and middleware.

## Testing web forms and CSRF

```blood
let page: laravel.TestResponse = client.get(application, "/contact")
assert page.status_is(200)
let cookie: str = client.cookie("laravel_session") ?? ""
let token: str = laravel.Csrf.token(AppSettings.default().app_key, cookie)

let missing: laravel.TestResponse = client.post_form(application, "/contact", "name=Ada")
assert missing.status_is(419) && missing.see("CSRF token mismatch")

let submitted: laravel.TestResponse = client.post_form(
    application,
    "/contact",
    "_token=$token&name=Ada&email=ada%40example.com&message=Hello+from+the+test",
)
assert submitted.status_is(303) && submitted.location() == .Some("/contact")

let after: laravel.TestResponse = client.get(application, "/contact")
assert after.see("Thanks! Your message was received.")
```

- Parse form bodies manually or use `laravel.Request.post("/path").with_form("...")` for multi-line bodies.
- Test JSON form validation with `ValidationErrors` (`{ message, errors }`), 404 with `ErrorEnvelope`, and JSON CSRF failures with `Accept: application/json` (body is `ErrorEnvelope`).
- After `Auth.login`/logout, the session id rotates; fetch the new cookie from `client.cookie("...")` before deriving the next CSRF token.
- Flash messages appear once on the response after a redirect; fetching again should no longer show them.

## Testing API JSON

```blood
let invalid: laravel.TestResponse = client.post_json(
    application,
    "/api/projects",
    r##"{"name":"x","slug":"x","description":"short","points":-1,"accent_color":"nope"}"##,
)
assert invalid.status_is(422)
let errors: laravel.ValidationErrors = invalid.json<laravel.ValidationErrors>()?
assert (errors.errors.lookup("name") ?? []).len() == 1

let created: laravel.TestResponse = client.post_json(
    application,
    "/api/projects",
    r##"{"name":"API Project","slug":"api-project","description":"Created through the API.","points":5,"accent_color":"#10b981"}"##,
)
assert created.status_is(201)
let project: app.Project = created.json<app.Project>()?
assert project.slug == "api-project"
```

Use raw strings with enough hashes (`r##"..."##`) whenever JSON contains `"#10b981"`-style strings or escaped quotes. API routes in the `api` group do not need CSRF tokens.

## Testing services and persistence

```blood
test "database-backed sessions and cache survive layer restarts" {
    provide { std.sys.SystemFs, std.sys.SystemEnv } {
        let dir = std.r#test.TempDir.with_prefix("my-app-test")?
        defer std.r#test.TempDir.close_quiet(move dir)
        let db_path: str = std.path.join(std.r#test.TempDir.path(dir), "database.db")
        let settings: AppSettings = AppSettings.default()

        provide {
            std.sys.Clock.Fixed,
            std.sys.Random.Fixed,
            sql.sqlite.Open(db_path, .{}),
            laravel.Sessions.Database,
            laravel.CacheStore.Database,
            laravel.Log.Memory,
            laravel.Mail.Memory,
            app.AppActions(settings.clone()),
        } {
            laravel.CacheStore.put("k", "v", .None, 0)?
            assert laravel.Sessions.len()? == 0
        }

        provide {
            std.sys.Clock.Fixed,
            std.sys.Random.Fixed,
            sql.sqlite.Open(db_path, .{}),
            laravel.Sessions.Database,
            laravel.CacheStore.Database,
            laravel.Log.Memory,
            laravel.Mail.Memory,
            app.AppActions(settings.clone()),
        } {
            assert laravel.CacheStore.get("k", 0)? == .Some("v")
        }
    }
}
```

- `TempDir` paths persist across `provide` scopes within the test; `defer TempDir.close_quiet(move dir)` cleans up.
- Use `sql.sqlite.Open(db_path, .{})` to persist; `sql.sqlite.Memory` is fresh per `provide` block.
- Test `Mail.Memory` outbox with `laravel.Mail.len()` / `last()` / `messages()`; test logs with `laravel.Log.entries()` and `clear()` between phases.
- Persistence tests need `test_caps: [.Env]` in `package.blood` and `provide { std.sys.SystemFs, std.sys.SystemEnv }` around `TempDir`. Write files with `std.sys.write_text(path, text)?` and read with `std.sys.Fs.read_text(path)?`.

## Wire-level HTTP

`http.call` exercises the real `pkg/http` request/response adapter without opening a socket:

```blood
let health: http.Response = http.call(http.Method.Get, "/health")
assert health.status == 200
let parsed: app.Health = std.json.decode_bytes<app.Health>(health.body.as_bytes())?

let created: http.Response = http.call(
    http.Method.Post,
    "/api/status",
    "Content-Type: application/json",
    r#"{"ok":true}"#,
)
```

For a combined wire test include `std.sys.Clock.Fixed`, `std.sys.Random.Fixed`, DB/services, `app.AppActions(settings)`, and `app.Http(settings)`, then call `http.call` (the `Http` layer routes via `Application.dispatch` internally).

## Testing exceptions and debug mode

`blood.ErrorEnvelope { error, status }` decodes error responses. To test hidden 500s, drop a table (`let _ = sql.exec("DROP TABLE projects", [])?`) and assert the public response says `Internal Server Error` while `Log.entries()` contains an error line; then build an app with `AppSettings { debug: true }` (whose default `app_env` is `local`) via `build_app_with` and assert the detailed message is visible. Debug output is gated to `local`/`testing`; with `app_env: "production"` it stays hidden even when `debug: true`. Restore nothing—use a fresh `provide` block per test.

## Testing checklist

- Status codes and content type; security headers; cookies (`Set-Cookie` attributes).
- Validation failures (422 JSON or redirect + flash) and CSRF failures (419).
- Auth: guest redirect, invalid login, login/remember, logout, forbidden vs allowed gate checks.
- SQL CRUD, query filters/groups/aggregates/upsert, relationship lazy/eager/pivot/morph/persistence.
- Cache hits/invalidation, queue dispatch/work/retry, mail outbox, events, logs.
- Persistence across reopened SQLite file when using database layers.
- Run `blood lint` after writing tests; keep `ok: 0 lint findings`.

Next: [Chapter 12 — Advanced patterns and shipping](12-advanced-openapi-inertia-deployment.md).
