# 01 — Hello, world

In this chapter you will create a Laravel Bloodline project, run the checks, change the home page, add a route that greets a visitor by name, and write your first test.

## Step 1 — Create the application

First install the `laravel-blood` executable (see the repository README; with `~/.local/bin` on your `PATH` it is available as `laravel-blood`). Then:

```sh
laravel-blood my-app
cd my-app
```

The scaffolder downloads the matching release source from the public [`fefo-p/laravel-blood`](https://github.com/fefo-p/laravel-blood) repository (version tag `v0.46.3`), creates the base application skeleton, copies the framework into `vendor/laravel_bloodline/`, and adds `workspace.blood`, `package.blood`, `package.lock`, and `.env.example`. It refuses to overwrite a non-empty target directory. The `docs/` directory and `/docs` viewer come from the optional `laravel_docs` package (`laravel-blood my-app --with laravel_docs`, or install it later from `/admin/packages`).

The installer automatically creates `.env` from `.env.example`:

- `APP_NAME` is derived from the target directory name (`my-app` becomes `APP_NAME="My App"`).
- A fresh `APP_KEY=base64:...` (32 random bytes) is generated and written to `.env` automatically.
- No manual `cp .env.example .env` or key generation is needed to start a new app.

It also writes `herd.yml` at the project root with `name` set to the installation directory (`my-app`), `php: '8.5'`, and an `app_server` section that starts `blood run` with `APP_HOST=127.0.0.1` and `APP_PORT` set to the port Herd assigns. On Laravel Herd with app-server support (Herd 2.3+), the app can be served at `http://my-app.test` and Herd starts or stops it on demand.

Useful optional flags:

```sh
laravel-blood -v               # print installer/framework version (same as --version)
laravel-blood -k my-app        # accepted on install; also used to rotate keys on existing apps
laravel-blood --with laravel_docs  # install optional packages at creation (repeatable/comma list)
laravel-blood --update         # from an app root: update framework base and installed packages
laravel-blood --update 0.46.3  # from an app root: update to a specific version
laravel-blood package:install laravel_docs  # from an app root: install a package later
```

`-k`/`--generate-key` generates 32 random bytes encoded as `APP_KEY=base64:...`. On a fresh install the placeholder key in `.env.example` is replaced automatically. If an existing app's `.env` already has a real `APP_KEY`, running `laravel-blood -k <existing-app-dir>` prints a warning with the current value and asks whether to replace it (`[y/N]`); answer `y` or `yes` to replace, otherwise it keeps the existing value and does not rewrite source files.

From an existing app's root, `laravel-blood --update [version]` updates the base framework (`vendor/laravel_bloodline/`) and scaffolded skeleton files (except the generated `app/InstalledPackages.blood`) plus installed packages to the latest release, or to `version` when a valid `X.Y.Z` (or `vX.Y.Z`) is passed. If any existing base file would be overwritten with different contents, it prints the list of changed files and asks `Overwrite these files and update? [y/N]` before writing anything; answer `y`/`yes` to proceed or anything else to cancel. `.env` and modified package overlays/docs are preserved. The admin package center at `/admin/packages` can also install/update packages and update the framework.

To test a fork or a local checkout, point the installer at another repository/tag or a local source tree:

```sh
LARAVEL_BLOOD_REPO=/path/to/laravel-blood LARAVEL_BLOOD_TAG=v0.46.3 laravel-blood /tmp/my-app
LARAVEL_BLOOD_SOURCE=/path/to/laravel-blood laravel-blood /tmp/my-app
```

## Step 2 — Run the checks

```sh
blood check
blood test
blood lint
```

`blood check` type-checks and checks ownership; `blood test` runs the starter feature test; `blood lint` should print `ok: 0 lint findings`. The first check may compile dependencies; later runs are incremental.

## Step 3 — Start the server

```sh
blood run
```

Open <http://127.0.0.1:8080/> in a browser. You should see the starter page saying **Hello, world.** with a light/dark toggle. Try the health endpoint:

```sh
curl -s http://127.0.0.1:8080/health
curl -s http://127.0.0.1:8080/api/health
```

Both return JSON such as `{"status":"ok"}`.

The starter landing page has a **Sign in** action (plus a **Sign in** link in the header) pointing to `/login`. Registration is disabled by default; set `ALLOW_REGISTRATION=true` to show **Create an account** / **Register** links and enable `/register`. Once signed in, the header and landing page switch to **Profile** (`/profile`, with password change and non-admin account deletion), **Sign out**, and (for admins) **Packages**. The base app creates a verified admin user on boot from `ADMIN_NAME`/`ADMIN_EMAIL`/`ADMIN_PASSWORD` (defaults `Admin`, `admin@example.test`, `password`); open `/admin/packages` to install or update packages or update the framework. Install the optional `laravel_docs` package to add the **Read the docs** link to `/docs` (redirects to `/docs/README.md`); the guide chapters are served from the package's `docs/` directory at `/docs/{file}` and Spanish translations at `/docs/es/{file}` as styled HTML rendered by `laravel_markdown`, with syntax-highlighted code blocks and interactive demos at `/docs/demo/{kind}`. Without `laravel_docs`, `/docs` returns `404` and the home page hides the docs link. Install `laravel_calendar` to add a **Calendar** header link and **Open calendar** home action pointing at the month-view GUI (`/calendar`) backed by recurring calendar events, with the JSON API under `/api/calendar/*`; without the package `/calendar` returns `404` and no link is shown. See [Chapter 18](18-packages-and-admin.md).

`blood run` loads `.env` on every start (if the file exists; otherwise defaults apply), refuses to boot when `APP_KEY` is missing, still the placeholder, shorter than 32 bytes, or trivially weak outside `local`/`testing` (generate one with `laravel-blood -k .` or `openssl rand -base64 32`), selects the database from `DB_CONNECTION` (`sqlite` by default, file `database/database.db`), restricts SQLite database and sidecar files to `0600`, runs pending migrations, configures sessions, and binds `APP_HOST:APP_PORT`. Stop it with `Ctrl-C`.

## Step 4 — Change the home page

Open `resources/views/home.blood`. The `home_content` function returns the HTML for `/`. Change the heading text:

```blood
<h1 class="mt-5 text-4xl font-black tracking-tight text-slate-900 dark:text-white sm:text-5xl">Hello, Blood.</h1>
```

Restart `blood run`, refresh the page, and reload the browser. The layout (`resources/views/layout.blood`) wraps this content with the header/footer partials and the compiled Tailwind CSS at `/assets/app.css`.

If you add new Tailwind utility classes, rebuild the compiled stylesheet later (see [Chapter 5](05-views-partials-and-tailwind.md#rebuilding-the-compiled-css)); existing classes work immediately.

## Step 5 — Add a route with a parameter

Routes live in `routes/web.blood` inside the `web` middleware group:

```blood
pub fn register_web_routes(mut application: laravel.Application<()>, settings: AppSettings) {
    application.with_group("web", |mut web: laravel.Router<()>| {
        web.get_action("/", app.ACTION_HOME)
        web.name("home")
        web.get_action("/health", app.ACTION_HEALTH)
        web.name("health")
        web.get_action("/assets/app.css", app.ACTION_ASSET_CSS)
        web.name("assets.css")
        // The optional laravel_docs package registers /docs and /docs/{file} when installed.

        // Add a plain handler route:
        web.get("/hello/{name?}", hello_name)
        web.name("hello")
    })
}

pub fn hello_name(req: laravel.Request, _state: ()) -> laravel.Response {
    let name: str = req.param("name") ?? "world"
    let escaped: str = laravel.escape_html(name)
    let body: str = "Hello, $escaped!"
    laravel.Response.text(200, body)
}
```

Notes:

- A plain route handler has the signature `fn(Request, S) -> Response` and cannot use services such as `sql.Db`. For database or session work, use an action route (`*_action`) dispatched through `AppActions` (see [Chapter 3](03-project-layout-and-effects.md#actions-controllers-and-the-kernel)).
- `req.param("name")` returns `Option<str>`; `?? "world"` supplies a fallback.
- Never put untrusted text directly into HTML or headers. Here we use `escape_html` for a plain-text response too; for JSON use `Response.json`.

Try it:

```sh
curl -s http://127.0.0.1:8080/hello/Ada
curl -s http://127.0.0.1:8080/hello/%3Cscript%3E
```

Percent-encoded path values are decoded before `req.param`, and the second response renders `&lt;script&gt;` instead of executing markup.

## Step 6 — Add a test

Open `tests/Feature/app_tests.blood` and add a second test block:

```blood
test "hello route greets the visitor and escapes names" {
    provide {
        std.sys.Clock.Fixed,
        std.sys.Random.Fixed,
        sql.sqlite.Memory,
        laravel.Sessions.Memory,
        laravel.CacheStore.Memory,
        laravel.Mail.Memory,
        laravel.Log.Memory,
        app.AppActions(AppSettings.default()),
        app.Http(AppSettings.default()),
    } {
        let application: laravel.Application<()> = laravel.build_app()
        let client: laravel.TestClient = laravel.TestClient.new()

        let res: laravel.TestResponse = client.get(application, "/hello/Ada")
        assert res.status_is(200)
        assert res.see("Hello, Ada!")

        let escaped: laravel.TestResponse = client.get(application, "/hello/%3Cscript%3E")
        assert escaped.see("Hello, &lt;script&gt;!")
    }
}
```

Run `blood test` again. Tests use `provide` to wire explicit layers (`Clock.Fixed`, `Random.Fixed`, in-memory SQL/sessions/cache/mail/log, `AppActions`, and `Http` for wire-level checks). You will learn each piece in later chapters.

## Step 7 — Look at `.env`

Copy the template to create local configuration:

```sh
# `.env` was already created by the installer; edit it as needed (or reset it with `cp .env.example .env`)
```

Edit `.env` and restart `blood run` to change `APP_NAME`, `APP_ENV`, `APP_DEBUG`, `APP_PORT`, session settings, `CORS_ALLOWED_ORIGINS`, database driver, mail delivery, or authentication settings. Mail defaults to `MAIL_MAILER=log` in `local`/`testing` (emails are written to `storage/logs/laravel.log`) and `smtp` elsewhere; registration is disabled by default (`ALLOW_REGISTRATION=false`; set `true` to enable sign-ups), sends an email-verification link, and `REQUIRE_EMAIL_VERIFICATION=true` blocks sign-in until the email is verified (`/email/verify/resend` sends a new link). Process environment variables override `.env` for the keys listed in `config_keys()`:

```sh
APP_PORT=9000 APP_NAME="Demo Night" blood run
```

Never commit `.env`; it is ignored by `.gitignore`.

## Troubleshooting

- **`unbound_name`** — check spelling, namespaces (`namespace app` vs `namespace laravel`), and whether you forgot to prefix an app symbol with `app.` from a `namespace laravel` file.
- **`untyped_literal`** — annotate the binding (`let n: u64 = 1`) or suffix the literal (`1u64`).
- **`moved_read_param`** — parameters are read borrows; add `mut`/`move` at the function signature and call site, or use `.clone()` when an owned value is truly needed (see [Chapter 2](02-language-basics.md#ownership-in-one-page)).
- **Missing provider** — tests and helpers must provide every service layer they use; errors name the missing service.
- **Database errors** — reset the starter database with `rm -f database/database.db*`.

Next: [Chapter 2 — Blood language basics](02-language-basics.md).
