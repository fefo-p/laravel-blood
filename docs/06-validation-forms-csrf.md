# 06 — Validation, forms, and CSRF

This chapter shows how to accept user input safely: validate it, show errors, preserve values across redirects, and protect web forms with CSRF tokens.

## Validation with `Validator`

```blood
pub fn create_note(req: laravel.Request) -> laravel.Response {
    let validator: laravel.Validator = laravel.Validator.new(req.input())
    validator.rules("title", "required|string|min:3|max:120")
    validator.rules("body", "required|string|min:10|max:5000")
    validator.rules("email", "required|email")
    validator.rules("status", "nullable|in:draft,published")
    let result: laravel.ValidationResult = validator.validate()

    if result.failed() {
        return result.to_response() // 422 JSON: {"message": "...", "errors": {"field": ["..."]}}
    }

    let title: str = result.string("title") ?? ""
    let body: str = result.string("body") ?? ""
    laravel.Response.json(201, NoteCreated { title, body })
}
```

Built-in rules (pipe-delimited):

`required`, `nullable`, `string`, `integer`, `numeric`, `boolean`, `email`, `url`, `uuid`, `alpha`, `alphanumeric`/`alpha_numeric`, `digits`, `min:N`, `max:N`, `between:A,B`, `size:N`, `in:a,b`, `not_in:a,b`, `confirmed`, `same:field`, `different:field`, `starts_with:x`, `ends_with:x`, `lowercase`, `uppercase`.

- Missing optional fields skip remaining rules. Missing/whitespace-only required fields produce `"The <field> field is required."`
- For `integer`/`numeric` fields, `min`/`max`/`between` compare numeric values; for strings they compare Unicode character counts.
- `confirmed` expects `${field}_confirmation` in the input.
- `ValidationResult` methods: `passed()`, `failed()`, `error_count()`, `errors() -> Map<str, Vec<str>>`, `field_errors(field)`, `first_error(field)`, `string(field)`, `u64(field)`, `i64(field)`, `bool(field)`, `value(field)`, `into_input()`, `to_errors()`, `to_response()`, `to_error_bag()`.

### Custom rules

```blood
pub fn hex_color_rule(value: str, _arg: str) -> bool {
    let text: str = value.trim().clone()
    if text.len() != 7 && text.len() != 4 { return false }
    if !text.starts_with("#") { return false }
    let bytes: [u8] = text
    for i in 1..bytes.len() {
        let b: u8 = bytes[i]
        let ok: bool = (b >= '0' && b <= '9') || (b >= 'a' && b <= 'f') || (b >= 'A' && b <= 'F')
        if !ok { return false }
    }
    true
}

let validator: laravel.Validator = laravel.Validator.new(req.input())
validator.custom("hex_color", hex_color_rule, "The {field} field must be a hex color like #4f46e5.")
validator.rules("accent_color", "required|hex_color")
let result: laravel.ValidationResult = validator.validate()
```

`{field}` and `{arg}` are replaced in custom messages; rule arguments follow `:` and arrive as the second callback argument (`hex_color` has no argument).

### `FormRequest` and `ErrorBag`

```blood
let fr: laravel.FormRequest = laravel.FormRequest.new(req)
let validator: laravel.Validator = fr.validator([
    ("email", "required|email"),
    ("password", "required|string|min:8|confirmed"),
])
validator.custom("hex_color", hex_color_rule, "The {field} field must be a hex color.")
validator.rules("accent_color", "hex_color")
let result: laravel.ValidationResult = validator.validate()

let bag: laravel.ErrorBag = result.to_error_bag()
assert bag.count() == result.error_count() || bag.is_empty()
```

`FormRequest.validate(rules)` is a shortcut when no custom rule wiring is needed. `ErrorBag` supports `new`, `add(field, message)`, `has`, `first`, `all`, `is_empty`, and `count` for controllers/views that prefer field-level retrieval.

## Rendering errors in web forms

Web forms typically post to an action, redirect back on validation failure with flashed errors and old input, and redirect forward on success. The Helix demo in this repository is a complete reference (`demo/app/Http/Controllers/ProjectController.blood` and `demo/resources/views/projects.blood`); here is a small self-contained contact form.

### 1. Actions and routes

```blood
// app/Http/Actions.blood — add:
pub const ACTION_CONTACT_FORM: u32 = 4
pub const ACTION_CONTACT_SUBMIT: u32 = 5
```

```blood
// routes/web.blood — inside with_group("web", ...):
web.get_action("/contact", app.ACTION_CONTACT_FORM)
web.name("contact.form")
web.post_action("/contact", app.ACTION_CONTACT_SUBMIT)
web.name("contact.submit")
```

### 2. Controller

```blood
// app/Http/Controllers/ContactController.blood
namespace app

pub fn contact_form(req: laravel.Request, settings: laravel.AppSettings) -> laravel.Response needs { laravel.Sessions } fails { sql.Error } {
    let ctx: WebContext = begin_web(req, settings)?
    let content: str = laravel.contact_form_content(ctx.csrf, ctx.flash, "")
    let shell: laravel.ShellPage = laravel.ShellPage {
        title: "Contact",
        content,
        flash: "",
        csrf: ctx.csrf,
    }
    let page: str = laravel.render_shell(settings, shell)
    laravel.Response.html(200, page).with_cookie(ctx.cookie)
}

pub fn contact_submit(req: laravel.Request, settings: laravel.AppSettings) -> laravel.Response needs { laravel.Sessions, std.sys.Clock } fails { sql.Error } {
    let result: laravel.ValidationResult = laravel.FormRequest.new(req).validate([
        ("name", "required|string|min:2|max:80"),
        ("email", "required|email|max:180"),
        ("message", "required|string|min:10|max:2000"),
    ])
    if result.failed() {
        return flash_redirect(req, settings, "/contact", "Please fix the highlighted fields.")?
    }
    flash_redirect(req, settings, "/contact", "Thanks! Your message was received.")?
}

pub fn flash_redirect(req: laravel.Request, settings: laravel.AppSettings, location: str, message: str) -> laravel.Response needs { laravel.Sessions, std.sys.Clock } fails { sql.Error } {
    let now: u64 = now_ms()
    let session: laravel.Session = laravel.Sessions.begin(req, now)?
    session.flash("flash", message)
    let cookie: laravel.Cookie = laravel.Sessions.commit(session, now)?
    laravel.Response.see_other(location).with_cookie(cookie)
}

pub fn validation_text(result: laravel.ValidationResult) -> str {
    let out: str = ""
    let all: Map<str, Vec<str>> = result.errors()
    for field in all.keys_view() {
        let messages: Vec<str> = all.lookup(field) ?? []
        for message in messages {
            if out.len() > 0 { out.push(" ") }
            out.push(message)
        }
    }
    out
}
```

Use `validation_text(result)` instead of the generic flash when you want the exact rule messages. Store old values in the session if you want to prefill fields after a failed redirect (`session.flash("old_name", name)` etc.), and read them on the GET before `commit`.

### 3. View helper

```blood
// resources/views/contact.blood
namespace laravel

pub fn contact_form_content(csrf: str, error: str, old_name: str) -> str {
    let data: Input = Input.from_pairs([
        ("csrf_token", csrf.clone()),
        ("error", error.clone()),
        ("old_name", old_name.clone()),
    ])
    let template: str = r##"<div class="mx-auto max-w-xl">
  <h1 class="text-3xl font-bold tracking-tight">Contact</h1>
  {{#if error}}<div class="mt-4 rounded-lg border border-rose-200 bg-rose-50 px-4 py-3 text-sm text-rose-700 dark:border-rose-900 dark:bg-rose-950/50 dark:text-rose-200">{{ error }}</div>{{/if}}
  <form method="post" action="/contact" class="mt-6 space-y-4 rounded-2xl border border-slate-200 bg-white p-6 shadow-sm dark:border-slate-800 dark:bg-slate-900">
    <input type="hidden" name="_token" value="{{ csrf_token }}">
    <label class="block text-sm font-medium">Name<input class="mt-1 w-full rounded-lg border border-slate-300 px-3 py-2 text-sm dark:border-slate-700 dark:bg-slate-950" name="name" value="{{ old_name }}" required></label>
    <label class="block text-sm font-medium">Email<input class="mt-1 w-full rounded-lg border border-slate-300 px-3 py-2 text-sm dark:border-slate-700 dark:bg-slate-950" type="email" name="email" required></label>
    <label class="block text-sm font-medium">Message<textarea class="mt-1 w-full rounded-lg border border-slate-300 px-3 py-2 text-sm dark:border-slate-700 dark:bg-slate-950" name="message" rows="4" required></textarea></label>
    <button class="rounded-lg bg-indigo-600 px-4 py-2 text-sm font-semibold text-white" type="submit">Send</button>
  </form>
</div>"##
    View.render(template, data)
}
```

Notice the raw-string delimiter `r##"..."##` because the HTML contains `value="#..."`? Here there is no `"#`, but using extra hashes is a safe habit whenever markup might include `"#` (for example color placeholders or anchors in attributes).

### 4. Register actions and test

Add `ACTION_CONTACT_FORM => contact_form(req, settings)?,` and `ACTION_CONTACT_SUBMIT => contact_submit(req, settings)?,` to `AppActions.run`, then test the full CSRF flow:

```blood
let form: laravel.TestResponse = client.get(application, "/contact")
assert form.status_is(200)
let cookie: str = client.cookie("laravel_session") ?? ""
let token: str = laravel.Csrf.token(AppSettings.default().app_key, cookie)
let ok: laravel.TestResponse = client.post_form(
    application,
    "/contact",
    "_token=$token&name=Ada&email=ada%40example.com&message=Hello+from+the+form",
)
assert ok.status_is(303) && ok.location() == .Some("/contact")
let page: laravel.TestResponse = client.get(application, "/contact")
assert page.see("Thanks! Your message was received.")
```

## CSRF protection

The starter app mounts `Middleware.Csrf(CsrfConfig { secret: settings.app_key, session_cookie: settings.session_cookie })` on the `web` group only. Therefore:

- Safe methods (`GET`, `HEAD`, `OPTIONS`, `TRACE`) pass without a token.
- Unsafe methods (`POST`, `PUT`, `PATCH`, `DELETE`) must include the token as form field `_token` or header `X-CSRF-Token`.
- Tokens are stateless HMAC-SHA256(`APP_KEY`, `"csrf:" + session_id`) values derived with `laravel.Csrf.token(secret, session_id)`. They rotate when the session id rotates (on login/logout), so recompute tokens on each rendered page.
- Missing/mismatched tokens return `419` with `CSRF token mismatch` (or a JSON `ErrorEnvelope` when the request prefers JSON). API routes in the `api` group have no CSRF middleware and stay token-free for JSON clients.
- `APP_KEY` is the signing secret for both CSRF and signed cookies. Set a strong random value of at least 32 bytes in `.env` for shared deployments (for example `laravel-blood -k .` or `openssl rand -base64 32`, optionally prefixed with `base64:`); the starter placeholder, empty/short keys, and trivially repetitive keys are accepted only in `local`/`testing` and boot fails (`ConfigError`) elsewhere. HTML responses default to `Cache-Control: no-store` so per-session CSRF tokens are not cached by shared proxies.
- To inspect or verify tokens manually: `laravel.Csrf.verify(secret, session_id, token)` and `laravel.constant_time_eq(a, b)` for constant-time comparisons.

To use a custom form field or header name, set `field_name` / `header_name` on `CsrfConfig`.

## Redirects, flash data, and status codes

- `Response.see_other(location)` returns `303 See Other` with `Location`, ideal after form POSTs (the browser follows with GET and does not resubmit on refresh).
- `session.flash("flash", message)` is read on the next request via `session.get("flash") ?? ""` and then cleared; persistent values use `session.put`.
- Always attach the returned `Cookie` from `Sessions.commit` to the response (`with_cookie`) so the session survives.
- Validation failures: redirect back (`303`) with flashed error; API failures: `result.to_response()` (`422` JSON) or `laravel.error_response(req, 422, "...")` for a JSON envelope.
- A successful creation usually redirects to the new resource (`/notes/{id}`) with a flashed confirmation.

Next: [Chapter 7 — Sessions, auth, and gates](07-sessions-auth-gates.md).
