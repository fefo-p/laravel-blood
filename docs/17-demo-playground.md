# 17 — Interactive demo pages

The starter guide ships four interactive demo pages under the docs viewer. They are available only where the docs are available (`APP_ENV=local` or `testing`); outside those environments the routes are not registered and answer `404`.

Every demo page shows the effective configuration it will use (mail settings, queue driver, event dispatcher, notification channels, and log sink), renders a CSRF-protected form or button, redirects back with a flash message, and writes log lines to the application log (`storage/logs/laravel.log` for `blood run`, or `Log.Memory` in tests). Mail, event, and queued-mail actions log at `info`; the notification demo logs at the submitted notification level (`warning`/`error` map to the same log level, `info`/`success` to `info`), so `LOG_LEVEL=warn` keeps warning and error notifications visible.

- [Send an email](/docs/demo/mail) — sends a message directly with `laravel.Mail` through `Mail.Configured` (`MAIL_MAILER=log|smtp`, `MAIL_HOST`, `MAIL_PORT`, `MAIL_ENCRYPTION`, `MAIL_FROM_ADDRESS`, ...). Secrets are shown as set/not set, never their values.
- [Queue an event](/docs/demo/event) — dispatches a `DatabaseQueue` job, drains it, and runs the payload through `laravel.EventDispatcher` with two chained listeners.
- [Queue an email](/docs/demo/queued-mail) — dispatches a `DatabaseQueue` job and sends the email after the inline drain.
- [Queue a notification](/docs/demo/notification) — dispatches a `DatabaseQueue` job, stores a notification in the `notifications` table for the signed-in user (or `0` for guests), and sends it through the mail layer.

Spanish versions live under `/docs/es/demo/{mail,event,queued-mail,notification}` and share the same endpoints and configuration display.

## How the demo is wired

- Routes: `/docs/demo/{kind}` and `/docs/es/demo/{kind}` (GET renders the page, POST runs the action) point at `ACTION_DEMO` in `app/Http/Actions.blood` and are registered only when `docs_enabled` is true.
- Controller: `app/Http/Controllers/DemoController.blood` validates input with `FormRequest`, builds `DemoEventJob`, `DemoMailJob`, and `DemoNotificationJob` JSON values for `DatabaseQueue`, and logs each action with `laravel.Log` (the notification demo uses `laravel.notification_log_level` so log lines match the submitted level).
- Queue handling: `DatabaseQueue.open()` persists jobs in `queue_jobs` with three attempts and a 1s backoff. The demo drains due jobs inline with `work_with(now, handler)` so the queue job handlers themselves use `Log`, `Mail`, and `sql.Db` and the result is immediately visible; production applications run `work_loop_with`/`daemon_with` under a supervisor instead.
- Configuration: `AppSettings` in `config/app.blood` now exposes the `MAIL_*` values read from `.env` so the demo pages can display them without exposing `MAIL_PASSWORD`.

> **Production note:** `Mail.send` ignores SMTP failures by design. The demo handlers use `Mail.try_send` so they can log delivery errors and return `.Fail(...)` for queued mail when SMTP delivery fails. Use `Mail.try_send` in your own code too when you need to react to SMTP failures.

Next: [Chapter 10 — Services, cache, queue, mail, events, and logging](10-services-cache-queue-mail-events-log.md).
