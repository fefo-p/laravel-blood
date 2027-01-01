# 04 — Routing, HTTP, and middleware

This chapter covers registering URLs, reading requests, building responses, grouping routes, using middleware, and understanding the error boundary.

## Route registration

All routes are registered on `laravel.Application<S>` inside `bootstrap/app.blood`, usually through helper functions in `routes/web.blood` and `routes/api.blood`.

```blood
// Plain handler route (no services):
web.get("/hello/{name}", hello_name)
web.name("hello")

// Service-aware action route (dispatched through AppActions):
web.get_action("/about", app.ACTION_ABOUT)
web.name("about")
```

Available methods on both `Router` and `Application`:

- `get`, `post`, `put`, `patch`, `delete`, `options`, `head`, `any`
- `get_action`, `post_action`, `put_action`, `patch_action`, `delete_action`, `options_action`, `head_action`, `any_action`
- `redirect(path, location)` → `302 Found`; `redirect_permanent(path, location)` → `301 Moved Permanently`
- `resource(path, ResourceActions { ... })` → RESTful action routes (see below)
- `group(prefix, |mut r| { ... })`, `with(mw, |mut r| { ... })`, `with_many(middleware, |mut r| { ... })`
- `name(name)` gives the most recently registered route a name; `name_group(prefix, |mut r| { ... })` prefixes names; `scope(prefix, name_prefix, |mut r| { ... })` sets both.

Every route helper that mutates an app or router takes `mut application` / `mut web`. Inside closures the parameter is already `mut`; call helper calls with `mut`.

### Parameters and precedence

```blood
web.get("/users/{id}", show_user)              // required parameter
web.get("/archive/{year}/{month?}", archive)   // optional parameter
web.get("/files/*path", files)                 // terminal wildcard, captures remaining path
```

- `req.param("id") -> Option<str>` returns a percent-decoded value.
- `req.param_u64("id") -> Option<u64>` parses a numeric parameter.
- Match precedence is static segment > `{parameter}` > optional > wildcard, left to right, regardless of registration order. Put `/users/new` and `/users/{id}` in any order; `new` wins for `/users/new`.
- Paths are normalized: duplicate slashes collapse and trailing slashes are trimmed (except `/`).
- `HEAD` falls back to a matching `GET` unless an explicit `HEAD` route exists.
- `OPTIONS` without an explicit route answers `204` with an `Allow` header. Wrong methods return `405` with `Allow`.

### Named routes and reverse URLs

```blood
let home: Option<str> = application.url("home", [])
let show: Option<str> = application.url("api.projects.show", [("id", "7")])
```

Unused parameters become form-encoded query fields. Unknown names or missing required parameters return `None`.

### Resource routes

```blood
// routes/api.blood
api.name_group("api.", |mut named: laravel.Router<()>| {
    named.resource("/projects", laravel.ResourceActions {
        index: app.ACTION_API_PROJECTS_INDEX,
        store: app.ACTION_API_PROJECTS_STORE,
        show: app.ACTION_API_PROJECTS_SHOW,
        destroy: app.ACTION_API_PROJECTS_DESTROY,
    })
})
```

`ResourceActions` has `index`, `create`, `store`, `show`, `edit`, `update`, `destroy`; zero ids are skipped. Routes use `{id}` and names `${last_path_segment}.index`, `.create`, `.store`, `.show`, `.edit`, `.update` (PATCH + PUT), `.destroy`. Wrap in `name_group("api.", ...)` inside the `/api` group so API route names do not collide with web route names.

### Redirect routes

```blood
web.redirect("/home", "/")
web.redirect_permanent("/legacy/projects", "/projects")
```

Redirect routes are `302`/`301` with a `Location` header and do not run a handler. The starter app uses a redirect so the docs link has a stable URL:

```blood
// Registered by the starter only when docs_enabled(settings.app_env) is true (local/testing).
web.redirect("/docs", "/docs/README.md")
web.name("docs")
web.get_action("/docs/{file}", app.ACTION_DOCS)
web.name("docs.page")
```

`docs_page` reads `docs/{file}` through `std.sys.Fs`, restricts names to `*.md` files without path traversal, and renders the Markdown to a styled HTML viewer page with the default `laravel_markdown` package (`markdown.document(content, "Documentation")`). Because `AppActions` calls it, its layer declares `needs { sql.Db, laravel.Sessions, std.sys.Fs }` (production `std.sys.Host` supplies Fs; tests provide `std.sys.SystemFs`). Outside `local`/`testing` the routes are not registered, `docs_page` also returns `404` as a defensive check, and the landing page hides its docs link.

## Requests

`laravel.Request` exposes the method, path, query, body, headers, cookies, route parameters, and JSON helpers:

```blood
@derive(std.Json, Eq, Show)
pub struct Payload {
    pub id: u64,
    pub title: str,
}

pub fn inspect(req: laravel.Request) -> laravel.Response {
    let method: str = req.method.as_str()
    let path: str = req.path
    let page: Option<str> = req.query("page")
    let title: str = req.input_value("title") ?? ""
    let all: laravel.Input = req.input()           // query + body + route params (body wins)
    let age: Option<u64> = all.u64("age")
    let header: Option<str> = req.header("X-Request-Id")
    let token: Option<str> = req.bearer()
    let cookie: Option<str> = req.cookie("laravel_session")
    let accepts_json: bool = req.wants_json()

    laravel.Response.json(200, Payload { id: 1, title })
}
```

- `req.input()` returns an `Input` bag; `Input.get(key) -> Option<str>`, `get_or`, `u64`, `i64`, `bool`, `pairs`, `keys`, `has`, `merge`, `remove`. JSON bodies are flattened with dot notation for nested objects (`"address.city"`).
- `Request.post("/x").with_json(...)`, `.with_form(...)`, `.with_header(...)`, `.with_bearer(...)`, `.with_cookie(...)` build requests in tests.
- `req.json<T>()` decodes a typed JSON body and fails `std.json.Bad`; `req.is_json()` checks `Content-Type`; `req.wants_json()` checks `Accept` for JSON/API clients.

## Responses

```blood
let text: laravel.Response = laravel.Response.text(200, "plain text")
let html: laravel.Response = laravel.Response.html(200, "<h1>Hello</h1>")
let created: laravel.Response = laravel.Response.json(201, payload)
let empty: laravel.Response = laravel.Response.no_content()
let redirect: laravel.Response = laravel.Response.see_other("/thanks")
let found: laravel.Response = laravel.Response.redirect("/new")
let permanent: laravel.Response = laravel.Response.redirect_permanent("/v2")
let missing: laravel.Response = laravel.Response.not_found()
let custom: laravel.Response = laravel.Response.new(418)
```

- `Response.with_header(name, value)` sets/replaces a header and returns the response (chaining: `laravel.Response.html(200, page).with_cookie(cookie)`).
- `with_added_header` appends repeated headers (`Set-Cookie`, `Vary`); headers with CR/LF or control bytes are rejected.
- `Response.content_type(value)` sets `Content-Type`; `Response.with_cookie(cookie)` adds `Set-Cookie`.
- `Response.text_body(r)` / `Response.json_body<T>(r)` inspect a response inside framework code or tests.
- `laravel.escape_html(text)` escapes `&`, `<`, `>`, `"`, and `'` for HTML output. Views escape automatically; use it when building HTML by hand.

## Middleware

`Application.new()` creates two named groups, `web` and `api`, each containing `Middleware.SecurityHeaders`. The starter app adds CSRF to `web` and configured CORS to `api` in `app/Providers/AppServiceProvider.blood` (never globally, and never on HTML routes):

```blood
// app/Providers/AppServiceProvider.blood
namespace laravel

pub fn register_middleware(mut app: laravel.Application<()>, settings: AppSettings) {
    let cors: laravel.CorsConfig = if settings.cors_allowed_origins.len() == 0 {
        laravel.CorsConfig {}
    } else {
        laravel.CorsConfig.origins(settings.cors_allowed_origins.clone())
    }
    app.add_group_middleware("api", laravel.Middleware.Cors(cors))
    app.add_group_middleware("web", laravel.Middleware.Csrf(laravel.CsrfConfig {
        secret: settings.app_key.clone(),
        session_cookie: settings.session_cookie.clone(),
    }))
}
```

`bootstrap/app.blood` calls `laravel.register_middleware(mut application, settings)`. Available middleware:

- `Middleware.SecurityHeaders` — adds `X-Content-Type-Options: nosniff`, `X-Frame-Options: DENY`, `Referrer-Policy: strict-origin-when-cross-origin`, `Permissions-Policy: camera=(), microphone=(), geolocation=(), payment=()`, and `Cache-Control: no-store` on HTML responses that did not set their own cache policy (tokens are embedded in rendered pages). Baseline security headers are also applied by `finish_pipeline` to every outcome, including `404`, `405`, automatic `OPTIONS`, handler errors, and route-table errors.
- `Middleware.SecurityHeadersConfigured(SecurityHeadersConfig)` — baseline headers plus configurable `Content-Security-Policy` (default `default-src 'self'; script-src 'self'; style-src 'self'; img-src 'self' data:; font-src 'self'; connect-src 'self'; object-src 'none'; base-uri 'self'; frame-ancestors 'none'; form-action 'self'`) and `Strict-Transport-Security` (`max-age=31536000; includeSubDomains`). Build from `SecurityHeadersConfig.production()`, add inline script hashes/nonces with `.with_script_hash(body)` / `.with_script_nonce(nonce)` / `.with_script_source(...)`, override the full policy with `.with_csp(...)`, set `.report_only` for report-only mode, or disable HSTS with `.with_hsts("")`. The starter registers this globally in `AppServiceProvider` and hashes its three inline layout scripts via `layout_script_bodies()`.
- `Middleware.Cors(CorsConfig)` — CORS response headers and automatic preflight handling. Defaults deny all cross-origin requests; `CorsConfig.origins([...])` reflects listed exact origins with `Access-Control-Allow-Credentials: true` and `Vary: Origin`; `CorsConfig.permissive()` allows `*` without credentials for genuinely public APIs. Disallowed preflights are not short-circuited (no `Access-Control-Allow-Origin` header).
- `Middleware.Csrf(CsrfConfig { secret, session_cookie, field_name, header_name })` — protects unsafe methods (`POST`/`PUT`/`PATCH`/`DELETE`) on routes in the group. Safe methods pass; missing/mismatched tokens return `419` (`CSRF token mismatch` or a JSON `ErrorEnvelope`).
- `Middleware.Before(fn(move Request) -> Option<Response>)` — short-circuits when returning `.Some(response)`.
- `Middleware.After(fn(move Request, move Response) -> Response)` — transforms responses in reverse order.

Scoped route middleware:

```blood
web.with(laravel.Middleware.SecurityHeaders, |mut scoped: laravel.Router<()>| {
    scoped.get("/private", handler)
})
```

Group middleware runs before route-scoped middleware. Global middleware runs for every outcome, including 404/405 and automatic OPTIONS. For automatic `OPTIONS`/`405` answers the framework runs the CORS middleware attached to the best matching path route (CSRF/auth route hooks do not run because no handler executes), so group CORS and preflight work when mounted on the `api` group without exposing HTML routes.

## Errors and debugging

- Unmatched paths answer `404`; wrong methods answer `405` with `Allow`; automatic `OPTIONS` answers `204` with `Allow`.
- `HandlerError { status, message }` (or `HandlerError.new(status, message)`) returned from an action fails the request with that status. For JSON requests the body is `{"error": "...", "status": ...}` (`laravel.ErrorEnvelope`); otherwise plain text.
- 5xx `HandlerError` messages are logged through `Log.error` and replaced with `Internal Server Error` unless `APP_DEBUG=true` in `local`/`testing` (or `Application.with_debug(true)` directly). 4xx messages are visible.
- `laravel.error_response(req, status, message)` builds the framework error answer manually.
- Route table conflicts/malformed patterns are stored in `Router.error()`; dispatching such an app returns `500` (details only in debug mode).

## Step-by-step: add a JSON API endpoint

1. Add `ACTION_API_STATUS: u32 = 4` in `app/Http/Actions.blood`.
2. Add a controller function:

```blood
// app/Http/Controllers/StatusController.blood
namespace app

@derive(std.Json, Eq, Show)
pub struct StatusPayload {
    pub status: str,
    pub name: str,
}

pub fn status_api(_req: laravel.Request, settings: laravel.AppSettings) -> laravel.Response {
    laravel.Response.json(200, StatusPayload {
        status: "ok",
        name: settings.app_name.clone(),
    })
}
```

3. Dispatch it in `AppActions.run`: `ACTION_API_STATUS => status_api(req, settings),`.
4. Register the route in `routes/api.blood` inside the `/api` group:

```blood
api.get_action("/status", app.ACTION_API_STATUS)
api.name("api.status")
```

5. Test with `curl -s -H 'Accept: application/json' http://127.0.0.1:8080/api/status` and add a `TestClient` test:

```blood
let res: laravel.TestResponse = client.get(application, "/api/status")
assert res.status_is(200)
let payload: app.StatusPayload = res.json<app.StatusPayload>()?
assert payload.status == "ok"
```

6. Note the API route is in the `api` group, so it is exempt from web CSRF. Web form POSTs still need `_token` (next chapters).

Next: [Chapter 5 — Views, partials, and Tailwind CSS v4](05-views-partials-and-tailwind.md).
