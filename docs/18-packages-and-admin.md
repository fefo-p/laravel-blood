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
| `laravel_calendar` | Recurring events, month-view GUI at `/calendar`, and JSON API under `/api/calendar` | — |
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

`laravel_calendar` wires the calendar store, service, and month view into the framework shell: it
adds a **Calendar** link in the header and an **Open calendar** action on the home page only when
installed, applies its schema lazily on first use (reserved migration version `950001`), and mounts
the JSON API at `/api/calendar/*` so it never collides with `/api/health`. Restart `blood run`
after installing or removing it.

The package manager copies `packages/<id>/package.blood` and `src/` into `vendor/<id>/`, applies
`packages/<id>/overlay/` into the app root (for example docs routes/controllers/tests), copies
`docs/` when the package declares it, adds `.Path` deps to `package.blood`, and regenerates
`app/InstalledPackages.blood`. Do not edit `app/InstalledPackages.blood` by hand. Restart
`blood run` after installing, updating, or removing packages.

Package updates overwrite vendor files and follow upstream changes to unmodified overlay/docs files,
while preserving locally modified overlay/docs files and `.env`. The manager records upstream
baselines in `vendor/<id>/overlay.lock` and `vendor/<id>/docs.lock`; optional
`packages/<id>/legacy.lock` entries let upgrades replace untouched files from older releases safely.
To test against a local checkout instead of GitHub, set
`LARAVEL_BLOOD_SOURCE=/path/to/laravel-blood` (works for install, update, CLI package commands, and
the admin package source).

## Creating a custom package

The catalog in `laravel.package_catalog()` covers the first-party optional packages managed by the
CLI and `/admin/packages`. You can also build your own package for an application (for example an
internal billing or reporting module). Custom packages are ordinary Blood workspace members placed
under `vendor/<id>/` with their own `package.blood` and namespace; the starter workspace already
includes `members: [".", "vendor/*"]`, so no workspace change is needed.

### 1. Create the package directory and manifest

```text
my-app/vendor/acme_billing/
  package.blood
  src/
    ledger.blood
  tests/
    billing_tests.blood   # optional package tests
```

```blood
// vendor/acme_billing/package.blood
Package {
    name: "acme_billing"
    version: "0.1.0"
    caps: [.Clock, .Fs]
}
```

Use a unique lowercase package name, keep its sources under `src/`, give it its own namespace (for
example `namespace acme.billing`), and declare only the capabilities it needs (`caps`).

### 2. Add the package source

```blood
// vendor/acme_billing/src/ledger.blood
namespace acme.billing

pub fn total_label(cents: i64) -> str {
    "Total: $cents cents"
}
```

### 3. Add the dependency to the application manifest

Add a `.Path` dependency entry inside `deps` in the app's `package.blood` (use the same capability
list as the package manifest):

```blood
Dep {
    name: "acme_billing"
    source: .Path { path: "./vendor/acme_billing" }
    caps: [.Clock, .Fs]
}
```

If the package depends on other Blood packages, declare them in its manifest and pass the needed
capabilities on the dependency edge. Application code calls it through its full namespace (Blood
has no imports):

```blood
// app/Http/Controllers/HomeController.blood
let label: str = acme.billing.total_label(1200)
```

### 4. Check, test, and use

```sh
blood check
blood test
blood lint
```

Package tests under `vendor/acme_billing/tests/` run with the application workspace tests. To share
a package through a release source tree, mirror the layout used by first-party packages:

```text
packages/acme_billing/
  package.blood
  src/
  overlay/          # optional files copied into the app root on install/update
```

`laravel.install_package_from_source` and the CLI/admin package commands only install ids declared
in `laravel.package_catalog()` (`is_known_package` rejects unknown ids), so custom packages are wired
manually through `vendor/` and `package.blood` as above. If you fork this framework and want a
custom package in the admin/CLI catalog, add a `PackageDefinition` in
`framework/src/packages.blood` and ship `packages/<id>/` in your release source tree; overlay files
follow upstream updates when unmodified, preserve local modifications, and `docs/` is copied when
the definition sets `payload_docs: true`. Add historical digests to `packages/<id>/legacy.lock` when
changing an overlay/docs file so existing installs without a baseline can migrate. Restart
`blood run` after changing packages.

## Default admin and `/admin/packages`

The base app creates a verified admin user idempotently on boot:

```dotenv
ADMIN_NAME="Admin"
ADMIN_EMAIL=admin@example.test
ADMIN_PASSWORD=password
```

Sign in at `/login` and open `/admin/packages` (also linked as **Packages** in the header/account
for admins). The page shows a dedicated **Framework** section first, then **Installed packages**,
then **Available packages**. The framework section shows the installed framework version (and the
available version when the package source is reachable) with the **Update framework** action.
When the available version matches the installed version, the section shows **Up to date** and no
Update framework button is rendered.

Each installed package row shows the available **Version** (read from the release package source),
the currently **Installed version** (from `vendor/<id>/package.blood`), and an action. When the two
versions match, the row is marked **Up to date** and no Update button is rendered. The available
packages table also shows the source **Version** when reachable. Admins can:

- install an available package (resolving dependencies);
- update one installed package or all installed packages;
- update the framework base (`vendor/laravel_bloodline/`) **and** scaffolded skeleton files
  (`config/`, `public/`, `resources/views/`, `routes/`, etc.), preserving `.env`, `package.lock`,
  generated `app/InstalledPackages.blood` hooks, and installed package manifest dependencies.
  Restart `blood run` after updating.

Every action is CSRF-protected and written to the application log as an `info`/`warning` audit
line. Guests are redirected to `/login` (401 for JSON requests) and non-admin users receive `403`.
Change `ADMIN_PASSWORD` before deploying; outside `local`/`testing` boot logs a warning while the
development default password is in use.

The admin center's source provider is `laravel.PackageSource.Git`: it uses
`LARAVEL_BLOOD_SOURCE` when set, otherwise clones `LARAVEL_BLOOD_REPO` at `LARAVEL_BLOOD_TAG`
(when set, otherwise the highest semver release tag resolved with `git ls-remote --tags --refs`,
falling back to `v<installed framework version>` if no tags can be resolved) into a temporary
directory and removes it after the action.
In tests you can provide `laravel.PackageSource.Directory("/path")` for offline operations or
`laravel.PackageSource.None` to fail closed.

## Security notes

- Change `ADMIN_PASSWORD` (and ideally `ADMIN_EMAIL`) before deploying; rotate `APP_KEY` with
  `laravel-blood -k .`.
- Keep `/admin/packages` behind authentication; do not expose it publicly without TLS and strong
  credentials.
- Prefer installing/updating packages from a known release tag or local review checkout
  (`LARAVEL_BLOOD_SOURCE`); restart the server after package changes.
