# 06 — Validación, formularios y CSRF

Este capítulo muestra cómo aceptar entrada de usuario de forma segura: validarla, mostrar errores, conservar valores entre redirecciones y proteger los formularios web con tokens CSRF.

## Validación con `Validator`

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

Reglas integradas (delimitadas por barras verticales):

`required`, `nullable`, `string`, `integer`, `numeric`, `boolean`, `email`, `url`, `uuid`, `alpha`, `alphanumeric`/`alpha_numeric`, `digits`, `min:N`, `max:N`, `between:A,B`, `size:N`, `in:a,b`, `not_in:a,b`, `confirmed`, `same:field`, `different:field`, `starts_with:x`, `ends_with:x`, `lowercase`, `uppercase`.

- Los campos opcionales faltantes omiten las reglas restantes. Los campos obligatorios faltantes o con solo espacios producen `"The <field> field is required."`
- Para los campos `integer`/`numeric`, `min`/`max`/`between` comparan valores numéricos; para las cadenas comparan recuentos de caracteres Unicode.
- `confirmed` espera `${field}_confirmation` en la entrada.
- Métodos de `ValidationResult`: `passed()`, `failed()`, `error_count()`, `errors() -> Map<str, Vec<str>>`, `field_errors(field)`, `first_error(field)`, `string(field)`, `u64(field)`, `i64(field)`, `bool(field)`, `value(field)`, `into_input()`, `to_errors()`, `to_response()`, `to_error_bag()`.

### Reglas personalizadas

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

`{field}` y `{arg}` se reemplazan en los mensajes personalizados; los argumentos de la regla siguen a `:` y llegan como segundo argumento del callback (`hex_color` no tiene argumento).

### `FormRequest` y `ErrorBag`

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

`FormRequest.validate(rules)` es un atajo cuando no se necesita conectar reglas personalizadas. `ErrorBag` admite `new`, `add(field, message)`, `has`, `first`, `all`, `is_empty` y `count` para controladores/vistas que prefieren la recuperación por campo.

## Renderizar errores en formularios web

Los formularios web normalmente envían a una acción, redirigen de vuelta cuando falla la validación con errores y entrada anterior enviados como flash, y redirigen hacia adelante cuando tienen éxito. La demo Helix de este repositorio es una referencia completa (`demo/app/Http/Controllers/ProjectController.blood` y `demo/resources/views/projects.blood`); aquí hay un pequeño formulario de contacto autocontenido.

### 1. Acciones y rutas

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

### 2. Controlador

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

Usa `validation_text(result)` en lugar del flash genérico cuando quieras los mensajes exactos de las reglas. Guarda los valores anteriores en la sesión si quieres precargar los campos después de una redirección fallida (`session.flash("old_name", name)` etc.) y léelos en el GET antes de `commit`.

### 3. Ayudante de vista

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

¿Ves el delimitador de cadena sin procesar `r##"..."##` porque el HTML contiene `value="#..."`? Aquí no hay ningún `"#`, pero usar hashes adicionales es un hábito seguro siempre que el marcado pueda incluir `"#` (por ejemplo, marcadores de color o anclas en atributos).

### 4. Registrar acciones y probar

Añade `ACTION_CONTACT_FORM => contact_form(req, settings)?,` y `ACTION_CONTACT_SUBMIT => contact_submit(req, settings)?,` a `AppActions.run`, luego prueba el flujo CSRF completo:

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

## Protección CSRF

La app inicial monta `Middleware.Csrf(CsrfConfig { secret: settings.app_key, session_cookie: settings.session_cookie })` solo en el grupo `web`. Por lo tanto:

- Los métodos seguros (`GET`, `HEAD`, `OPTIONS`, `TRACE`) pasan sin token.
- Los métodos inseguros (`POST`, `PUT`, `PATCH`, `DELETE`) deben incluir el token como campo de formulario `_token` o cabecera `X-CSRF-Token`.
- Los tokens son valores HMAC-SHA256(`APP_KEY`, `"csrf:" + session_id`) sin estado derivados con `laravel.Csrf.token(secret, session_id)`. Rotan cuando rota el id de sesión (al iniciar o cerrar sesión), así que vuelve a calcular los tokens en cada página renderizada.
- Los tokens faltantes o no coincidentes devuelven `419` con `CSRF token mismatch` (o un `ErrorEnvelope` JSON cuando la petición prefiere JSON). Las rutas de API del grupo `api` no tienen middleware CSRF y siguen sin token para clientes JSON.
- `APP_KEY` es el secreto de firma tanto para CSRF como para las cookies firmadas. Establece un valor aleatorio fuerte de al menos 32 bytes en `.env` para despliegues compartidos (por ejemplo `laravel-blood -k .` u `openssl rand -base64 32`, opcionalmente con el prefijo `base64:`); el marcador de posición inicial, las claves vacías/cortas y las claves repetitivas triviales solo se aceptan en `local`/`testing` y el arranque falla (`ConfigError`) en otros entornos. Las respuestas HTML usan `Cache-Control: no-store` de forma predeterminada para que los tokens CSRF por sesión no sean almacenados en caché por proxies compartidos.
- Para inspeccionar o verificar tokens manualmente: `laravel.Csrf.verify(secret, session_id, token)` y `laravel.constant_time_eq(a, b)` para comparaciones en tiempo constante.

Para usar un nombre de campo de formulario o una cabecera personalizados, establece `field_name` / `header_name` en `CsrfConfig`.

## Redirecciones, datos flash y códigos de estado

- `Response.see_other(location)` devuelve `303 See Other` con `Location`, ideal después de POST de formularios (el navegador sigue con GET y no vuelve a enviar al refrescar).
- `session.flash("flash", message)` se lee en la siguiente petición mediante `session.get("flash") ?? ""` y luego se borra; los valores persistentes usan `session.put`.
- Adjunta siempre la `Cookie` devuelta por `Sessions.commit` a la respuesta (`with_cookie`) para que la sesión sobreviva.
- Fallos de validación: redirige de vuelta (`303`) con error enviado como flash; fallos de API: `result.to_response()` (`422` JSON) o `laravel.error_response(req, 422, "...")` para un envoltorio JSON.
- Una creación exitosa normalmente redirige al nuevo recurso (`/notes/{id}`) con una confirmación enviada como flash.

Siguiente: [Capítulo 7 — Sesiones, autenticación y gates](07-sessions-auth-gates.md).
