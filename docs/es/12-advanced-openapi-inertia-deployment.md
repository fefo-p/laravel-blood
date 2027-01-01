# 12 — Patrones avanzados y puesta en producción

Este capítulo final reúne patrones transversales y notas prácticas de despliegue.

## Paginación

`SqlRepository.paginate`, `QueryBuilder.paginate` y `Repository.paginate` devuelven todos `Page<T>`:

```blood
let page: laravel.Page<Note> = laravel.QueryBuilder.table("notes")
    .select(["id", "title", "body", "pinned", "views"])
    .order_by_desc("id")
    .paginate<Note>(current_page, 10)?

let meta: laravel.PageMeta = page.meta() // { page, per_page, total, last_page, from, to }
let links: Vec<laravel.PageLink> = laravel.Pagination.links(page.clone(), "/notes", [("q", "blood")])
let nav_html: str = laravel.Pagination.html(page, "/notes", [("q", "blood")])
let url: str = laravel.Pagination.url("/notes", [("q", "blood")], 2) // /notes?q=blood&page=2
```

- Lee `page` desde `req.query("page")`, analizándolo con `std.num.parse_u64` y usando 1 como valor de reserva.
- `Page.has_previous()`, `has_next()`, `previous_page()`, `next_page()`, `is_empty()`.
- `Pagination.url` conserva los pares de consulta excepto `page`; `Pagination.html` devuelve un `<nav class="pagination">` escapado (vacío si hay una sola página). Dale estilo con Tailwind en el contenedor padre.
- `PageMeta` deriva `std.Json`; devuelve un sobre `{ items, meta }` desde los endpoints de la API si los clientes necesitan metadatos de paginación.

## Emisión de OpenAPI

`laravel.OpenApi.document(app, title, version)` genera un documento JSON OpenAPI 3.1 mínimo a partir de la tabla de rutas (rutas, métodos, parámetros de ruta, ids de operación a partir de nombres de ruta, respuestas `200` genéricas):

```blood
pub fn openapi_json(_req: laravel.Request, settings: laravel.AppSettings) -> laravel.Response {
    let application: laravel.Application<()> = laravel.build_app_with(settings)
    let doc: str = laravel.OpenApi.document(application, "My App API", "0.1.0")
    laravel.Response.text(200, doc).content_type("application/json; charset=utf-8")
}
```

Regístralo en `web` o `api`; el `openapi.yaml` del esqueleto es el contrato escrito a mano que cubre las rutas de inicio (`/`, `/health`, `/api/health`, `/assets/app.css`, `/docs`, `/docs/{file}`) con esquemas, códigos de estado y ejemplos. Mantén ambos sincronizados cuando cambien las rutas o la API. Para el archivo de contrato:

- Usa `servers: [{ url: / }]` relativo (mismo origen; las URLs de localhost disparan advertencias de Redocly).
- Da a cada operación al menos una respuesta `4XX` y un `500` `ErrorEnvelope` donde SQL pueda fallar.
- En OpenAPI 3.1, los campos anulables usan `type: [integer, "null"]`, no `nullable: true`.
- Pon entre comillas las cadenas de ejemplo de YAML que contengan dos puntos.
- Valida con `npx --yes @redocly/cli@latest lint openapi.yaml` (objetivo: 0 errores, 0 advertencias).

## Páginas al estilo Inertia

`laravel.Inertia.page(component, props, version)` devuelve `200` JSON con `X-Inertia: true`:

```blood
pub fn projects_page(_req: laravel.Request, _settings: laravel.AppSettings) -> laravel.Response needs { sql.Db } fails { sql.Error } {
    let count: i64 = laravel.QueryBuilder.table("projects").count()?
    let props: Map<str, str> = Map.new<str, str>()
    props.insert("projects", std.text.show(count))
    laravel.Inertia.page("Projects/Index", props, "0.1.0")
}
```

`InertiaPage { component, props, version }` deriva `std.Json`. `Request.is_inertia(req)` comprueba `X-Inertia: true` si quieres bifurcar entre HTML y JSON. Este es un helper mínimo de JSON/cabeceras; no hay un adaptador JS incluido.

## Recursos, redirecciones y URLs con nombre

- `Router.resource` + `ResourceActions` mantienen coherentes las rutas de acción RESTful; envuelve los recursos de la API en `name_group("api.", ...)`.
- `web.redirect` / `web.redirect_permanent` responden `302`/`301` con `Location`.
- URLs inversas: `application.url("projects.show", [("id", "7")])`; verifica los nombres en las pruebas (`assert application.url(...) == .Some(...)`) porque los nombres duplicados sobrescriben la intención de búsqueda y los nombres ausentes devuelven `None`.
- Usa ids de acción explícitos y una sola capa `AppActions`; captura `sql.Error` en `run` y falla con `HandlerError` con estado 500 (registrado/oculto salvo en modo de depuración). Para errores de cliente esperados devuelve `HandlerError.new(422, "...")` o `laravel.error_response(req, 403, "...")`.

## Patrones de middleware

- Middleware global: `app.middleware(Middleware.Cors(...))`, `SecurityHeaders`, `Before`/`After` personalizados (se ejecuta para cada resultado, incluidos 404/405/OPTIONS automáticos).
- Middleware de grupo: `app.add_group_middleware("web", Middleware.Csrf(...))`, `app.add_group_middleware("api", Middleware.Cors(...))` (el inicio monta CORS configurado solo en `api`; un `CORS_ALLOWED_ORIGINS` vacío deniega todos los orígenes).
- Middleware de ruta: `router.with(mw, |mut r| { ... })`.
- `Before` puede cortar una petición en corto circuito y devuelve `.Some(response)`; `After` transforma las respuestas en orden inverso. Los hooks reciben instantáneas propias. Las respuestas automáticas `OPTIONS`/`405` ejecutan solo el middleware CORS de la ruta que mejor coincide con la ruta (ningún manejador se ejecuta, por lo que se omiten los hooks de CSRF/autenticación) para que el CORS de grupo se aplique sin exponer rutas HTML.
- Las cabeceras de seguridad de base (`X-Content-Type-Options`, `X-Frame-Options`, `Referrer-Policy`, `Permissions-Policy` y `Cache-Control: no-store` en HTML) se aplican a cada respuesta, incluidos los errores; sobrescríbelas en middleware si es necesario.

## Configuración de producción y despliegue

Consulta el [Capítulo 13 — Despliegue](13-deploy.md) para ver las configuraciones completas de Nginx y Apache, la configuración del servicio systemd, las indicaciones sobre TLS y el servicio directo del binario. Esta sección resume las opciones de capas en tiempo de ejecución y la lista de verificación.

`public/index.blood` proporciona capas de producción según `DB_CONNECTION`:

| Capa | Producción | Pruebas |
| --- | --- | --- |
| Base de datos | `sql.sqlite.Open`, `laravel.Mysql`, `sql.pg.Pooled` | `sql.sqlite.Memory` |
| Sesiones | `Sessions.Database` o `Sessions.Redis` | `Sessions.Memory` |
| Caché | `CacheStore.Database` o `CacheStore.Redis` | `CacheStore.Memory` |
| Correo | `Mail.Smtp` (por defecto en el starter) | `Mail.Memory` |
| Cola | `DatabaseQueue`, `RedisQueue` o `SqsQueue` | `Queue` en memoria o `DatabaseQueue` |
| Almacenamiento | `LocalDisk` o `S3Disk` | `Storage` en memoria o `LocalDisk` |
| Broadcasting | `Broadcast.Memory` o `Broadcast.Reverb` + `WebSocket` | `BroadcastHub` / `Broadcast.Memory` |
| Registro | `Log.File("storage/logs/laravel.log")` (archivo de líneas JSON + stderr) | `Log.Memory` |
| Servidor web | `app.Http` (`http.App`) + `serve_app` | `TestClient` / `http.call` |

Lista de verificación antes de compartir o alojar:
1. Establece un `APP_KEY` aleatorio y fuerte de al menos 32 bytes en `.env` (CSRF, cookies/URLs firmadas y cifrado; genéralo con `laravel-blood -k .` u `openssl rand -base64 32`, opcionalmente con el prefijo `base64:`) y mantén `.env` fuera del control de versiones. El arranque rechaza una clave ausente o vacía, el marcador de posición de inicio, claves cortas y claves trivialmente débiles fuera de `local`/`testing`.
2. Ejecuta `blood check`, `blood test`, `blood lint` (0 hallazgos) y el lint de OpenAPI.
3. Establece `APP_ENV=production`, `APP_DEBUG=false`; configura el driver de base de datos y las credenciales. El modo de depuración se fuerza a apagado automáticamente fuera de `local`/`testing`, pero mantén `APP_DEBUG=false` explícito por claridad.
4. Establece `CORS_ALLOWED_ORIGINS` en una lista de permitidos explícita, separada por comas, de orígenes del navegador que puedan llamar a `/api/*`; déjala vacía para denegar todas las peticiones de origen cruzado. CORS se monta solo en el grupo `api`.
5. Compila un binario autónomo con `blood build laravel.main -o app` (o ejecútalo con `blood run`). El binario lee `.env` en relación con su directorio de trabajo en cada inicio.
6. Termina TLS en un proxy de confianza si usas el servidor HTTP integrado; los adaptadores de MySQL/PostgreSQL necesitan redes seguras o terminación de TLS. Establece `SESSION_SECURE=true` en `.env` cuando sirvas por HTTPS para que la cookie de sesión lleve `Secure` (el inicio pasa `settings.session_secure` a `Sessions.configure`).
7. Cabeceras de seguridad: el starter registra globalmente `Middleware.SecurityHeadersConfigured(SecurityHeadersConfig.production())`, enviando una `Content-Security-Policy` estricta del mismo origen (incluidos hashes para los tres bloques `<script>` en línea del inicio) y `Strict-Transport-Security: max-age=31536000; includeSubDomains` en cada respuesta. Ajusta la política con `with_csp`/`with_script_hash`/`with_script_nonce` al añadir scripts en línea u orígenes externos; HSTS solo tiene sentido sobre TLS, así que mantén también las redirecciones HTTPS en el borde.
8. Mantén `/docs` deshabilitado en producción: el inicio solo lo registra en `local`/`testing`, `DocsController` devuelve `404` en otros entornos y `markdown` rechaza esquemas de enlace no seguros.
9. Los archivos SQLite y sus archivos lateral se crean con `0600` mediante `harden_sqlite_database`; mantén los directorios de la base de datos también solo para el propietario. El starter activa el cifrado AES-GCM de las cargas de sesión con `APP_KEY` en `boot_app`; mantén `APP_KEY` estable (rotarla o actualizar filas de sesión en texto plano reinicia esas sesiones), y aun así evita guardar secretos innecesarios en los valores de sesión.
10. Haz copias de seguridad del archivo o servidor de base de datos; restablece los datos locales de demostración/desarrollo con `rm -f database/database.db*`.
11. Mantén `package.lock` confirmado y ejecuta `blood pkg lock` después de cambiar los manifiestos (incluida la adición de paquetes de proveedores). Las sesiones expiradas se recuperan de forma perezosa mediante `Sessions.gc` en las rutas de arranque y `start_session` del inicio; añade `Middleware.Throttle` (Capítulo 14) o límites en el borde si la app está expuesta a tráfico no confiable. Las claves de throttling usan por defecto la dirección peer de la petición e ignoran cabeceras falsificables; solo habilita `X-Forwarded-For` con `with_header` + `with_trusted_proxies` (o `APP_TRUSTED_PROXIES`) tras un proxy de confianza. Usa `RATE_LIMITER=redis` / `RateLimiter.Redis` o `limit_req` en el borde para despliegues con varias instancias. El `http.WorkerPool` del starter (`HTTP_WORKERS`) ejecuta los manejadores en procesos hijo de trabajo aislados para que la E/S lenta no bloquee `/health` ni otras peticiones; mantén la concurrencia dentro de los recursos del host y prefiere workers de cola (`#15`) para trabajos largos en segundo plano.
12. Coloca Nginx o Apache delante para TLS y proxy todo el tráfico a `APP_HOST:APP_PORT` en loopback, o sigue la configuración directa del binario en el [Capítulo 13](13-deploy.md).

## Limitaciones y carencias actuales

- Blood está en pre-alfa; la criptografía/TLS no han sido auditados. El hashing de contraseñas PBKDF2 usa 600.000 iteraciones por defecto (según las recomendaciones de OWASP), pero la firma de cookies y la criptografía no están endurecidas para producción; todavía no hay bcrypt/argon2/rehash.
- Sin importaciones dinámicas/reflexión ni proc-macros: las rutas usan ids de acción explícitos y una sola capa; `Actions`/servicios son `needs` explícitos de Blood.
- Se admiten SQLite/PostgreSQL/MySQL; el adaptador de MySQL es TCP en claro con `mysql_native_password` (además de `caching_sha2_password` solo para cuentas con contraseña vacía), sin TLS, compresión, caching_sha2 con contraseña no vacía, sentencias preparadas ni paquetes de más de 16 MiB. PostgreSQL usa `crypto.Crypto`/`tls.Tls` de Blood; el inicio proporciona las capas no auditadas `crypto.Unaudited`/`tls.Unaudited` en `main`, y los operadores pueden cambiar a capas auditadas (o `tls.Disabled` para fallar cerrado) sin cambiar el código de la aplicación.
- El constructor de consultas soporta grupos/agregados/upsert, CTE, subconsultas EXISTS/IN, búsqueda full-text por dialecto e iteración por chunks; los predicados correlacionados columna-columna aún se escriben con SQL directo.
- Las relaciones cubren claves numéricas/de cadena, pivotes con payloads de cadena, morph-many y morph-to tipado; no hay clases de modelo dinámicas, por lo que los destinos de MorphTo se pasan explícitamente.
- Los bucles trabajadores (`Queue.work_loop`, `DatabaseQueue.work_loop`, `RedisQueue.work_loop`, `SqsQueue.work_loop`) no incluyen supervisor: ejecútalos bajo systemd/supervisor o un comando `blood run`. SMTP, drivers Redis/S3/SQS, broadcasting WebSocket local o externo tipo Reverb y predicados correlacionados están disponibles (Capítulo 15); todavía no hay rotación de archivos de registro ni configuración en caché, mientras la cascada `.env.{APP_ENV}` y la validación de configuración sí están disponibles (Capítulo 14), igual que las sesiones SQL cifradas y los tokens API personales (Capítulo 15).
- La emisión de OpenAPI es mínima basada en la tabla de rutas; los esquemas/cuerpos de petición viven en `openapi.yaml`. Inertia es un helper de JSON/cabeceras sin adaptador JS.
- Tailwind CSS se compila en tiempo de desarrollo con la CLI y se incrusta en `compiled.blood`; servir no requiere Node, pero reconstruir CSS requiere Node/npm.

## Dónde mirar después

- Código fuente del framework: `vendor/laravel_bloodline/src/` (Blood legible y verificado por tipos).
- La cobertura del starter y ejemplos viven en `skeleton/tests/Feature/app_tests.blood` y los capítulos de `docs/`; consulta la guía de auditoría externa para las brechas de paridad restantes.
- Referencia del lenguaje Blood: `blood guide`, `blood guide language`, `blood guide ownership`, `blood guide effects`, `blood guide std`, `blood guide traps`.
- Flujo de trabajo del repositorio: `README.md`, `CHANGELOG.md` y `AGENTS.md` en el repositorio de Laravel Bloodline.

Siguiente: [Capítulo 13 — Despliegue](13-deploy.md).

Ahora tienes el camino completo desde "Hello, world" hasta una aplicación probada con base de datos y paquetes bajo `vendor/`. ¡Feliz construcción!
