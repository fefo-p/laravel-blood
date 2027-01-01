# 04 — Enrutamiento, HTTP y middleware

Este capítulo cubre el registro de URL, la lectura de peticiones, la construcción de respuestas, la agrupación de rutas, el uso de middleware y la comprensión del límite de errores.

## Registro de rutas

Todas las rutas se registran en `laravel.Application<S>` dentro de `bootstrap/app.blood`, normalmente mediante funciones auxiliares en `routes/web.blood` y `routes/api.blood`.

```blood
// Plain handler route (no services):
web.get("/hello/{name}", hello_name)
web.name("hello")

// Service-aware action route (dispatched through AppActions):
web.get_action("/about", app.ACTION_ABOUT)
web.name("about")
```

Métodos disponibles tanto en `Router` como en `Application`:

- `get`, `post`, `put`, `patch`, `delete`, `options`, `head`, `any`
- `get_action`, `post_action`, `put_action`, `patch_action`, `delete_action`, `options_action`, `head_action`, `any_action`
- `redirect(path, location)` → `302 Found`; `redirect_permanent(path, location)` → `301 Moved Permanently`
- `resource(path, ResourceActions { ... })` → rutas de acciones RESTful (ver abajo)
- `group(prefix, |mut r| { ... })`, `with(mw, |mut r| { ... })`, `with_many(middleware, |mut r| { ... })`
- `name(name)` da un nombre a la ruta registrada más recientemente; `name_group(prefix, |mut r| { ... })` antepone prefijos a los nombres; `scope(prefix, name_prefix, |mut r| { ... })` establece ambos.

Toda función auxiliar de ruta que modifica una app o un router toma `mut application` / `mut web`. Dentro de los closures el parámetro ya es `mut`; llama a las funciones auxiliares con `mut`.

### Parámetros y precedencia

```blood
web.get("/users/{id}", show_user)              // required parameter
web.get("/archive/{year}/{month?}", archive)   // optional parameter
web.get("/files/*path", files)                 // terminal wildcard, captures remaining path
```

- `req.param("id") -> Option<str>` devuelve un valor decodificado de porcentaje.
- `req.param_u64("id") -> Option<u64>` analiza un parámetro numérico.
- La precedencia de coincidencia es segmento estático > `{parameter}` > opcional > comodín, de izquierda a derecha, independientemente del orden de registro. Coloca `/users/new` y `/users/{id}` en cualquier orden; `new` gana para `/users/new`.
- Las rutas se normalizan: las barras duplicadas se colapsan y las barras finales se recortan (excepto `/`).
- `HEAD` recurre a un `GET` coincidente a menos que exista una ruta `HEAD` explícita.
- `OPTIONS` sin una ruta explícita responde `204` con una cabecera `Allow`. Los métodos incorrectos devuelven `405` con `Allow`.

### Rutas con nombre y URL inversas

```blood
let home: Option<str> = application.url("home", [])
let show: Option<str> = application.url("api.projects.show", [("id", "7")])
```

Los parámetros no utilizados se convierten en campos de consulta codificados como formulario. Los nombres desconocidos o los parámetros obligatorios faltantes devuelven `None`.

### Rutas de recursos

```blood
// routes/api.blood
api.name_group("api.", |mut named: laravel.Router<()>| {
    named.resource("/projects", laravel.ResourceActions {
        index: app.ACTION_API_PROJECTS_INDEX,
        store: app.ACTION_API_PROJECTS_STORE,
        show: app.ACTION_API_PROJECTS_SHOW,
        destroy: app.ACTION_API_PROJECTS_DESTROY,
    })
})
```

`ResourceActions` tiene `index`, `create`, `store`, `show`, `edit`, `update`, `destroy`; los ids en cero se omiten. Las rutas usan `{id}` y los nombres `${last_path_segment}.index`, `.create`, `.store`, `.show`, `.edit`, `.update` (PATCH + PUT), `.destroy`. Envuélvelas en `name_group("api.", ...)` dentro del grupo `/api` para que los nombres de las rutas de API no colisionen con los nombres de las rutas web.

### Rutas de redirección

```blood
web.redirect("/home", "/")
web.redirect_permanent("/legacy/projects", "/projects")
```

Las rutas de redirección son `302`/`301` con una cabecera `Location` y no ejecutan un manejador. La app inicial usa una redirección para que el enlace a la documentación tenga una URL estable:

```blood
// Registered by the starter only when docs_enabled(settings.app_env) is true (local/testing).
web.redirect("/docs", "/docs/README.md")
web.name("docs")
web.get_action("/docs/{file}", app.ACTION_DOCS)
web.name("docs.page")
```

`docs_page` lee `docs/{file}` mediante `std.sys.Fs`, restringe los nombres a archivos `*.md` sin recorrido de rutas y renderiza el Markdown en una página visor HTML con estilos usando el paquete predeterminado `laravel_markdown` (`markdown.document(content, "Documentation")`). Como `AppActions` la llama, su capa declara `needs { sql.Db, laravel.Sessions, std.sys.Fs }` (el `std.sys.Host` de producción proporciona Fs; las pruebas proporcionan `std.sys.SystemFs`). Fuera de `local`/`testing` las rutas no se registran, `docs_page` también devuelve `404` como comprobación defensiva y la página de inicio oculta su enlace a la documentación.

## Peticiones

`laravel.Request` expone el método, la ruta, la consulta, el cuerpo, las cabeceras, las cookies, los parámetros de ruta y los ayudantes de JSON:

```blood
@derive(std.Json, Eq, Show)
pub struct Payload {
    pub id: u64,
    pub title: str,
}

pub fn inspect(req: laravel.Request) -> laravel.Response {
    let method: str = req.method.as_str()
    let path: str = req.path
    let page: Option<str> = req.query("page")
    let title: str = req.input_value("title") ?? ""
    let all: laravel.Input = req.input()           // query + body + route params (body wins)
    let age: Option<u64> = all.u64("age")
    let header: Option<str> = req.header("X-Request-Id")
    let token: Option<str> = req.bearer()
    let cookie: Option<str> = req.cookie("laravel_session")
    let accepts_json: bool = req.wants_json()

    laravel.Response.json(200, Payload { id: 1, title })
}
```

- `req.input()` devuelve una bolsa `Input`; `Input.get(key) -> Option<str>`, `get_or`, `u64`, `i64`, `bool`, `pairs`, `keys`, `has`, `merge`, `remove`. Los cuerpos JSON se aplanan con notación de puntos para objetos anidados (`"address.city"`).
- `Request.post("/x").with_json(...)`, `.with_form(...)`, `.with_header(...)`, `.with_bearer(...)`, `.with_cookie(...)` construyen peticiones en las pruebas.
- `req.json<T>()` decodifica un cuerpo JSON tipado y falla con `std.json.Bad`; `req.is_json()` comprueba `Content-Type`; `req.wants_json()` comprueba `Accept` para clientes JSON/API.

## Respuestas

```blood
let text: laravel.Response = laravel.Response.text(200, "plain text")
let html: laravel.Response = laravel.Response.html(200, "<h1>Hello</h1>")
let created: laravel.Response = laravel.Response.json(201, payload)
let empty: laravel.Response = laravel.Response.no_content()
let redirect: laravel.Response = laravel.Response.see_other("/thanks")
let found: laravel.Response = laravel.Response.redirect("/new")
let permanent: laravel.Response = laravel.Response.redirect_permanent("/v2")
let missing: laravel.Response = laravel.Response.not_found()
let custom: laravel.Response = laravel.Response.new(418)
```

- `Response.with_header(name, value)` establece o reemplaza una cabecera y devuelve la respuesta (encadenamiento: `laravel.Response.html(200, page).with_cookie(cookie)`).
- `with_added_header` añade cabeceras repetidas (`Set-Cookie`, `Vary`); las cabeceras con CR/LF o bytes de control se rechazan.
- `Response.content_type(value)` establece `Content-Type`; `Response.with_cookie(cookie)` añade `Set-Cookie`.
- `Response.text_body(r)` / `Response.json_body<T>(r)` inspeccionan una respuesta dentro del código del framework o de las pruebas.
- `laravel.escape_html(text)` escapa `&`, `<`, `>`, `"` y `'` para la salida HTML. Las vistas escapan automáticamente; úsalo cuando construyas HTML a mano.

## Middleware

`Application.new()` crea dos grupos con nombre, `web` y `api`, cada uno con `Middleware.SecurityHeaders`. La app inicial añade CSRF a `web` y CORS configurado a `api` en `app/Providers/AppServiceProvider.blood` (nunca de forma global y nunca en rutas HTML):

```blood
// app/Providers/AppServiceProvider.blood
namespace laravel

pub fn register_middleware(mut app: laravel.Application<()>, settings: AppSettings) {
    let cors: laravel.CorsConfig = if settings.cors_allowed_origins.len() == 0 {
        laravel.CorsConfig {}
    } else {
        laravel.CorsConfig.origins(settings.cors_allowed_origins.clone())
    }
    app.add_group_middleware("api", laravel.Middleware.Cors(cors))
    app.add_group_middleware("web", laravel.Middleware.Csrf(laravel.CsrfConfig {
        secret: settings.app_key.clone(),
        session_cookie: settings.session_cookie.clone(),
    }))
}
```

`bootstrap/app.blood` llama a `laravel.register_middleware(mut application, settings)`. Middleware disponible:

- `Middleware.SecurityHeaders` — añade `X-Content-Type-Options: nosniff`, `X-Frame-Options: DENY`, `Referrer-Policy: strict-origin-when-cross-origin`, `Permissions-Policy: camera=(), microphone=(), geolocation=(), payment=()` y `Cache-Control: no-store` en respuestas HTML que no establecieron su propia política de caché (los tokens se incrustan en las páginas renderizadas). `finish_pipeline` también aplica las cabeceras de seguridad básicas a todos los resultados, incluidos `404`, `405`, `OPTIONS` automático, errores de manejador y errores de la tabla de rutas.
- `Middleware.SecurityHeadersConfigured(SecurityHeadersConfig)` — cabeceras básicas más `Content-Security-Policy` configurable (por defecto `default-src 'self'; script-src 'self'; style-src 'self'; img-src 'self' data:; font-src 'self'; connect-src 'self'; object-src 'none'; base-uri 'self'; frame-ancestors 'none'; form-action 'self'`) y `Strict-Transport-Security` (`max-age=31536000; includeSubDomains`). Construye desde `SecurityHeadersConfig.production()`, añade hashes/nonces de scripts en línea con `.with_script_hash(body)` / `.with_script_nonce(nonce)` / `.with_script_source(...)`, sustituye toda la política con `.with_csp(...)`, activa `.report_only` o desactiva HSTS con `.with_hsts("")`. El starter registra esto de forma global en `AppServiceProvider` y calcula hashes de sus tres scripts en línea mediante `layout_script_bodies()`.
- `Middleware.Cors(CorsConfig)` — cabeceras de respuesta CORS y manejo automático de preflight. Por defecto deniega todas las peticiones de origen cruzado; `CorsConfig.origins([...])` refleja los orígenes exactos listados con `Access-Control-Allow-Credentials: true` y `Vary: Origin`; `CorsConfig.permissive()` permite `*` sin credenciales para API genuinamente públicas. Los preflight no permitidos no se cortocircuitan (sin cabecera `Access-Control-Allow-Origin`).
- `Middleware.Csrf(CsrfConfig { secret, session_cookie, field_name, header_name })` — protege los métodos inseguros (`POST`/`PUT`/`PATCH`/`DELETE`) en las rutas del grupo. Los métodos seguros pasan; los tokens faltantes o no coincidentes devuelven `419` (`CSRF token mismatch` o un `ErrorEnvelope` JSON).
- `Middleware.Before(fn(move Request) -> Option<Response>)` — cortocircuita cuando devuelve `.Some(response)`.
- `Middleware.After(fn(move Request, move Response) -> Response)` — transforma las respuestas en orden inverso.

Middleware de ruta con alcance:

```blood
web.with(laravel.Middleware.SecurityHeaders, |mut scoped: laravel.Router<()>| {
    scoped.get("/private", handler)
})
```

El middleware de grupo se ejecuta antes que el middleware con alcance de ruta. El middleware global se ejecuta para todos los resultados, incluidos 404/405 y el OPTIONS automático. Para las respuestas automáticas `OPTIONS`/`405`, el framework ejecuta el middleware CORS adjunto a la ruta de mejor coincidencia de ruta (los ganchos CSRF/auth de ruta no se ejecutan porque no se ejecuta ningún manejador), por lo que el CORS de grupo y el preflight funcionan cuando se montan en el grupo `api` sin exponer las rutas HTML.

## Errores y depuración

- Las rutas no coincidentes responden `404`; los métodos incorrectos responden `405` con `Allow`; el `OPTIONS` automático responde `204` con `Allow`.
- `HandlerError { status, message }` (o `HandlerError.new(status, message)`) devuelto desde una acción hace fallar la petición con ese estado. Para peticiones JSON el cuerpo es `{"error": "...", "status": ...}` (`laravel.ErrorEnvelope`); en caso contrario, texto plano.
- Los mensajes `HandlerError` 5xx se registran mediante `Log.error` y se reemplazan con `Internal Server Error` a menos que `APP_DEBUG=true` en `local`/`testing` (o `Application.with_debug(true)` directamente). Los mensajes 4xx son visibles.
- `laravel.error_response(req, status, message)` construye manualmente la respuesta de error del framework.
- Los conflictos de la tabla de rutas o los patrones mal formados se almacenan en `Router.error()`; despachar una app así devuelve `500` (los detalles solo en modo de depuración).

## Paso a paso: añadir un endpoint de API JSON

1. Añade `ACTION_API_STATUS: u32 = 4` en `app/Http/Actions.blood`.
2. Añade una función de controlador:

```blood
// app/Http/Controllers/StatusController.blood
namespace app

@derive(std.Json, Eq, Show)
pub struct StatusPayload {
    pub status: str,
    pub name: str,
}

pub fn status_api(_req: laravel.Request, settings: laravel.AppSettings) -> laravel.Response {
    laravel.Response.json(200, StatusPayload {
        status: "ok",
        name: settings.app_name.clone(),
    })
}
```

3. Despáchala en `AppActions.run`: `ACTION_API_STATUS => status_api(req, settings),`.
4. Registra la ruta en `routes/api.blood` dentro del grupo `/api`:

```blood
api.get_action("/status", app.ACTION_API_STATUS)
api.name("api.status")
```

5. Prueba con `curl -s -H 'Accept: application/json' http://127.0.0.1:8080/api/status` y añade una prueba de `TestClient`:

```blood
let res: laravel.TestResponse = client.get(application, "/api/status")
assert res.status_is(200)
let payload: app.StatusPayload = res.json<app.StatusPayload>()?
assert payload.status == "ok"
```

6. Ten en cuenta que la ruta de API está en el grupo `api`, por lo que está exenta del CSRF web. Los POST de formularios web siguen necesitando `_token` (próximos capítulos).

Siguiente: [Capítulo 5 — Vistas, parciales y Tailwind CSS v4](05-views-partials-and-tailwind.md).
