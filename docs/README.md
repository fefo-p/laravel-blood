# Laravel Bloodline Guide

This directory is the chapter-by-chapter guide to building web applications with **Laravel Bloodline** and the [Blood programming language](https://blood-lang.org/). It starts with a running "Hello, world" application and builds up to SQL, relationships, authentication, queues, events, and production deployment.

The same `docs/` directory is shipped inside every project created by the `laravel-blood` scaffolder, so you can read it offline next to your code. A Spanish translation lives in [`es/README.md`](es/README.md).

The docs viewer is available at `/docs` in `local` and `testing`; in production it is disabled (`404`).

## Create a project

Install the `laravel-blood` executable first (see the repository README for download/install instructions), then:

```sh
laravel-blood my-app
cd my-app

blood check
blood test
blood run     # http://127.0.0.1:8080/
```

The installer fetches the application skeleton, framework, Markdown viewer, documentation, and lockfile from the public [`fefo-p/laravel-blood`](https://github.com/fefo-p/laravel-blood) repository at its matching version tag (`v<VERSION>`). Only the `laravel-blood` executable is distributed separately.

What installation creates:

- `.env` copied from `.env.example`, with `APP_NAME` updated from the target directory name (`my-app` → `APP_NAME="My App"`, `my_cool_app` → `APP_NAME="My Cool App"`; `.`/`..`/root fall back to `Laravel Bloodline App`).
- A fresh `APP_KEY=base64:...` (32 random bytes, standard base64) written automatically during installation, even without `-k`.
- `herd.yml` at the project root, with `name` set to the directory name, `php: '8.5'`, and an `app_server` section that runs `blood run` on the port Laravel Herd assigns (`APP_HOST`/`APP_PORT`). Herd with app-server support can serve the app at `http://<directory-name>.test` and start/stop it on demand.

Installer options:

```sh
laravel-blood -v                  # or --version: laravel-blood 0.33.0 (Laravel Bloodline 0.33.0)
laravel-blood my-app              # default install: creates app, .env (derived APP_NAME), generated APP_KEY
laravel-blood -k my-app           # same default install (flag accepted; useful for key rotation on existing apps)
laravel-blood -k my-existing-app  # updates/rotates APP_KEY in an existing app's .env (prompts before replacing)
laravel-blood --update            # from an app root: update all app files to the latest release
laravel-blood --update 0.33.0     # from an app root: update to a specific version (v0.33.0 also accepted)
laravel-blood --help              # usage and options, including app commands
laravel-blood migrate             # from an app root: apply pending migrations
laravel-blood migrate:status      # from an app root: show migration status
laravel-blood make:model Post     # from an app root: scaffold app/Models/Post.blood
```

From the root of an existing app, `laravel-blood --update` updates every scaffolded file (application skeleton files, `vendor/laravel_bloodline/`, `vendor/laravel_markdown/`, `docs/`, `.env.example`, and `package.lock`) to the latest release or to the version passed as the argument (`X.Y.Z`). Changed files are listed before anything is written and the command asks `Overwrite these files and update? [y/N]`; answer `y`/`yes` to apply the update, or anything else to cancel without changing files. `.env` is left untouched.

If an existing `.env` already contains a real `APP_KEY`, rotating with `-k` prints a warning showing the current value and asks `Replace existing APP_KEY with a newly generated value? [y/N]`; answer `y`/`yes` to replace or anything else/Enter/EOF to keep it. Starter placeholder keys (`laravel-bloodline-dev-key-change-me`) are replaced automatically during a fresh install without prompting. Passing `-k` against an existing application directory that has a `.env` updates only the key and does not overwrite app files.

Override the source repository or ref when testing a fork or local checkout with `LARAVEL_BLOOD_REPO` and `LARAVEL_BLOOD_TAG` (defaults: `https://github.com/fefo-p/laravel-blood.git` and `v<VERSION>`).

A generated project has the following layout:

```text
my-app/
  workspace.blood          # workspace root: members [".", "vendor/*"], toolchain, grants
  package.blood            # your application package (entry: laravel.main)
  package.lock             # locked Blood dependencies (http, sql, sql.sqlite, sql.pg, pg, crypto, tls, config, ...)
  .env.example             # every config key with defaults; copy to .env
  herd.yml                 # Herd app-server manifest (name = directory name; runs blood run)
  app/                     # your application code (namespace app)
  bootstrap/               # build_app / build_app_with
  config/                  # AppSettings and database helpers
  database/                # migrations, seeders
  docs/                    # this guide
  public/                  # entrypoint (laravel.main)
  resources/               # views and Tailwind CSS
  routes/                  # web and API action routes
  storage/                 # runtime placeholders
  tests/                   # feature tests
  vendor/
    laravel_bloodline/     # framework package (namespace laravel)
      package.blood
      src/
    laravel_markdown/      # Markdown document viewer package (namespace markdown)
      package.blood
      src/
```

Only files under `app/` use `namespace app`. Scaffolding files (`config/`, `bootstrap/`, `routes/`, `resources/views/`, `public/`, `database/migrations/`, `tests/Feature/`) use `namespace laravel` in the starter app, matching the framework namespace. The framework itself lives in `vendor/laravel_bloodline/` with its own package manifest and namespace (`namespace laravel`), and the default Markdown viewer lives in `vendor/laravel_markdown/` (`namespace markdown`). Future packages can be dropped into `vendor/<name>/` with their own `package.blood` and their own namespace; the workspace includes `vendor/*` automatically, and you add a `.Path` dependency in `package.blood` when you want to use one. See [Chapter 3](03-project-layout-and-effects.md#packages-and-the-vendor-directory).

## Chapter map

Read in order if you are new to Blood or to the framework. Each chapter is self-contained enough to revisit later as a reference.

1. [Hello, world](01-hello-world.md) — create an app, run the checks, add your first route and test.
2. [Blood language basics](02-language-basics.md) — syntax, types, structs, enums, matching, errors, strings, loops, and ownership.
3. [Project layout and effects](03-project-layout-and-effects.md) — packages, `vendor/`, `.env`, services/layers, actions, controllers, and boot wiring.
4. [Routing, HTTP, and middleware](04-routing-http-middleware.md) — parameters, groups, names, resources, redirects, requests, responses, CORS, CSRF, and errors.
5. [Views, partials, and Tailwind CSS v4](05-views-partials-and-tailwind.md) — templates, escaping, layouts, sections, partials, and rebuilding compiled CSS.
6. [Validation, forms, and CSRF](06-validation-forms-csrf.md) — validation rules, custom rules, form requests, flash data, and CSRF-protected forms.
7. [Sessions, auth, and gates](07-sessions-auth-gates.md) — sessions, flash data, login/logout, remember sessions, `Gate`, and PBKDF2 hashing.
8. [SQL, migrations, and repositories](08-database-migrations-repositories.md) — SQL layers, migrations, rollback, schema, repositories, and transactions.
9. [Query builder and relationships](09-query-builder-relationships.md) — filters, groups, aggregates, upsert, eloquent-style relationships, eager loading, pivots, and morphs.
10. [Services, cache, queue, mail, events, and logging](10-services-cache-queue-mail-events-log.md) — service layers, cache TTLs, SQL queues, mail, event chains, and log sinks.
11. [Testing](11-testing.md) — `TestClient`, `TestResponse`, explicit layers, persistence tests, and wire-level `http.call`.
12. [Advanced patterns and shipping](12-advanced-openapi-inertia-deployment.md) — resources, redirects, OpenAPI, Inertia helper, assets, pagination, production configuration, and limits.
13. [Deploy](13-deploy.md) — build a production binary, run it with systemd, and publish it behind Nginx or Apache (TLS reverse proxy and direct binary serving).
14. [Platform extras](14-platform-extras.md) — rate limiting, signed URLs, localization, scheduling, storage/uploads, outbound HTTP client and fakes, soft deletes, factories/seeders, scaffolding commands, and config validation.
15. [Auth, encryption, resilient responses, and scale](15-auth-crypto-responses-scale.md) — AES-GCM encryption and encrypted sessions, password rehash/API tokens/action tokens, problem+json/SSE/compression/ETag/request-id/maintenance/error pages, metrics/health, queues, cache locks/tags, CTE/subquery/full-text queries, route model binding, mailables, and notifications.
16. [External security and functional audit](es/16-auditoria-externa-seguridad-funcionalidad.md) — parity gaps vs Laravel/Rust/Go and step-by-step external verification guide (Spanish).
17. [Interactive demo pages](17-demo-playground.md) — forms and buttons that send mail, queue events/emails/notifications, show the effective configuration, and log every action.

Spanish: [Guía de Laravel Bloodline](es/README.md).

## The daily loop

```sh
blood check     # type-check and ownership
blood test      # run every test in the workspace
blood lint      # soundness, style, and dead-code checks (keep 0 findings)
blood run       # compile and serve; Ctrl-C to stop
```

Use `blood map`, `blood show SYMBOL --sig`, and `blood guide <topic>` whenever you need to inspect the framework or standard library. The framework source is readable in `vendor/laravel_bloodline/src/`.

## Conventions used in this guide

- Code blocks are Blood source unless marked with a language such as `bash`/`sh`, `env`, `config`, `json`, `xml`, `nginx`, `apache`, `text`, or `yaml`; `blood`/untagged fences and those bash, env, config, nginx, apache/httpd, JSON, and XML fences are syntax-highlighted with token colours in the `/docs` viewer (other languages render as escaped plain code).
- `laravel.*` means a symbol from the framework package (for example `laravel.Response` or `laravel.SqlRepository`).
- Files under `app/` can call their own functions without a prefix; files in `namespace laravel` (like `routes/web.blood` or tests) call app symbols as `app.*`.
- Blood has no imports or type aliases; write full paths.
- Commands assume the `blood` executable is on your `PATH` (`export PATH="$HOME/.blood/bin:$PATH"` on this machine).
