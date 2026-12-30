# Extras de la plataforma: límite de peticiones, URLs firmadas, i18n, tareas programadas, almacenamiento, cliente HTTP y herramientas

Este capítulo cubre los módulos añadidos más allá del ciclo de petición básico: límite de peticiones, URLs temporales firmadas, localización, cron, ficheros y subidas, cliente HTTP saliente con transporte falso, dobles de prueba, soft deletes, factorías/seeders, generadores de código y validación de configuración.

## Límite de peticiones

`RateLimiter` es un servicio con una capa en memoria, `RateLimiter.Memory`, una capa compartida respaldada por caché, `RateLimiter.Cache` (`CacheStore.Database`/`CacheStore.Redis`), y una capa dedicada en Redis, `RateLimiter.Redis`:

```blood
provide { RateLimiter.Memory } {
    let first: RateLimitResult = RateLimiter.hit("api:1.2.3.4", 60, 60_000, 10_000)
    assert first.allowed && first.remaining == 59
    RateLimiter.reset("api:1.2.3.4")
    RateLimiter.clear()
}

provide {
    std.sys.Host,
    crypto.Unaudited,
    tls.Unaudited,
    RateLimiter.Redis(RedisConfig.from_config(config)),
} {
    // Los contadores se comparten entre procesos/instancias; si Redis falla se deniega (429).
    let shared: RateLimitResult = RateLimiter.hit("api:1.2.3.4", 60, 60_000, 10_000)
}
```

Los contadores de `RateLimiter.Memory` son por proceso y se reinician tras un reinicio. El starter usa `RateLimiter.Cache` por defecto para que los contadores sobrevivan reinicios y se compartan entre sus procesos hijo de trabajo (mediante `CacheStore.Database` respaldado por la base de datos); para varias instancias establece `RATE_LIMITER=redis` en `.env` (el starter conecta `RateLimiter.Redis` cuando se selecciona) o aplica límites en el borde (por ejemplo `limit_req` de Nginx). `RateLimiter.Cache` guarda contadores con el `CacheStore` configurado y falla cerrado ante errores de almacenamiento. `RateLimiter.Redis` usa un script Lua atómico de ventana fija y falla cerrado si Redis no está disponible.

Adjunta el middleware a rutas con `Middleware.Throttle`:

```blood
let cfg: ThrottleConfig = ThrottleConfig.per_minute(30)
// o: ThrottleConfig { limit: 10, window_ms: 1_000, cookie: "laravel_session" }
// tras un proxy local de confianza: ThrottleConfig.per_minute(30)
//     .with_header("X-Forwarded-For")
//     .with_trusted_proxies(settings.trusted_proxies)  // APP_TRUSTED_PROXIES
app.with(Middleware.Throttle(cfg), |mut r: Router<()>| {
    r.post("/login", login_handler)
})
```

La clave usa la cookie configurada (`cookie`) si está presente; si no, la cabecera reenviada de confianza cuando `header` está configurada y el peer de la petición está en `trusted_proxies`; si no, la dirección del peer (`Request.with_peer_addr` / `Request.from_http_with_peer`); si no, `"anonymous"`. `header` está vacía por defecto y las cabeceras falsificables como `X-Forwarded-For` se ignoran salvo que el peer sea de confianza; las cadenas `X-Forwarded-For` se recorren de derecha a izquierda para que las entradas iniciales añadidas por el cliente no reinicien la cuota. `trusted_proxies` acepta IPv4/IPv6 exactas, CIDR IPv4, `loopback` o `"*"` explícito. Las peticiones sintéticas o de transportes que no exponen el peer nunca son de confianza y se agrupan como `"anonymous"` salvo que se configure cookie. Con `by_route` (por defecto) también incluye el nombre de la ruta o la ruta, de modo que cada ruta tiene su propia cuota. Al exceder la cuota responde `429 Too Many Requests` con `Retry-After`, `X-RateLimit-Limit` y `X-RateLimit-Remaining: 0`.

`Application.handle` y `Application.dispatch` requieren el servicio `RateLimiter`; la app inicial provee `laravel.RateLimiter.Cache` por defecto (o `laravel.RateLimiter.Redis` con `RATE_LIMITER=redis`) en `public/index.blood` y `laravel.RateLimiter.Memory` en sus pruebas.

## URLs temporales firmadas

Firma un método y una ruta/query canónica con `SignedUrl` (HMAC-SHA256 sobre método, ruta con query ordenada y caducidad):

```blood
let target: str = SignedUrl.temporary("/downloads/report.pdf", APP_KEY, 900_000, now_ms)
// "/downloads/report.pdf?expires=<ms>&signature=<hex>"

if !req.has_valid_signature(APP_KEY, now_ms) {
    return error_response(req, 403, "Invalid or expired link")
}
```

`SignedUrl.verify` comprueba el método HTTP, la ruta canónica con todos los parámetros de consulta no reservados (ordenados para que reordenarlos no invalide), `expires` y `signature`; cambiar/añadir/quitar parámetros o usar otro método invalida la firma. `SignedUrl.sign(path, secret, expires_at_ms)` firma una URL GET, `SignedUrl.sign_method(method, path, secret, expires_at_ms)` firma otro método y `SignedUrl.signature(...)` devuelve solo la etiqueta hexadecimal.

## Localización

`Translator` es un catálogo puro con idioma de respaldo, interpolación `:placeholder` y pluralización:

```blood
let t: Translator = Translator.new("en")
t.add("en", "welcome", "Hello :name")
t.add("es", "welcome", "Hola :name")
t.add("en", "apples", "apple|apples")
t.add("en", "files.one", ":count file")
t.add("en", "files.other", ":count files")

t.translate_with("es", "welcome", [("name", "Ada")])   // "Hola Ada"
t.translate("fr", "welcome")                           // usa el respaldo "en"
t.choice("en", "apples", 2)                            // "apples"
t.choice("en", "files", 3)                             // "3 files"
```

Carga catálogos desde JSON `{"en": {"clave": "valor"}, "es": {...}}` con `Translator.from_json(texto, "en")`. `Locale.resolve(req, "en", ["en", "es"])` elige el idioma desde `?lang=`, la cookie `locale` o `Accept-Language`, volviendo al valor por defecto.

## Tareas programadas

`Schedule` agrupa tareas cron de 5 campos (o presets `@hourly`/`@daily`) analizadas por `pkg/schedule`:

```blood
let s: Schedule = Schedule.new()
s.task("cleanup", "0 3 * * *")?
s.task("heartbeat", Schedule.every_minute())?

let due_names: Vec<str> = s.due_names(epoch_ns)
let upcoming: Vec<(str, i64)> = s.upcoming(epoch_ns)
let ran: Vec<str> = s.run_due(epoch_ns, { name, ts => run_task(name, ts) })
```

`Scheduler.new(s)` envuelve un `Schedule` y recuerda el último minuto UTC de cada tarea, así que `run_due` no repite una tarea dentro del mismo minuto (`reset()` limpia la protección). Atajos: `Schedule.every_minute()`, `hourly()`, `daily()`, `weekly()`, `monthly()`.

## Almacenamiento, subidas y respuestas de ficheros

`Storage` es un almacén en memoria ruta→bytes; `LocalDisk` escribe bajo un directorio raíz y rechaza traversal y escapes por symlink canonicalizando raíz y candidato con `std.sys.Fs.resolve`:

```blood
let store: Storage = Storage.new()
store.put_text("docs/readme.md", "# Hello")
store.get_text("docs/readme.md")
store.put_text("../escape", "ignorado")

let disk: LocalDisk = LocalDisk.new("storage/app")
disk.write("invoices/1.pdf", bytes)?
disk.exists("invoices/1.pdf")?
disk.read("invoices/1.pdf")?
```

`Multipart.parse_with(req, MultipartConfig { max_body_bytes, max_file_bytes, max_field_bytes, max_parts })` decodifica cuerpos `multipart/form-data` con límites explícitos (por defecto: 16 MiB de cuerpo, 10 MiB por archivo, 1 MiB por campo, 1.000 partes); `Multipart.parse(req)` usa los valores por defecto. Valida los archivos con `UploadedFile.allowed_content_type` / `allowed_extension` y sanea nombres con `UploadedFile.safe_name`:

```blood
if Multipart.parse(req) is .Some(form) {
    let title: Option<str> = form.field("title")
    if form.file("avatar") is .Some(file) {
        let name: str = file.filename
        let bytes: Vec<u8> = file.data
    }
}
```

`FileResponse.serve(req, data, content_type)` calcula un `ETag` BLAKE3, responde `304` a `If-None-Match` y soporta `Range: bytes=...` con `206`/`416`. `FileResponse.download(req, data, content_type, filename)` añade `Content-Disposition: attachment` con el nombre saneado.

## Cliente HTTP saliente

Construye peticiones con `Http.*` y envíalas con el servicio `HttpTransport`:

```blood
let res: HttpResponse = Http.get("https://api.example.com/users")
    .header("X-Request-Id", id)
    .bearer(api_token)
    .timeout_ms(5_000)
    .retries(2)
    .send()?
if res.is_ok() {
    let user: User = res.json<User>()?
}
```

`HttpTransport.Fake` (capa por defecto) registra peticiones y responde desde una cola para pruebas:

```blood
provide { HttpTransport.Fake } {
    HttpTransport.fake([Http.response(200, "pong")])
    let res: HttpResponse = Http.get("https://api.test/ping").send()?
    assert res.body == "pong"
    assert HttpTransport.recorded()[0].url == "https://api.test/ping"
    HttpTransport.clear()
}
```

Para tráfico real provee `HttpTransport.Live` con la pila de cliente de `pkg/http`:

```blood
provide { crypto.Unaudited, tls.Unaudited, http.Client.Host, HttpTransport.Live } {
    let res: HttpResponse = Http.get("https://example.com").send()?
}
```

## Dobles de prueba

- `EventDispatcher.record()` captura cada evento `(nombre, payload)`; inspecciona con `recorded()`, `recorded_count()` y `clear_recorded()`.
- `Mail.Memory` guarda los mensajes enviados (`Mail.messages()`, `Mail.last()`, `Mail.len()`).
- `Queue` en memoria expone `pending`, `failed` y `failed_count`.
- `HttpTransport.Fake` registra peticiones y sirve respuestas en cola.
- `TestClient`/`TestResponse` (Capítulo 11) ejecutan la aplicación completa en proceso.

## Soft deletes

`QueryBuilder` entiende `deleted_at` cuando se activa:

```blood
let live: Vec<Post> = QueryBuilder.table("posts").soft_deletes().get()?
let with_trashed: i64 = QueryBuilder.table("posts").with_trashed().count()?
let only_trashed: Vec<Post> = QueryBuilder.table("posts").only_trashed().get()?
let changed: i64 = QueryBuilder.table("posts").where_eq("id", sql.int(7)).soft_delete(now_ms)?
let restored: i64 = QueryBuilder.table("posts").with_trashed().where_eq("id", sql.int(7)).restore()?
```

`SqlRepository.soft_deletes("deleted_at")` aplica la misma protección: las lecturas excluyen filas borradas y `soft_delete(repo, id, now_ms)`, `restore(repo, id)`, `only_trashed(repo)` y `find_with_trashed(repo, id)` las gestionan. `delete` sigue siendo borrado físico.

## Factorías y seeders

`Faker` es un generador determinista con semilla y `Factory<T>` construye registros tipados con una función:

```blood
priv fn build_user(move f: Faker) -> User {
    let rng: Faker = f
    User { id: 0, name: rng.name(), email: rng.email() }
}

let factory: Factory<User> = Factory.seeded<User>(build_user, 42)
let users: Vec<User> = factory.make_many(10)
```

Helpers de Faker: `next_u64`, `u64_between`, `boolean`, `pick`, `word`, `words`, `sentence`, `first_name`, `last_name`, `name`, `email`, `digits`.

`Seeder` ejecuta bloques SQL con nombre una sola vez y los registra en la tabla `seeders` (versión de migración reservada `900004`):

```blood
let seeder: Seeder = Seeder.new("roles", ["INSERT INTO roles (name) VALUES ('admin')"])
let applied: Vec<str> = Seeder.run([seeder], now_ms)?
let names: Vec<str> = Seeder.applied()?
assert Seeder.reset(["roles"])? == 1
```

## Comandos de scaffolding

`Make.*` escribe archivos iniciales bajo la raíz de la app (crea directorios padre y no sobrescribe archivos existentes):

| Llamada | Salida |
|---|---|
| `Make.controller(root, "blog-post")` | `app/Http/Controllers/BlogPostController.blood` |
| `Make.model(root, "blog-post")` | `app/Models/BlogPost.blood` |
| `Make.migration(root, "create_posts", 42)` | `database/migrations/42_create_posts.blood` y su registro en `app/Services/AppService.blood` |
| `Make.seeder(root, "posts")` | `database/seeders/PostsSeeder.blood` |
| `Make.factory(root, "posts")` | `database/factories/PostsFactory.blood` |
| `Make.middleware(root, "auth")` | `app/Http/Middleware/AuthMiddleware.blood` |
| `Make.request(root, "store-post")` | `app/Http/Requests/StorePostRequest.blood` |

`Console.dispatch(root, args, now_ms)` interpreta `make:controller NAME`, `make:model NAME`, `make:migration NAME [VERSION]`, `make:seeder NAME`, `make:factory NAME`, `make:middleware NAME`, `make:request NAME` y `help`, devolviendo `ConsoleResult { code, output }`. Los nombres se normalizan con `studly_case` / `snake_case`. `make:migration` también registra la llamada `<NAME>_migrations()` generada en `app/Services/AppService.blood` (actualizando el formato antiguo de `migrations()` de una sola expresión si hace falta) para que el siguiente `laravel-blood migrate` la detecte. El esqueleto incluye `console.blood` (entry `laravel.console.main`) y `laravel-blood <command>` ejecuta los comandos de la app desde su raíz: `migrate`, `migrate:status`, `migrate:rollback [steps]`, `make:*`, `list`/`help`; `laravel-blood --help` lista todos ellos.

## Cascada y validación de configuración

`Config.load_cascade(".env", "production", config_keys())` carga `.env`, superpone `.env.production` si existe y luego las variables de entorno reales. `Config.check` y `Config.validate` informan claves faltantes o con tipo inválido sin mostrar valores secretos:

```blood
let problems: Vec<str> = config.check([
    ("APP_KEY", "required"),
    ("APP_DEBUG", "bool"),
    ("APP_PORT", "u16"),
    ("SESSION_LIFETIME", "u64"),
])
assert problems.len() == 0

let ok: Result<(), ConfigError> = try config.validate([("APP_KEY", "required")])
```

Tipos de regla: `required`, `bool`, `u16`, `u64`, `i64`.

Anterior: [Capítulo 13 — Despliegue](13-deploy.md).
