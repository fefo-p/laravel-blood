# Flujos de autenticación, cifrado, respuestas resilientes, observabilidad y escala

Este capítulo cubre la segunda ola de funciones: cifrado autenticado y sesiones SQL cifradas, hashes de contraseña autodescriptivos, tokens de restablecimiento/verificación, tokens API personales, respuestas `application/problem+json`, SSE/compresión/ETag/request-id/mantenimiento, páginas de error personalizadas, métricas y sondas de salud, colas avanzadas, bloqueos/etiquetas de caché, CTE/subconsultas/búsqueda full-text, route model binding, mailables y notificaciones en base de datos.

## Cifrado y sesiones cifradas

`Encrypter` envuelve AES-256-GCM (`std.crypto` sigue en pre-alpha/sin auditar). Los payloads son `"v1." + base64 estándar(nonce || ciphertext || tag)` con un nonce aleatorio de 12 bytes por llamada:

```blood
let enc: Encrypter = Encrypter.from_app_key(APP_KEY)?   // "base64:..." se decodifica; otras cadenas se derivan con BLAKE3
let payload: str = enc.encrypt("valor secreto")?         // necesita { std.sys.Random }
assert enc.decrypt(payload) == .Some("valor secreto")
assert enc.decrypt(manipulado) is .None                  // manipulación o clave incorrecta devuelven None
```

`Encrypter.from_bytes(key)` acepta claves de 16 o 32 bytes; `encrypt_hex_digest(valor)` es un HMAC-SHA256 con clave.

Para cifrar las sesiones SQL (`values_json` y `flash_json` pasan a ser cifrado `v1.`):

```blood
provide { sql.sqlite.Open(db_path, .{}), std.sys.Random.Live, Sessions.Database } {
    Sessions.configure("laravel_session", 86_400_000, true, "Lax")?
    Sessions.use_encryption(settings.app_key)
}
```

## Mejoras de hash de contraseñas

`PasswordHasher` sigue usando PBKDF2-HMAC-SHA256 (600.000 iteraciones por defecto) y añade:

```blood
let hasher: PasswordHasher = PasswordHasher.new().with_iterations(600_000)
let encoded: str = hasher.make(password)?                 // "pbkdf2_sha256$600000$<salt>$<hex>"
assert hasher.encoded_verify(password, encoded)           // usa iteraciones/algoritmo guardados
assert !hasher.needs_rehash(encoded)

let stronger: PasswordHasher = PasswordHasher.new().with_sha512()
if stronger.needs_rehash(encoded) {
    let next: str = stronger.make(password)?
}
```

`encoded_hash(password, salt)` codifica con sal explícita y `new_salt()` devuelve una sal hex aleatoria de 16 bytes. `needs_rehash` es verdadero para hashes mal formados, otro algoritmo o iteraciones distintas.

## Tokens de restablecimiento y verificación

`ActionToken` emite tokens HMAC-SHA256 sin estado ligados a propósito, usuario, caducidad y secreto:

```blood
let token: str = ActionToken.issue(.PasswordReset, user_id, APP_KEY, now_ms, 3_600_000)
let subject: Option<i64> = ActionToken.subject(.PasswordReset, token, APP_KEY, now_ms)
if ActionToken.verify(.PasswordReset, token, user_id, APP_KEY, now_ms) {
    // permitir cambio de contraseña
}
```

Usa `.EmailVerification` para enlaces de verificación; los tokens caducan y rechazan otro propósito o secreto.

## Tokens API personales

`ApiTokens` guarda hashes BLAKE3 de tokens bearer aleatorios `lb_<64 hex>` en la tabla `api_tokens` (migración reservada `900005`):

```blood
let issued: IssuedApiToken = ApiTokens.issue(7, "cli", ["posts:read", "posts:write"], now_ms, .Some(86_400_000))?
let .Some(token) = ApiTokens.verify(plaintext, now_ms)? else { /* 401 */ }
assert token.user_id == 7
assert ApiTokens.can(token, "posts:read")      // admite "*", "posts:*", "*:read"

match ApiTokens.authorize(req, "posts:write", now_ms)? {
    .Ok(token) => { /* continuar */ },
    .Err(res) => return res,                   // 401 con WWW-Authenticate o 403
}
```

También: `authenticate(req, now_ms)`, `find(id)`, `revoke(id, now_ms)`, `revoke_all(user_id, now_ms)`, `for_user(user_id)`, `ApiToken.is_expired(token, now_ms)`.

## Respuestas HTTP resilientes

**Problem details (RFC 9457):** `Response.problem(422, "Unprocessable Content", "email is invalid")` devuelve `application/problem+json` con `type`, `title`, `status` y `detail`.

**SSE:** `sse_event(event, data)`, `sse_comment(text)` y `Response.sse(body)` (cabeceras `text/event-stream`, `Cache-Control: no-cache`, `X-Accel-Buffering: no`).

**ETag / GET condicional:** `Response.with_etag()` calcula un ETag BLAKE3; `Response.conditional(req)` responde `304` sin cuerpo si coincide `If-None-Match`.

**Compresión:** `Middleware.Compress(CompressConfig { min_bytes: 1024 })` comprime con gzip respuestas 200 compresibles si el cliente envía `Accept-Encoding: gzip`.

**Request IDs:** `Middleware.RequestId(RequestIdConfig {})` reenvía un `X-Request-Id` válido o usa `req.request_id` generado; `Application.dispatch` añade `request_id=<id>` a su línea de log.

**Mantenimiento:** `Middleware.Maintenance(MaintenanceConfig { enabled: true, retry_after_secs: 60, allow_paths: ["/health", "/status*"] })` responde `503` con `Retry-After` salvo rutas permitidas.

**Páginas de error y problem JSON:**

```blood
let pages: ErrorPages = ErrorPages.new()
    .html(404, "<h1>:status</h1><p>:message</p><code>:path</code>")
    .with_problem_details()
let app: Application<()> = Application.new().with_error_pages(pages)
```

`:status`, `:message` y `:path` se escapan en HTML. Con problem details, las peticiones JSON reciben `application/problem+json`; si no, se mantiene el sobre `{ "error", "status" }`.

## Observabilidad y salud

**Métricas:** `Metrics` es un registro en formato Prometheus:

```blood
let metrics: Metrics = Metrics.new()
metrics.inc("http_requests_total", 1)
metrics.gauge("queue_pending", 7)
metrics.observe("request_ms", 12)
let res: Response = Metrics.response(metrics)   // text/plain; version=0.0.4
```

**Panel de depuración:** `DebugPanel.render(records, queries)` / `DebugPanel.response(...)` generan tablas HTML escapadas con `RequestRecord { method, path, status, elapsed_ms, request_id }` y consultas SQL.

**Sondas de salud:** `Health.live()` devuelve `200 {"status":"ok","checks":{}}`; `Health.ready()` ejecuta `SELECT 1` y responde `200` o `503` con `checks.database` en `"ok"`/`"error"`.

## Colas avanzadas

`Queue` y `DatabaseQueue` añaden:

- **Prioridades:** `dispatch_priority(job, priority, now_ms)`; mayor prioridad primero y empates por orden de inserción (`Queue.peek_due` previsualiza el orden).
- **Backoff exponencial:** `set_backoff_exponential(true)` usa `backoff_ms * 2^(attempt-1)`; `retry_delay_ms(base, attempt, exponential)` es público.
- **Jobs únicos:** `dispatch_unique(job, key, now_ms)` devuelve `None` mientras haya un job pendiente con la misma clave; la clave se libera al terminar/fallar/limpiar.
- **Lotes:** `dispatch_batch(jobs, now_ms)` devuelve los ids.

`DatabaseQueue` guarda `priority` y `unique_key` con la migración `900007`, aplicada automáticamente por `DatabaseQueue.new`.

## Caché avanzada

Nuevos métodos de `CacheStore` (en `CacheStore.Memory` y `CacheStore.Database`):

```blood
let value: str = CacheStore.remember("settings", .Some(60_000), now_ms, load_settings)?
let created: bool = CacheStore.add("once", "1", .Some(60_000), now_ms)?
let locked: bool = CacheStore.lock_acquire("job:42", "worker-a", 30_000, now_ms)?
let released: bool = CacheStore.lock_release("job:42", "worker-a", now_ms)?
CacheStore.put_tagged("posts:1", "posts", "cached", .Some(60_000), now_ms)?
let flushed: u64 = CacheStore.flush_tag("posts", now_ms)?
```

`remember` carga con una función `() -> str`; los bloqueos tienen propietario y TTL; las etiquetas usan una clave índice para que `flush_tag` invalide todas las claves asociadas. El `Cache` puro añade `add`, `remember`, `put_tagged`, `flush_tag` y `tag_keys`.

## Constructor de consultas: CTE, subconsultas, full-text y chunks

```blood
let published: QueryBuilder = QueryBuilder.table("posts").select(["user_id"]).where_eq("published", sql.bool(true))
let rows: Vec<User> = QueryBuilder.table("users")
    .with_cte("published_authors", published)
    .where_in_subquery("id", QueryBuilder.table("published_authors").select(["user_id"]))
    .get()?
QueryBuilder.table("users").where_exists(subconsulta)
QueryBuilder.table("users").where_not_exists(subconsulta)
QueryBuilder.table("users").where_not_in_subquery("id", subconsulta)
let matches: Vec<Post> = QueryBuilder.table("posts").where_full_text(["title", "body"], "blood").get()?
let delivered: u64 = QueryBuilder.table("posts").order_by_asc("id").chunk<Post>(100, { batch => true })?
```

La búsqueda full-text usa `LIKE` en SQLite, `to_tsvector`/`plainto_tsquery` en PostgreSQL y `MATCH ... AGAINST` en MySQL. `chunk` pagina sin cargar todo y se detiene si el cuerpo devuelve `false`.

## Route model binding

```blood
let .Some(post) = RouteBinding.find(req, "post", post_repo())? else { return Response.not_found() }
let .Some(mine) = RouteBinding.find_scoped(req, "post", post_repo(), "user_id", sql.int(user_id))? else { return Response.not_found() }
```

Helpers: `RouteBinding.param`, `id_u64`, `id_i64`, `find` y `find_scoped` (excluye filas con soft delete).

## Mailables y notificaciones

```blood
let mailable: Mailable = Mailable.new("app@example.test", "ada@example.test", "Welcome")
    .view("Hello {{ name }}", Input.from_pairs([("name", "Ada")]))
let message: MailMessage = mailable.render()
mailable.send()                         // necesita { Mail }

let n: Notification = Notification.new("Welcome", "Your account is ready")
    .with_level("success")
    .with_action("/dashboard", "Open dashboard")
Notifications.send_mail(n, "app@example.test", "ada@example.test")   // necesita { Mail }
let id: i64 = Notifications.push(user_id, n, now_ms)?                 // necesita sql.Db
let unread: Vec<StoredNotification> = Notifications.for_user(user_id, true)?
assert Notifications.mark_read(id, now_ms)?
```

La tabla `notifications` usa la migración reservada `900006`; `StoredNotification.notification()` reconstruye el valor `Notification`.

## Pendiente en la hoja de ruta

SMTP, drivers Redis/S3/SQS, WebSocket broadcasting, predicados correlacionados en subconsultas y demonios de colas en segundo plano siguen pendientes; usa `Mail.Memory`/`Mail.Log`, sesiones/caché/colas SQL y `Queue.work_for`/un comando worker con `blood run` mientras tanto.
