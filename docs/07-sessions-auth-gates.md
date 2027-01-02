# 07 — Sessions, auth, and gates

This chapter covers server-side sessions, flash messages, user login/logout, remember sessions, policy gates, and PBKDF2 password hashing.

## Sessions

The `laravel.Sessions` service stores key/value and flash data per cookie.

Production layer in `public/index.blood`: `Sessions.Database` stores JSON maps in the `sessions` table (migration version 900001, auto-applied at boot) and derives unpredictable session ids from a per-boot CSPRNG secret via HMAC-SHA256. Tests use `Sessions.Memory` (in-process, same CSPRNG id derivation). Both require `std.sys.Random` to be provided (`std.sys.Host` supplies `Random.Live` in `main`; tests provide `std.sys.Random.Fixed`).

Session payloads (`values_json` / `flash_json`) are stored as `v1.` AES-GCM ciphertext because the starter's `boot_app` calls `Sessions.use_encryption(settings.app_key)` for database and Redis session layers. Keep `APP_KEY` secret and stable: rotating it (or enabling encryption on an older app with plaintext rows) invalidates/ignores existing session payloads, so affected users start fresh sessions. Even encrypted, prefer storing only references/ids rather than secrets in session values. The SQLite database and its WAL/SHM/journal sidecars are restricted to `0600` by `harden_sqlite_database` before opening.

### Configure once at boot

```blood
laravel.Sessions.configure(
    settings.session_cookie,       // cookie name, e.g. "laravel_session"
    settings.session_lifetime_ms,  // idle lifetime in milliseconds
    settings.session_secure,       // Secure flag from SESSION_SECURE (true behind HTTPS)
    "Lax",                         // SameSite policy: Lax, Strict, or None
)?
laravel.Sessions.use_encryption(settings.app_key)  // AES-GCM "v1." session payloads
```

`boot_app(settings)` in `app/Services/AppService.blood` calls this when the `AppActions` layer is constructed, enables `Sessions.use_encryption(settings.app_key)`, and runs `Sessions.gc(now_ms())` once. The starter's `start_session` helper (used by `begin_web` and the other session-entry helpers) also runs `Sessions.gc(now)` before `Sessions.begin`, so expired sessions are reclaimed lazily on session-bearing requests without a separate scheduler. `Sessions.Database` applies its own schema migration automatically; `Sessions.Memory` is for tests/process-local development (encryption is a no-op there).

`now_ms()` in `app/Http/Controllers/WebHelpers.blood` returns Unix epoch milliseconds from the wall clock (`std.sys.Clock.wall()`, clamped to `0` before the epoch), matching signed URLs, action tokens, API token expiry, cache TTLs, and session timestamps. Use `std.perf.now_ns()` only for monotonic durations such as rate-limit windows or elapsed-time measurements, never for persisted expiry timestamps.

### Begin, use, and commit a session

```blood
pub fn visit(req: laravel.Request) -> laravel.Response needs { laravel.Sessions, std.sys.Clock } fails { sql.Error } {
    let now: u64 = now_ms()
    let session: laravel.Session = laravel.Sessions.begin(req, now)?

    let visits: str = session.get("visits") ?? "0"
    let count: u64 = std.num.parse_u64(visits) catch {
        std.Malformed { .. } => 0,
        std.Overflow { .. } => 0,
    }
    session.put("visits", "${count + 1}")
    session.flash("flash", "Welcome back!")

    let cookie: laravel.Cookie = laravel.Sessions.commit(session, now)?
    let body: str = "Visits: ${count + 1}"
    laravel.Response.text(200, body).with_cookie(cookie)
}
```

- `Sessions.begin(req, now)` reads the configured cookie; missing/expired ids start a fresh session.
- `session.get(key)` reads persistent values or the current request's flash data (`session.flash_value(key)` reads flash only).
- `session.put(key, value)` persists; `session.flash(key, value)` makes a value visible on the next request only; `session.pull(key)` reads and removes; `session.forget(key)` removes; `session.has(key)` checks existence.
- `Sessions.commit(session, now)` persists the session and returns the cookie (rotating/minting an id when needed). Attach it with `Response.with_cookie(cookie)`.
- `session.regenerate()` rotates the id on commit (login/privilege change); `session.invalidate()` clears data and rotates the id (logout).
- Other helpers: `Sessions.has(id)`, `Sessions.destroy(id)`, `Sessions.gc(now)`, `Sessions.len()`.
- Cookies default to `Path=/`, `HttpOnly`, `SameSite=Lax`, and the configured `Max-Age`; `Sessions.configure` controls name, TTL, `Secure`, and `SameSite`. Set `SESSION_SECURE=true` in `.env` for any HTTPS deployment (including TLS terminated at a proxy); the starter's `boot_app` passes `settings.session_secure` to `Sessions.configure`.

The starter `WebHelpers.begin_web` wraps the common pattern: begin/resume, read `flash`, commit cookie, derive CSRF token from the cookie value:

```blood
let session: laravel.Session = laravel.Sessions.begin(req, now)?
let flash: str = session.get("flash") ?? ""
let cookie: laravel.Cookie = laravel.Sessions.commit(session, now)?
let csrf: str = laravel.Csrf.token(settings.app_key, cookie.value)
```

### Signed cookies

For values that must not be tampered with (preferences, remember hints), use `CookieSigner`:

```blood
let signer: laravel.CookieSigner = laravel.CookieSigner.new(settings.app_key)
let signed: str = signer.sign("dark")
assert signer.verify(signed) == .Some("dark")

let response: laravel.Response = laravel.Response.text(200, "ok")
    .with_signed_cookie(signer.clone(), laravel.Cookie.new("prefs", "dark"))
let value: Option<str> = req.signed_cookie(signer, "prefs")
```

Signing detects tampering but does **not** encrypt the value; do not put secrets in signed cookies.

## Auth helpers

`laravel.Auth` stores the authenticated user's numeric id in the session under `auth.id`.

```blood
laravel.Auth.login(mut session, user.id)          // stores id, clears remember, regenerates session id
laravel.Auth.login_remember(mut session, user.id) // also sets auth.remember = "1"
laravel.Auth.check(session)                       // bool
laravel.Auth.id(session)                          // Option<u64>
laravel.Auth.remembered(session)                  // bool
laravel.Auth.logout(mut session)                  // invalidates and rotates the session
```

Call these after `Sessions.begin` and before `Sessions.commit`. On logout, flash a message **after** `Auth.logout` (invalidate clears flash bags):

```blood
pub fn logout_submit(req: laravel.Request, settings: laravel.AppSettings) -> laravel.Response needs { laravel.Sessions, std.sys.Clock } fails { sql.Error } {
    let now: u64 = now_ms()
    let session: laravel.Session = laravel.Sessions.begin(req, now)?
    laravel.Auth.logout(mut session)
    session.flash("flash", "You have been signed out.")
    let cookie: laravel.Cookie = laravel.Sessions.commit(session, now)?
    laravel.Response.see_other("/").with_cookie(cookie)
}
```

`login_remember` only records the remember flag in the session. The starter login flow extends this with a long-lived signed `laravel_remember` cookie bound to `password_hash|remember_version`: logout increments `remember_version` so copied cookies stop working, password changes/resets also invalidate remembered cookies, and authenticated sessions carry an `auth.credential` password-hash fingerprint so changing the password, resetting it, or deleting the account invalidates other active sessions. The starter also revokes personal API tokens on password change/reset/account deletion.

## Password hashing with PBKDF2

`laravel.PasswordHasher` uses salted PBKDF2-HMAC-SHA256 (600,000 iterations, matching current OWASP guidance, and a 32-byte key by default):

```blood
fn hash_password(password: str, salt: str) -> str fails { sql.Error } {
    let hasher: laravel.PasswordHasher = laravel.PasswordHasher.new()
    let digest: str = try {
        hasher.hash(password, salt)?
    } catch {
        std.crypto.Pbkdf2Error.InvalidIterations => fail sql.Error.Usage,
        std.crypto.Pbkdf2Error.EmptyOutput => fail sql.Error.Usage,
        std.crypto.Pbkdf2Error.OutputTooLong => fail sql.Error.Usage,
    }
    digest
}

fn verify_password(password: str, salt: str, expected: str) -> bool {
    let hasher: laravel.PasswordHasher = laravel.PasswordHasher.new()
    hasher.verify(password, salt, expected)
}
```

- `hasher.with_iterations(1_000)` speeds up tests; keep the 600k default (or higher) in production.
- `verify` is constant-time (`constant_time_eq`) and returns `false` on malformed digests.
- Store the digest plus the salt (or a scheme-derived salt such as `"app:" + email`). Use the **same** salt construction when seeding and when verifying; a mismatch looks like a wrong password.
- Blood's crypto is pre-alpha and unaudited; do not use it for high-value production secrets yet. PBKDF2 supports `needs_rehash` and SHA-512 upgrades (see Chapter 15); bcrypt/argon2 are not available.

## Gate authorization

`laravel.Gate` is a stateless registry of policies keyed by ability name:

```blood
fn manage_project(user_id: u64, resource: str) -> bool {
    if user_id == 1 { return true } // seeded admin
    let expected: str = "owner:$user_id"
    resource == expected
}

fn gate() -> laravel.Gate {
    let g: laravel.Gate = laravel.Gate.new()
    laravel.Gate.define(mut g, "manage", manage_project)
    g
}
```

Check from a controller or helper:

```blood
pub fn can_manage(user_id: u64, owner_id: u64) -> bool {
    let resource: str = "owner:$owner_id"
    laravel.Gate.can(gate(), user_id, "manage", resource)
}

// Or with a session (guests and unknown abilities deny):
let allowed: bool = laravel.Gate.check(gate(), session, "manage", resource)
```

Policies receive only `(user_id, resource)`; encode role or ownership in the user id (admin) and a resource string (for example `"owner:7"`). Return `403` pages or guard writes when `can` is false. Never rely only on hiding UI buttons: enforce the check in the POST handler.

## Step-by-step: add a protected account page

1. Create a users table/repository (see [Chapter 8](08-database-migrations-repositories.md)), or start with a seeded admin user.
2. Add login GET/POST actions and a logout POST action to `Actions.blood`, `AppActions.run`, and `routes/web.blood` (remember CSRF `_token` in the form).
3. On POST `/login`, validate email/password, look up the user by email, call `verify_password`, then `Auth.login(mut session, user.id)` (or `login_remember` when a checkbox is present), flash a welcome message, and redirect with `see_other("/")`.
4. Add an authenticated helper:

```blood
pub fn current_user(session: laravel.Session) -> Option<app.User> needs { sql.Db } fails { sql.Error } {
    match laravel.Auth.id(session) {
        .Some(id) => laravel.SqlRepository.find(app.user_repository(), id.to_i64())?,
        .None => .None,
    }
}
```

5. In the protected POST handler, check `Auth.id(session)` and `Gate.can(...)`; redirect to `/login` when unauthenticated, render a `403` HTML page when forbidden.
6. Add tests for: guest redirect, invalid credentials, successful login and flash, session cookie rotation, logout, forbidden delete, and admin allowed delete. See `skeleton/tests/Feature/app_tests.blood` for the starter auth/CSRF flow.

## Common pitfalls

- Forgetting to attach the `Cookie` returned by `commit` means the browser never receives the session id.
- Calling `Auth.login` after `commit` does nothing until the next commit; always mutate the session before committing.
- Reading a flash message consumes it for the next request only; use `put` for persistent values.
- Tokens are bound to the session cookie id; after login/logout the id rotates, so pages rendered after a redirect use the new token automatically.
- `Gate` denies unknown abilities and guests by default; construct and define policies before checking.

Next: [Chapter 8 — SQL, migrations, and repositories](08-database-migrations-repositories.md).
