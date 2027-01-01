# 18 — Packages and administration

Laravel Bloodline is split into a **base framework** and **optional first-party packages**. A new
application starts with local authentication, database/migrations, mail, queues, cache, events,
notifications, broadcasting, and an admin package center; features such as the documentation
viewer, OAuth/2FA helpers, AI, search, GraphQL, document generation, charts, frontend kit, OpenAPI,
browser testing, observability, and AWS/data adapters are installed on demand.

## First installation, step by step

```sh
# 1. Blood toolchain
curl -fsSLO https://github.com/anomalyco/blood/raw/HEAD/tools/install/install.sh
sh install.sh
export PATH="$HOME/.blood/bin:$PATH"

# 2. laravel-blood executable
curl -fsSL https://raw.githubusercontent.com/fefo-p/laravel-blood/main/scripts/install-laravel-blood.sh | sh
export PATH="$HOME/.local/bin:$PATH"

# 3. Create a base app (optionally with packages)
laravel-blood my-app                      # base app only
laravel-blood my-app --with laravel_docs  # include docs at creation
cd my-app

# 4. Check, test, lint, run
blood check
blood test
blood lint
blood run          # http://127.0.0.1:8080/
```

The base install copies `skeleton/`, the `laravel_bloodline` framework package, and
`package.lock`. It does not copy optional packages or `docs/`. Add packages at creation with
`--with <pkg>` (repeatable, or a comma-separated list) or later from the CLI or admin center.

## Package catalog

The framework ships a catalog in `laravel.package_catalog()`:

| Package | Purpose | Requires |
| --- | --- | --- |
| `laravel_markdown` | Markdown renderer | — |
| `laravel_docs` | Guide viewer `/docs`, demo pages, and guide content | `laravel_markdown` |
| `laravel_auth_oauth` | OAuth 2.0 + PKCE and OIDC helpers | — |
| `laravel_auth_two_factor` | TOTP, recovery codes, WebAuthn/passkeys | — |
| `laravel_ai` | Provider-agnostic LLM chat/embeddings/SSE client | — |
| `laravel_search` | In-memory search index + Meilisearch HTTP driver | — |
| `laravel_graphql` | Schema-first GraphQL parser/executor/HTTP handler | — |
| `laravel_documents` | PDF, CSV, XLSX, and DOCX generation | — |
| `laravel_charts` | Server-rendered accessible SVG charts | — |
| `laravel_frontend` | Inertia-style adapter + accessible UI kit | — |
| `laravel_openapi` | OpenAPI 3.1 emission from routes | — |
| `laravel_browser_testing` | HTML inspection + Playwright/WebDriver adapters | — |
| `laravel_observability` | Prometheus metrics, debug panel, Sentry/APM | — |
| `laravel_aws` | SigV4-signed S3 disk and SQS client/queue | — |
| `laravel_data_adapters` | Document-store and message-broker adapters | — |

## CLI package commands

Run from an app root:

```sh
laravel-blood package:list                    # installed and available catalog entries
laravel-blood package:install laravel_docs    # install package + missing dependencies
laravel-blood package:update                  # update all installed packages
laravel-blood package:update laravel_docs     # update one package
laravel-blood --update [version]              # update framework base + installed packages
```

The package manager copies `packages/<id>/package.blood` and `src/` into `vendor/<id>/`, applies
`packages/<id>/overlay/` into the app root (for example docs routes/controllers/tests), copies
`docs/` when the package declares it, adds `.Path` deps to `package.blood`, and regenerates
`app/InstalledPackages.blood`. Do not edit `app/InstalledPackages.blood` by hand. Restart
`blood run` after installing, updating, or removing packages.

Package updates overwrite vendor files but preserve locally modified overlay/docs files and `.env`.
To test against a local checkout instead of GitHub, set
`LARAVEL_BLOOD_SOURCE=/path/to/laravel-blood` (works for install, update, CLI package commands, and
the admin package source).

## Default admin and `/admin/packages`

The base app creates a verified admin user idempotently on boot:

```dotenv
ADMIN_NAME="Admin"
ADMIN_EMAIL=admin@example.test
ADMIN_PASSWORD=password
```

Sign in at `/login` and open `/admin/packages` (also linked as **Packages** in the header/account
for admins). The page shows the framework version, installed packages, and available packages.
Admins can:

- install an available package (resolving dependencies);
- update one installed package or all installed packages;
- update the framework base (`vendor/laravel_bloodline/`).

Every action is CSRF-protected and written to the application log as an `info`/`warning` audit
line. Guests are redirected to `/login` (401 for JSON requests) and non-admin users receive `403`.
Change `ADMIN_PASSWORD` before deploying; outside `local`/`testing` boot logs a warning while the
development default password is in use.

The admin center's source provider is `laravel.PackageSource.Git`: it uses
`LARAVEL_BLOOD_SOURCE` when set, otherwise clones `LARAVEL_BLOOD_REPO` at `LARAVEL_BLOOD_TAG`
(default `v<framework version>`) into a temporary directory and removes it after the action.
In tests you can provide `laravel.PackageSource.Directory("/path")` for offline operations or
`laravel.PackageSource.None` to fail closed.

## Security notes

- Change `ADMIN_PASSWORD` (and ideally `ADMIN_EMAIL`) before deploying; rotate `APP_KEY` with
  `laravel-blood -k .`.
- Keep `/admin/packages` behind authentication; do not expose it publicly without TLS and strong
  credentials.
- Prefer installing/updating packages from a known release tag or local review checkout
  (`LARAVEL_BLOOD_SOURCE`); restart the server after package changes.
