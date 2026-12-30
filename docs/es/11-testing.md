# 11 — Pruebas

Blood tiene pruebas de primera clase: `blood test` descubre bloques `test "..." { ... }` en archivos de paquetes y archivos `*_tests.blood` en todo el espacio de trabajo. Laravel Bloodline proporciona `Test`, `TestClient` y `TestResponse` para pruebas HTTP sin sockets, además de `http.call` para el análisis real del protocolo.

## Estructura de las pruebas

```blood
namespace laravel

test "home page responds with security headers" {
    provide {
        std.sys.Clock.Fixed,
        std.sys.Random.Fixed,
        sql.sqlite.Memory,
        laravel.Sessions.Memory,
        laravel.CacheStore.Memory,
        laravel.Mail.Memory,
        laravel.Log.Memory,
        laravel.RateLimiter.Memory,
        app.AppActions(AppSettings.default()),
        app.Http(AppSettings.default()),
    } {
        let application: laravel.Application<()> = laravel.build_app()
        let client: laravel.TestClient = laravel.TestClient.new()
        let res: laravel.TestResponse = client.get(application, "/")
        assert res.status_is(200)
        assert res.has_header_value("X-Frame-Options", "DENY")
    }
}
```

- `provide { ... }` conecta capas explícitas para cada prueba. No dependas de las capas de servicio predeterminadas en las pruebas; proporciona `Log.Memory`, `RateLimiter.Memory`, `Sessions.Memory` o `Sessions.Database`, `CacheStore.Memory` o `CacheStore.Database`, `Mail.Memory`, la capa de base de datos, `app.AppActions(settings)` y (para comprobaciones del protocolo) `app.Http(settings)`.
- `std.sys.Clock.Fixed` es necesario para `Application.dispatch`/`TestClient` (`std.perf.now_ns`), y `std.sys.Random.Fixed` para `Sessions.Memory`/`Sessions.Database`, `sql.sqlite.Memory` y `sql.sqlite.Open` (SQLite siembra `random()`/`randomblob()`).
- Las capas de PostgreSQL también necesitan `crypto.Crypto` y `tls.Tls`; proporciona `crypto.Unaudited`/`tls.Unaudited` (o `tls.Disabled` para fallar cerrado) alrededor de la configuración de `sql.pg` y `Pooled`.
- Las pruebas omiten las filas `fails`; un `?` dentro de una prueba hace fallar la prueba si hay error. Las pruebas pueden usar `std.r#test.TempDir` y `std.sys.Fs` con `provide { std.sys.SystemFs, std.sys.SystemEnv }`.
- Los archivos de pruebas no deben compilarse en el binario de producción; mantenlos en `tests/` o en archivos hermanos `*_tests.blood` (la prueba de inicio vive en `tests/Feature/app_tests.blood`).

Comandos para ejecutar:

```sh
blood test                 # all workspace tests
blood test -k "contact"    # filter by test name substring
blood test --list          # list tests
blood test 'test name'     # exact/substring selection
```

## Aserciones de TestResponse

`TestClient` recuerda las cookies y las cabeceras predeterminadas entre peticiones (`with_header`, `set_cookie`, `clear_cookies`, `cookie(name)`, `follow`). `TestResponse` expone:

- `status`, `headers`, `body`
- `header(name)`, `header_values(name)`, `text()`
- `json<T>() fails { std.json.Bad }` (llámalo una sola vez con `?`: `let health: app.Health = res.json<app.Health>()?`)
- `cookie(name)`, `cookies()`
- `is_ok`, `is_redirect`, `is_client_error`, `is_server_error`
- `status_is(code)`, `see(needle)`, `location()`, `redirects_to(location)`, `has_header_value(name, value)`
- `TestResponse.from_response(response)`

`Test.get/post_json/post_form/put_json/patch_json/delete/request` dirigen apps puras `Application<S>` a través de `Application.handle` con estado explícito (sin servicios, sin rutas de acción). `Test.dispatch(app, state, req)` dirige `Application.dispatch` y necesita `{ Actions, Log }`. `TestClient` es para `Application<()>` con rutas de acción y middleware.

## Probar formularios web y CSRF

```blood
let page: laravel.TestResponse = client.get(application, "/contact")
assert page.status_is(200)
let cookie: str = client.cookie("laravel_session") ?? ""
let token: str = laravel.Csrf.token(AppSettings.default().app_key, cookie)

let missing: laravel.TestResponse = client.post_form(application, "/contact", "name=Ada")
assert missing.status_is(419) && missing.see("CSRF token mismatch")

let submitted: laravel.TestResponse = client.post_form(
    application,
    "/contact",
    "_token=$token&name=Ada&email=ada%40example.com&message=Hello+from+the+test",
)
assert submitted.status_is(303) && submitted.location() == .Some("/contact")

let after: laravel.TestResponse = client.get(application, "/contact")
assert after.see("Thanks! Your message was received.")
```

- Analiza los cuerpos de formulario manualmente o usa `laravel.Request.post("/path").with_form("...")` para cuerpos de varias líneas.
- Prueba la validación de formularios JSON con `ValidationErrors` (`{ message, errors }`), el 404 con `ErrorEnvelope` y los fallos de CSRF JSON con `Accept: application/json` (el cuerpo es `ErrorEnvelope`).
- Después de `Auth.login`/cierre de sesión, el id de sesión rota; obtén la nueva cookie de `client.cookie("...")` antes de derivar el siguiente token CSRF.
- Los mensajes flash aparecen una vez en la respuesta posterior a una redirección; al volver a obtener la página ya no deberían mostrarse.

## Probar JSON de la API

```blood
let invalid: laravel.TestResponse = client.post_json(
    application,
    "/api/projects",
    r##"{"name":"x","slug":"x","description":"short","points":-1,"accent_color":"nope"}"##,
)
assert invalid.status_is(422)
let errors: laravel.ValidationErrors = invalid.json<laravel.ValidationErrors>()?
assert (errors.errors.lookup("name") ?? []).len() == 1

let created: laravel.TestResponse = client.post_json(
    application,
    "/api/projects",
    r##"{"name":"API Project","slug":"api-project","description":"Created through the API.","points":5,"accent_color":"#10b981"}"##,
)
assert created.status_is(201)
let project: app.Project = created.json<app.Project>()?
assert project.slug == "api-project"
```

Usa cadenas sin procesar con suficientes almohadillas (`r##"..."##`) siempre que el JSON contenga cadenas del estilo `"#10b981"` o comillas escapadas. Las rutas de la API en el grupo `api` no necesitan tokens CSRF.

## Probar servicios y persistencia

```blood
test "database-backed sessions and cache survive layer restarts" {
    provide { std.sys.SystemFs, std.sys.SystemEnv } {
        let dir = std.r#test.TempDir.with_prefix("my-app-test")?
        defer std.r#test.TempDir.close_quiet(move dir)
        let db_path: str = std.path.join(std.r#test.TempDir.path(dir), "database.db")
        let settings: AppSettings = AppSettings.default()

        provide {
            std.sys.Clock.Fixed,
            std.sys.Random.Fixed,
            sql.sqlite.Open(db_path, .{}),
            laravel.Sessions.Database,
            laravel.CacheStore.Database,
            laravel.Log.Memory,
            laravel.Mail.Memory,
            app.AppActions(settings.clone()),
        } {
            laravel.CacheStore.put("k", "v", .None, 0)?
            assert laravel.Sessions.len()? == 0
        }

        provide {
            std.sys.Clock.Fixed,
            std.sys.Random.Fixed,
            sql.sqlite.Open(db_path, .{}),
            laravel.Sessions.Database,
            laravel.CacheStore.Database,
            laravel.Log.Memory,
            laravel.Mail.Memory,
            app.AppActions(settings.clone()),
        } {
            assert laravel.CacheStore.get("k", 0)? == .Some("v")
        }
    }
}
```

- Las rutas de `TempDir` persisten entre ámbitos `provide` dentro de la prueba; `defer TempDir.close_quiet(move dir)` realiza la limpieza.
- Usa `sql.sqlite.Open(db_path, .{})` para persistir; `sql.sqlite.Memory` se renueva por cada bloque `provide`.
- Prueba la bandeja de salida de `Mail.Memory` con `laravel.Mail.len()` / `last()` / `messages()`; prueba los registros con `laravel.Log.entries()` y `clear()` entre fases.
- Las pruebas de persistencia necesitan `test_caps: [.Env]` en `package.blood` y `provide { std.sys.SystemFs, std.sys.SystemEnv }` alrededor de `TempDir`. Escribe archivos con `std.sys.write_text(path, text)?` y léelos con `std.sys.Fs.read_text(path)?`.

## HTTP a nivel de protocolo

`http.call` ejercita el adaptador real de peticiones/respuestas de `pkg/http` sin abrir un socket:

```blood
let health: http.Response = http.call(http.Method.Get, "/health")
assert health.status == 200
let parsed: app.Health = std.json.decode_bytes<app.Health>(health.body.as_bytes())?

let created: http.Response = http.call(
    http.Method.Post,
    "/api/status",
    "Content-Type: application/json",
    r#"{"ok":true}"#,
)
```

Para una prueba combinada del protocolo incluye `std.sys.Clock.Fixed`, `std.sys.Random.Fixed`, base de datos/servicios, `app.AppActions(settings)` y `app.Http(settings)`, y luego llama a `http.call` (la capa `Http` enruta mediante `Application.dispatch` internamente).

## Probar excepciones y modo de depuración

`blood.ErrorEnvelope { error, status }` decodifica las respuestas de error. Para probar errores 500 ocultos, elimina una tabla (`let _ = sql.exec("DROP TABLE projects", [])?`) y comprueba que la respuesta pública dice `Internal Server Error` mientras `Log.entries()` contiene una línea de error; luego construye una app con `AppSettings { debug: true }` (cuyo `app_env` predeterminado es `local`) mediante `build_app_with` y comprueba que el mensaje detallado es visible. La salida de depuración está restringida a `local`/`testing`; con `app_env: "production"` permanece oculta incluso cuando `debug: true`. No restaures nada: usa un bloque `provide` nuevo por prueba.

## Lista de verificación de pruebas

- Códigos de estado y tipo de contenido; cabeceras de seguridad; cookies (atributos de `Set-Cookie`).
- Fallos de validación (422 JSON o redirección + flash) y fallos de CSRF (419).
- Autenticación: redirección de invitado, inicio de sesión inválido, inicio de sesión/recordar, cierre de sesión, comprobaciones de gate permitidas y prohibidas.
- CRUD SQL, filtros/grupos/agregados/upsert de consultas, relaciones perezosas/eager/pivote/morph/persistencia.
- Aciertos e invalidación de caché, despacho/trabajo/reintento de colas, bandeja de salida de correo, eventos, registros.
- Persistencia al reabrir el archivo SQLite cuando se usan capas de base de datos.
- Ejecuta `blood lint` después de escribir pruebas; mantén `ok: 0 lint findings`.

Siguiente: [Capítulo 12 — Patrones avanzados y puesta en producción](12-advanced-openapi-inertia-deployment.md).
