# 03 — Project layout and effects

This chapter explains how a generated Laravel Bloodline application is wired: workspace and package manifests, the `vendor/` layout, `.env` configuration, services/layers, `AppActions`, controllers, and boot steps.

## Packages and the vendor directory

A generated app contains a workspace root:

```blood
// workspace.blood
Workspace {
    members: [".", "vendor/*"]
    toolchain: "0.0.30"
    grants: [
        Grant { via: ["http", "schedule"], source: .Blood, caps: [.Clock] }
        Grant { via: ["http", "tls.io"], source: .Blood, caps: [.Fs, .Net] }
        Grant { via: ["sql.sqlite", "bsqlite"], source: .Blood, caps: [.Clock, .Fs, .Random, .Stdio] }
    ]
}
```

- `members: [".", "vendor/*"]` treats the project root as your app package and every immediate directory inside `vendor/` that has a `package.blood` as another workspace package.
- `toolchain` pins the Blood compiler (`0.0.30`).
- `grants` approve capability pass-through for transitive dependencies (`http` → `schedule`/`tls.io`, `sql.sqlite` → `bsqlite`) and must name a `source` (`.Blood` for the package store or `.Git { url, path? }` for a git source). Grants belong in the workspace root (or a standalone non-workspace package manifest), not in a member `package.blood`. A package that is declared as a direct `Dep` in any manifest (for example `pg`, `crypto`, or `tls`, which `public/index.blood` uses directly) carries its capabilities on that `Dep` edge and must not also appear in a root `Grant`.

The application package manifest at the project root:

```blood
// package.blood
Package {
    name: "app"
    version: "0.1.0"
    entry: "laravel.main"
    caps: [.Clock, .Env, .Fs, .Net, .Process, .Random, .Scheduler, .Stdio]
    test_caps: [.Env]
    deps: [
        Dep {
            name: "laravel_bloodline"
            source: .Path { path: "./vendor/laravel_bloodline" }
            caps: [.Clock, .Env, .Fs, .Net, .Process, .Random, .Scheduler, .Stdio]
        }
        Dep { name: "http", source: .Blood, caps: [.Clock, .Fs, .Net, .Process, .Random, .Scheduler] }
        Dep { name: "sql", source: .Blood, caps: [.Clock] }
        Dep { name: "sql.sqlite", source: .Blood, caps: [.Clock, .Fs, .Random, .Stdio] }
        Dep { name: "sql.pg", source: .Blood, caps: [.Clock, .Fs, .Net, .Random] }
        Dep { name: "pg", source: .Blood, caps: [.Clock, .Fs, .Net, .Random] }
        Dep { name: "crypto", source: .Blood }
        Dep { name: "tls", source: .Blood, caps: [.Fs] }
    ]
}
```

- `entry` names the default program (`laravel.main` in `public/index.blood`).
- `caps` bounds host access your package may provide/use; `test_caps` widens it for tests that need local filesystem persistence (`TempDir`, `SystemFs`, `SystemEnv`).
- `deps` lists every package this app references directly. Blood 0.0.30 rejects undeclared package references, so app files that use `http.*`, `sql.*`, `sql.sqlite.*`, `sql.pg.*`, `pg.*`, `crypto.*`, or `tls.*` must list those packages here even though `laravel_bloodline` also depends on them. `.Path` points at a workspace member; `.Blood` pulls an external stdlib/package dependency pinned in `package.lock`.
- The framework package itself declares the external Blood dependencies (`http`, `sql`, `sql.sqlite`, `sql.pg`, `config`) and their narrower `caps`.
- `package.lock` pins those external dependencies (14 with `crypto`). Keep it committed and run `blood pkg lock` after manifest changes.
- `sql.sqlite.Memory`/`sql.sqlite.Open` need `std.sys.Random` (provided by `std.sys.Host` at runtime; add `std.sys.Random.Fixed` to SQLite test scopes). PostgreSQL's `sql.pg` pool needs `crypto.Crypto` and `tls.Tls`: `public/index.blood` wraps `main` in `provide { std.sys.Host, crypto.Unaudited, tls.Unaudited }` (swap in audited layers or `tls.Disabled` to fail closed).

The base framework lives in `vendor/laravel_bloodline/`:

```text
vendor/
  laravel_bloodline/
    package.blood        # name: "laravel_bloodline", namespace laravel sources
    src/
      application.blood  # Application, Actions, HandlerError
      routing.blood      # Router, resources, redirects
      http.blood         # Request, Response, Input, Cookie
      packages.blood     # package catalog and package manager
      package_source.blood # release source provider (Git/Directory/None)
      ...
```

The generated base app installs only `laravel_bloodline`; optional first-party packages are installed on demand into `vendor/<package>/` (for example `laravel_docs` with its dependency `laravel_markdown`, `laravel_calendar`, `laravel_ai`, `laravel_graphql`, `laravel_aws`, ...). The package manager adds the matching `.Path` dep to `package.blood`, applies the package's `overlay/` files, copies docs when declared, and regenerates `app/InstalledPackages.blood`. Mentioning a package in code without a `deps`/`test_deps` entry fails `blood check` with `rejected undeclared_dep`. See [Chapter 18](18-packages-and-admin.md) for the catalog and admin/CLI workflows.

### Adding a future package

To add a package (for example an internal billing package), create `vendor/acme_billing/` with its own `package.blood` (see [Chapter 18](18-packages-and-admin.md#creating-a-custom-package) for the full custom-package walkthrough):

```blood
// vendor/acme_billing/package.blood
Package {
    name: "acme_billing"
    version: "0.1.0"
    caps: [.Clock, .Fs]
}
```

Put its sources under `vendor/acme_billing/src/` using **its own namespace**, for example:

```blood
// vendor/acme_billing/src/ledger.blood
namespace acme.billing

pub fn total_label(cents: i64) -> str {
    "Total: $cents cents"
}
```

Then add the dependency to the app manifest and use it by full namespace:

```blood
// package.blood — add inside deps:
Dep {
    name: "acme_billing"
    source: .Path { path: "./vendor/acme_billing" }
    caps: [.Clock, .Fs]
}
```

```blood
// app/Http/Controllers/HomeController.blood
let label: str = acme.billing.total_label(1200)
```

Run `blood check` after adding the dependency. The workspace wildcard `vendor/*` keeps the package in the workspace; each vendor package keeps its own namespace so packages never collide. The framework itself uses `namespace laravel`; your app code uses `namespace app`.

## Configuration with `.env`

`config/app.blood` defines `AppSettings` and `config_keys()`:

```blood
pub const APP_KEY_PLACEHOLDER: str = "laravel-bloodline-dev-key-change-me"

@derive(Eq, Show)
pub struct AppSettings {
    pub app_name: str = "Laravel Bloodline App",
    pub app_env: str = "local",
    pub app_version: str = "1.0.0",
    pub framework_version: str = "unknown",
    pub debug: bool = false,
    pub app_key: str = APP_KEY_PLACEHOLDER,
    pub session_cookie: str = "laravel_session",
    pub session_lifetime_ms: u64 = 86_400_000,
    pub session_secure: bool = false,
    pub cors_allowed_origins: Vec<str> = [],
}
```

`public/index.blood` loads `.env` on every start, validates the application key before opening the database, and hardens SQLite files before `sql.sqlite.Open`:

```blood
let base_config: laravel.Config = laravel.Config.load(".env", config_keys())?
let env_name: str = base_config.get("APP_ENV", "local")
let config: laravel.Config = laravel.Config.load_cascade(".env", env_name, config_keys())?
let settings: laravel.AppSettings = laravel.AppSettings.from_config(config)
settings.framework_version = load_framework_version()
laravel.validate_app_settings(settings)?
harden_sqlite_database(db_path)?
```

`APP_VERSION` sets the app version shown next to the app name in the footer and defaults to `1.0.0` when missing or empty; `framework_version` is loaded at boot by `load_framework_version()` from `vendor/laravel_bloodline/package.blood` so the footer shows the installed framework version. `config_keys()` lists every environment key the starter reads (app, session, rate limiting, database, mail, Redis, AWS, and broadcast settings); see `.env.example`. Missing keys use the defaults in `config/app.blood` and `config/database.blood`; invalid values fall back safely from typed getters. Outside `local`/`testing` boot also requires `SESSION_SECURE=true` and a valid `SESSION_SAME_SITE` (`Strict`, `Lax`, or `None`).

`APP_DEBUG` is only honored when `APP_ENV` is `local` or `testing` (`debug_enabled` in `config/app.blood`); every other environment forces debug mode off, and `build_app_with` applies the same gate when constructing the application.

`APP_TRUSTED_PROXIES` is a comma-separated list of proxy IPs/CIDRs trusted to supply forwarded client IP headers when throttling, `RATE_LIMITER` selects the starter's `cache` (database-backed `RateLimiter.Cache`, default) or `redis` (`RateLimiter.Redis`), and `HTTP_WORKERS` sets the bounded HTTP worker pool size (`0` = auto). `APP_KEY` is validated by `validate_app_key` in both `main` and `boot_app`/`boot_demo`: outside `APP_ENV` `local`/`testing`, an empty value, the starter/Helix placeholder, an invalid `base64:` value, a key with fewer than 32 bytes of key material, or a trivially repetitive key is refused (`laravel.ConfigError`). Generate a production key with `laravel-blood -k .` or `openssl rand -base64 32` (optionally prefixed with `base64:`). `CORS_ALLOWED_ORIGINS` is a comma-separated list of exact origins (`parse_cors_origins`) mounted only on the `api` middleware group; empty denies all cross-origin requests. `docs_enabled` limits the bundled `/docs` viewer to `local`/`testing`, and `harden_sqlite_database` pre-creates missing SQLite database files (and `chmod`s existing main/sidecar files) to `0600` before SQLite opens them.

Precedence: getter fallback → `.env` file → real process environment variables for keys in `config_keys()` → explicit `Config.with_override`. Example:

```sh
APP_PORT=9000 APP_DEBUG=true blood run
```

`.env` is read fresh on every `blood run` start, so restart after editing. Never commit `.env` (it is ignored); document new keys in `.env.example`.

## Services and layers

Framework capabilities are Blood **services** with swappable **layers**:

```blood
service Sessions {
    fn configure(cookie_name: str, ttl_ms: u64, cookie_secure: bool, same_site: str) fails { sql.Error }
    fn begin(req: Request, now_ms: u64) -> Session fails { sql.Error }
    fn commit(session: Session, now_ms: u64) -> Cookie fails { sql.Error }
    // ...
}
```

Production wires database-backed layers in `public/index.blood`:

```blood
provide { std.sys.Host, crypto.Unaudited, tls.Unaudited } {
    provide {
        sql.sqlite.Open(db_path, .{}),
        laravel.Sessions.Database,
        laravel.CacheStore.Database,
        laravel.Log.File("storage/logs/laravel.log"),
        laravel.Mail.Smtp(laravel.SmtpConfig.from_config(config)),
        laravel.RateLimiter.Memory,
        app.AppActions(settings.clone()),
        app.Http(settings.clone()),
    } {
        app.serve_app(config, settings, connection)?
    }
}
```

Tests wire fast in-memory layers:

```blood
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
} { /* ... */ }
```

Key rules:

- `provide { L1, L2, ... } { body }` builds layers once for the scope and tears them down in reverse order. Stateful `.Memory` layers live for that scope (one process or one test).
- A layer may declare `needs { OtherService }` (dependencies sorted automatically), `fails`, `let` boot steps, and `defer`/`errdefer`.
- `std.sys.Host` is the machine host used at program roots (`main`): it supplies Stdio, Clock, Random, Fs, Env, Net, etc. Only `pub fn main()` roots can provide it.
- A function that uses a service declares `needs { Service }` and propagates `fails { sql.Error }` (or handles errors with `try`/`catch`/`??`). Ordinary application controllers use `needs { laravel.Sessions }` etc.

See [Chapter 10](10-services-cache-queue-mail-events-log.md) for each service's operations.

## Actions, controllers, and the kernel

Because plain handler function pointers cannot call services, service-aware routes use explicit **action ids**:

```blood
// app/Http/Actions.blood
namespace app

pub const ACTION_HOME: u32 = 1
pub const ACTION_HEALTH: u32 = 2
pub const ACTION_ASSET_CSS: u32 = 3
```

Routes register the ids inside a middleware group:

```blood
// routes/web.blood
web.get_action("/", app.ACTION_HOME)
web.name("home")
web.get_action("/health", app.ACTION_HEALTH)
web.name("health")
```

The `AppActions` layer implements `laravel.Actions` and dispatches ids to controller functions:

```blood
// app/Http/Kernel.blood
namespace app

pub layer AppActions(move settings: laravel.AppSettings): laravel.Actions needs { sql.Db, laravel.Sessions } fails { sql.Error } {
    let booted: () = boot_app(settings)?

    fn run(action: u32, req: laravel.Request) -> laravel.Response fails { laravel.HandlerError } {
        let result: Result<laravel.Response, sql.Error> = try {
            .Ok(match action {
                ACTION_HOME => home(req, settings)?,
                ACTION_HEALTH => health(),
                ACTION_ASSET_CSS => asset_css(),
                _ => laravel.error_response(req, 404, "Not Found"),
            })
        } catch { e => .Err(e) }
        match result {
            .Ok(response) => response,
            .Err(error) => fail laravel.HandlerError { status: 500, message: "Database error: $error" },
        }
    }
}
```

The `Http` layer adapts the application to a real HTTP server:

```blood
pub layer Http(move settings: laravel.AppSettings): http.App needs { laravel.Actions, laravel.Log } {
    let app: laravel.Application<()> = laravel.build_app_with(settings)

    fn routes(mut b: http.RouterBuilder) fails { http.RouteConflict } {
        laravel.register_catch_all(mut b)?
    }

    fn handle(mut raw: http.Request) -> http.Response {
        let req: laravel.Request = laravel.Request.from_http(raw)
        let res: laravel.Response = app.dispatch(req, ())
        res.to_http()
    }
}
```

`Application.dispatch` runs routing, global and group middleware, the action, error conversion/logging, and request logging. `HandlerError` carries a status/message; 4xx messages are shown, 5xx messages are logged through `Log.error` and hidden unless `APP_DEBUG=true` in `local`/`testing` (or `with_debug(true)`). Plain `Application.handle` bypasses `Actions` and answers action routes with `500 Action route requires Application.dispatch`.

Boot step: `boot_app(settings)` in `app/Services/AppService.blood` runs pending migrations, configures `Sessions`, and enables session payload encryption once per layer construction:

```blood
pub fn boot_app(settings: laravel.AppSettings) -> () needs { sql.Db, laravel.Sessions, std.sys.Clock } fails { sql.Error } {
    let _applied: u64 = laravel.Migrator.up(migrations())?
    laravel.Sessions.configure(settings.session_cookie, settings.session_lifetime_ms, false, "Lax")?
    laravel.Sessions.use_encryption(settings.app_key)
}
```

Layer `let` steps must call with the layer parameter directly (not `settings.clone()` inside the boot step); `provide { ... }` constructors may use `.clone()`.

## Add a service-aware page, step by step

1. Add `pub const ACTION_ABOUT: u32 = 4` in `app/Http/Actions.blood`.
2. Create `app/Http/Controllers/AboutController.blood`:

```blood
namespace app

pub fn about_page(req: laravel.Request, settings: laravel.AppSettings) -> laravel.Response needs { laravel.Sessions } fails { sql.Error } {
    let ctx: WebContext = begin_web(req, settings)?
    let content: str = "<div class=\"rounded-2xl border border-slate-200 bg-white p-8 shadow-sm dark:border-slate-800 dark:bg-slate-900\"><h1 class=\"text-2xl font-bold\">About Laravel Bloodline</h1><p class=\"mt-2 text-slate-600 dark:text-slate-400\">Built with Laravel Bloodline.</p></div>"
    let shell: laravel.ShellPage = laravel.ShellPage {
        title: "About",
        content,
        flash: ctx.flash,
        csrf: ctx.csrf,
    }
    let page: str = laravel.render_shell(settings, shell)
    laravel.Response.html(200, page).with_cookie(ctx.cookie)
}
```

Render a real view in `resources/views/about.blood` when you reach [Chapter 5](05-views-partials-and-tailwind.md).

3. Call it from `AppActions.run` with `ACTION_ABOUT => about_page(req, settings)?,`.
4. Register the route in `routes/web.blood`: `web.get_action("/about", app.ACTION_ABOUT)` and `web.name("about")`.
5. Add a test in `tests/Feature/app_tests.blood` using `client.get(application, "/about")` and `assert res.see("About")`.
6. Run `blood check`, `blood test`, `blood lint`, and `blood run`.

If your new controller needs a service (for example `laravel.CacheStore`), add it to the function's `needs { ... }`, to `AppActions`'s `needs { ... }`, and to every `provide` block that constructs `AppActions` (production `public/index.blood` and tests).

Next: [Chapter 4 — Routing, HTTP, and middleware](04-routing-http-middleware.md).
