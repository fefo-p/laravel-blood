<p align="center">
  <img src="assets/laravel-bloodline.svg" width="360" alt="Laravel Bloodline logo">
</p>

# Laravel Bloodline

A modular web framework for the [Blood programming language](https://blood-lang.org/), modelled on the conventions of Laravel and Laravel Rust. The base package (`laravel_bloodline`) ships the common core: expressive routing, middleware, typed validation, local sessions and authentication, an admin user with a package center at `/admin/packages`, server-rendered views, JSON APIs, `.env` configuration, SQLite/PostgreSQL/MySQL repositories, a fluent query builder, Eloquent-style relationships with eager loading, reversible migrations, schema introspection, repository/cache/queue/mail/events, rate limiting, signed URLs, localization, cron scheduling, storage/uploads, an outbound HTTP client, soft deletes, factories/seeders, scaffolding commands, config validation, AES-GCM encryption, personal API tokens, RFC 9457 problem responses, SSE/gzip/ETag/request-id/maintenance middleware, metrics and health probes, encrypted sessions, advanced queues/cache, CTE/subquery/full-text queries, route model binding, mailables, configurable multi-channel notifications (mail, database, SMS, broadcast, log), configurable minimum log levels (LOG_LEVEL), real SMTP delivery, WebSocket broadcasting, Redis drivers, Tailwind CSS v4 support, and zero-socket testing helpers — all in statically typed Blood, with no dynamic dispatch.

Optional features are first-party packages installed on demand from `/admin/packages` or with `laravel-blood package:install <name>` / `--with <name>`: documentation viewer (`laravel_docs` + `laravel_markdown`), calendar with month-view GUI `/calendar` and JSON API (`laravel_calendar`), OAuth/OIDC and TOTP/WebAuthn, LLM client, search drivers, GraphQL, PDF/CSV/XLSX/DOCX documents, SVG charts, Inertia/UI frontend kit, OpenAPI, browser E2E tooling, metrics/error tracking/APM, AWS S3/SQS, and DynamoDB/message-broker adapters.

This public repository is both the **installer download page** and the **framework payload source**:

- Only the `laravel-blood` executable is distributed. You install it once.
- When you run `laravel-blood <directory>`, it fetches the matching source tag (`v0.46.3`) from this public repository with `git`, copies the application skeleton plus the vendored `laravel_bloodline` base package into the new app, writes `.env` with an `APP_NAME` derived from the directory name, generates a fresh `APP_KEY=base64:...`, and writes `herd.yml` (Laravel Herd app-server manifest with the directory as its `name`). Optional packages are installed only when requested with `--with <pkg>` or later from `/admin/packages`.
- The complete user guide lives in [`docs/README.md`](docs/README.md). It is bundled by the optional `laravel_docs` package (which installs `laravel_markdown` and serves it at `/docs` in `local`/`testing`).

## First installation (quick steps)

If this is your first time, follow these copy-paste steps:

```sh
# 1. Install the Blood 0.0.30 toolchain
curl -fsSLO https://github.com/anomalyco/blood/raw/HEAD/tools/install/install.sh
sh install.sh
export PATH="$HOME/.blood/bin:$PATH"

# 2. Install the laravel-blood executable
curl -fsSL https://raw.githubusercontent.com/fefo-p/laravel-blood/main/scripts/install-laravel-blood.sh | sh
export PATH="$HOME/.local/bin:$PATH"

# 3. Create a base app (local auth + admin package center, no optional packages)
laravel-blood my-app --with laravel_docs   # omit --with for the minimal base app
cd my-app

# 4. Check, test, lint, and run
blood check
blood test
blood lint
blood run          # http://127.0.0.1:8080/

# 5. Optional: install packages later from the app root
laravel-blood package:list
laravel-blood package:install laravel_ai
```

Open `/admin/packages` and sign in with the default admin created on boot (`ADMIN_EMAIL=admin@example.test`, `ADMIN_PASSWORD=password` by default). Change `ADMIN_PASSWORD` in `.env` before deploying; outside `local`/`testing` a warning is logged while the development default is in use. The package center lists installed and available packages, installs packages, updates packages, and updates the framework base.

> **Pre-alpha warning.** Blood is early pre-alpha, and its cryptography/TLS are unaudited. `.Memory` layers are process-local; production wiring uses `Sessions.Database`/`Sessions.Redis`, `CacheStore.Database`/`CacheStore.Redis`, `DatabaseQueue`/`RedisQueue`/`SqsQueue`, `Log.File`, `HttpTransport.Live`, `Broadcast.Configured`, and `Mail.Smtp` (with `Mail.Log` only as an explicit development/test layer). The default `APP_KEY` is for local development only. The bundled MySQL adapter speaks plain TCP with `mysql_native_password` only (no TLS); terminate TLS at a trusted proxy and keep database listeners private. Use this for prototypes and experiments with test data, not for production workloads.

## Prerequisites

- **Blood 0.0.30** toolchain with `blood` on your `PATH`. Laravel Bloodline pins `toolchain: "0.0.30"` in every generated app.
  Install Blood on macOS/Linux with:
  ```sh
  curl -fsSLO https://github.com/anomalyco/blood/raw/HEAD/tools/install/install.sh
  sh install.sh
  export PATH="$HOME/.blood/bin:$PATH"
  ```
- **git** (the installer uses `git clone` to fetch the framework payload from this repository).
- **curl** (for the one-line installer below; manual downloads work without it).

## Install the installer (do this once, before creating an app)

### Option A — Install script

```sh
curl -fsSL https://raw.githubusercontent.com/fefo-p/laravel-blood/main/scripts/install-laravel-blood.sh | sh
```

The script detects Linux or macOS and `x86_64` or `aarch64`, downloads the matching `laravel-blood-<os>-<arch>` binary from the latest GitHub Release, verifies it against the release's `SHASUMS256.txt`, and installs it to `~/.local/bin/laravel-blood`.

Make sure `~/.local/bin` is on your `PATH`:

```sh
export PATH="$HOME/.local/bin:$PATH"
```

Useful overrides:

```sh
# Install a specific version (maps to GitHub tag v0.46.3):
LARAVEL_BLOOD_VERSION=0.46.3 curl -fsSL https://raw.githubusercontent.com/fefo-p/laravel-blood/main/scripts/install-laravel-blood.sh | sh

# Install somewhere else:
INSTALL_DIR=/usr/local/bin curl -fsSL https://raw.githubusercontent.com/fefo-p/laravel-blood/main/scripts/install-laravel-blood.sh | sh
```

### Option B — Download a release binary manually

1. Open [Releases](https://github.com/fefo-p/laravel-blood/releases) and download the asset for your platform:
   - `laravel-blood-darwin-aarch64` (macOS Apple Silicon)
   - `laravel-blood-darwin-x86_64` (macOS Intel)
   - `laravel-blood-linux-aarch64` (Linux arm64)
   - `laravel-blood-linux-x86_64` (Linux x86_64)
2. Download `SHASUMS256.txt` from the same release and verify the binary:
   ```sh
   grep 'laravel-blood-<os>-<arch>' SHASUMS256.txt
   shasum -a 256 laravel-blood-<os>-<arch>   # or: sha256sum ...
   ```
3. Make it executable and put it on your `PATH`:
   ```sh
   chmod +x laravel-blood-<os>-<arch>
   mkdir -p "$HOME/.local/bin"
   mv laravel-blood-<os>-<arch> "$HOME/.local/bin/laravel-blood"
   export PATH="$HOME/.local/bin:$PATH"
   ```

### Verify the installer

```sh
laravel-blood -v
# laravel-blood 0.46.3 (Laravel Bloodline 0.46.3)
```

## Create an application

Now that the installer is available:

```sh
laravel-blood my-app
cd my-app
blood check
blood test
blood lint
blood run          # http://127.0.0.1:8080/
```

What `laravel-blood my-app` does:

1. Fetches the source for this installer's version from `https://github.com/fefo-p/laravel-blood.git` at tag `v0.46.3` (depth 1) — or uses `LARAVEL_BLOOD_SOURCE=/path/to/local-tree` directly.
2. Copies `skeleton/` into `my-app/`, `framework/` into `my-app/vendor/laravel_bloodline/` (package source under `src/`), and the locked `package.lock`. The base install does **not** copy docs, markdown, or optional feature packages.
3. For each `--with <pkg>` (repeatable, comma-separated also accepted), resolves dependencies and installs `packages/<pkg>/` into `vendor/<pkg>/`, applies its `overlay/` files, copies docs when the package declares it, adds `.Path` deps to `package.blood`, and regenerates `app/InstalledPackages.blood`.
4. Creates `.env` from `.env.example`, sets `APP_NAME="My App"` from the target directory name, and replaces the starter placeholder with a fresh 32-byte `APP_KEY=base64:...` (standard base64). SQLite defaults to `database/database.db`.
5. Writes `herd.yml` with `name: my-app`, `php: '8.5'`, and an `app_server` block running `blood run` on Laravel Herd's assigned port (`APP_HOST=127.0.0.1`, `APP_PORT: "{{port}}"`), so Herd with app-server support serves it at `http://my-app.test` on demand.
6. Refuses to overwrite a non-empty target directory.

Installer options and environment overrides:

```sh
laravel-blood -v                     # print installer/framework version (same as --version)
laravel-blood -h                     # usage, options, and environment overrides
laravel-blood my-app                 # default install: base app + .env (derived APP_NAME) + generated APP_KEY
laravel-blood my-app --with laravel_docs --with=laravel_ai  # install optional packages on creation
laravel-blood -k my-app              # accepted on install; also used to rotate keys on existing apps
laravel-blood -k my-existing-app     # updates only existing app's .env APP_KEY, prompting before replacing a real key
laravel-blood --update               # from an app root: update framework base + installed packages
laravel-blood --update 0.46.3        # from an app root: update to a specific version (v0.46.3 also accepted)
laravel-blood package:list           # from an app root: list installed and available packages
laravel-blood package:install laravel_docs  # install an optional package (resolves dependencies)
laravel-blood package:update [pkg]   # update one package or all installed packages
laravel-blood migrate               # from an app root: apply pending migrations
laravel-blood migrate:status        # from an app root: show migration status
laravel-blood make:model Post       # from an app root: scaffold app/Models/Post.blood
laravel-blood help                  # list installer options and app commands
```

`-k`/`--generate-key` prints a warning showing the current key and asks `Replace existing APP_KEY with a newly generated value? [y/N]` when `.env` already contains a real `APP_KEY`; answer `y`/`yes` to replace, anything else/Enter/EOF to keep it. Starter placeholder keys (`laravel-bloodline-dev-key-change-me`) are replaced automatically during a fresh install without prompting.

From the root of an existing app, `laravel-blood --update [version]` updates the base framework (`vendor/laravel_bloodline/`) and scaffolded skeleton files (except the generated `app/InstalledPackages.blood` hooks), then updates installed optional packages from the release source. It targets the latest release tag found in this repository (`git ls-remote --tags --refs`), or the specified valid `X.Y.Z`/`vX.Y.Z` version. Changed existing skeleton/framework files are listed and the command asks `Overwrite these files and update? [y/N]` before writing; declining cancels without changes. `.env`, package overlays, and locally modified package overlay/docs files are preserved. Combining `--update` with `-k` is rejected, as are invalid versions and non-app roots. The admin package center at `/admin/packages` offers the same package install/update and framework update actions with audit logging; the admin framework update also applies scaffolded skeleton files while preserving `.env`, `package.lock`, generated hooks, and installed package manifest entries.

For testing a fork, local checkout, or offline updates:

```sh
LARAVEL_BLOOD_REPO=/path/to/laravel-blood LARAVEL_BLOOD_TAG=v0.46.3 laravel-blood /tmp/my-app
LARAVEL_BLOOD_SOURCE=/path/to/laravel-blood laravel-blood /tmp/my-app
```

- `LARAVEL_BLOOD_REPO` — git repository URL or local path (default `https://github.com/fefo-p/laravel-blood.git`).
- `LARAVEL_BLOOD_TAG` — tag/branch/ref to fetch (default `v<VERSION>`).
- `LARAVEL_BLOOD_SOURCE` — local source tree containing `framework/`, `packages/`, `skeleton/`, and `docs/`; skips git for install, update, and the admin package source.

## Repository layout

```text
.
├── framework/              # laravel_bloodline base package payload (namespace laravel)
├── packages/               # optional first-party packages (laravel_docs, laravel_markdown, laravel_calendar, laravel_ai, ...)
├── skeleton/               # new base application template copied into generated apps
├── docs/                   # chapter-by-chapter user guide (payload for the optional laravel_docs package)
├── package.lock            # locked external Blood dependencies for this workspace
├── cli/                    # source of the laravel-blood installer executable
├── scripts/
│   ├── install-laravel-blood.sh   # installs the latest or requested release binary
│   └── build-release.sh           # builds local release artifacts into dist/
├── assets/                 # logo
├── workspace.blood         # workspace for framework, packages/*, and cli
└── blood-lint.json         # workspace lint configuration
```

Generated application layout:

```text
my-app/
  workspace.blood          # members [".", "vendor/*"], toolchain 0.0.30, capability grants
  package.blood            # app package (entry: laravel.main) with .Path deps to vendor/*
  package.lock             # locked Blood dependencies (http, sql, sql.sqlite, sql.pg, pg, config, ...)
  .env.example             # every config key with defaults
  herd.yml                 # Laravel Herd app-server manifest (name = directory name)
  app/                     # your application code (namespace app)
  bootstrap/ config/ database/ public/ resources/ routes/ storage/ tests/
  docs/                    # created by the optional laravel_docs package, served at /docs/{file}
  vendor/
    laravel_bloodline/     # base framework package (namespace laravel)
    <optional-package>/    # added on demand (laravel_docs, laravel_markdown, laravel_ai, ...)
```

The base app includes local auth and creates a verified admin user on boot (`ADMIN_EMAIL`/`ADMIN_PASSWORD` in `.env`, defaults `admin@example.test`/`password`). Use `/admin/packages` to install or update packages and to update the framework, or use `laravel-blood package:*` and `--update` from the CLI. Read the [docs chapter map](docs/README.md) for the full guide, including [Chapter 18 — Packages and admin](docs/18-packages-and-admin.md).

## Releases and the version contract

- Installer `VERSION` (`0.46.3`) maps to Git tag `v0.46.3`.
- Release assets:
  - `laravel-blood-darwin-aarch64`, `laravel-blood-darwin-x86_64`, `laravel-blood-linux-aarch64`, `laravel-blood-linux-x86_64`
  - `laravel-bloodline-v0.46.3.tar.gz` — packaged payload mirror (`framework/`, `packages/`, `skeleton/`, `docs/`, `package.lock`)
  - `SHASUMS256.txt` — SHA-256 checksums for all release assets
- Pushing a `v*` tag runs `.github/workflows/release.yml`, builds the platform binaries with `blood build cli.main --release`, packages the payload, writes `SHASUMS256.txt`, and publishes the GitHub Release.

Build release artifacts locally:

```sh
export PATH="$HOME/.blood/bin:$PATH"
./scripts/build-release.sh                       # release binary for this host + payload + checksums
TARGET=x86_64-apple-darwin ./scripts/build-release.sh   # optional explicit target on macOS
```

Build and verify from source:

```sh
blood check
blood test        # framework, optional packages, markdown, and CLI tests
blood lint        # ok: 0 lint findings
blood build cli.main --release -o laravel-blood
./laravel-blood -v
```
