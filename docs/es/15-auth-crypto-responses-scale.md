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

El starter cifra las sesiones de base de datos/Redis en `boot_app(settings)` con `Sessions.use_encryption(settings.app_key)` (`values_json` y `flash_json` pasan a cifrado AES-GCM `v1.`). Para conectar una capa de sesión personalizada manualmente:

```blood
provide { sql.sqlite.Open(db_path, .{}), std.sys.Random.Live, Sessions.Database } {
    Sessions.configure("laravel_session", 86_400_000, true, "Lax")?
    Sessions.use_encryption(settings.app_key)
}
```

Las filas escritas antes de activar el cifrado (o antes de rotar `APP_KEY`) se tratan como vacías tras activar/cambiar la clave, así que los usuarios inician sesiones nuevas; ejecuta `Sessions.gc` o limpia las filas antiguas para recuperarlas de inmediato.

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

Prefiere la API con estado **`ActionTokens`** para restablecimiento de contraseña y verificación de email: guarda solo un hash BLAKE3 de un token aleatorio `at_...`, lo liga a propósito/usuario/huella de credencial (hash de contraseña actual o email), invalida tokens anteriores, permite revocación y consume el token de forma atómica exactamente una vez:

```blood
let token: str = ActionTokens.issue(.PasswordReset, user_id, current_password_hash, now_ms, 3_600_000)?
// enviar /password/reset?token=$token al email del usuario
if ActionTokens.consume(.PasswordReset, token, user_id, current_password_hash, now_ms)? {
    // actualizar contraseña; los tokens viejos se revocan y el cambio de credencial invalida enlaces pendientes
}
ActionTokens.revoke(user_id, .PasswordReset, now_ms)?
```

`ActionToken` sigue disponible para tokens HMAC-SHA256 sin estado ligados a propósito, usuario, caducidad y secreto (no son de un solo uso):

```blood
let token: str = ActionToken.issue(.PasswordReset, user_id, APP_KEY, now_ms, 3_600_000)
let subject: Option<i64> = ActionToken.subject(.PasswordReset, token, APP_KEY, now_ms)
if ActionToken.verify(.PasswordReset, token, user_id, APP_KEY, now_ms) {
    // permitir cambio de contraseña
}
```

Usa `.EmailVerification` para enlaces de verificación; los tokens caducan y rechazan otro propósito o secreto.

El andamiaje de autenticación del starter usa estos tokens para restablecimiento de contraseña (`/password/forgot`, `/password/reset`) y verificación de email (`/email/verify`). El registro está deshabilitado por defecto (`ALLOW_REGISTRATION=false`; define `true` para habilitar altas) y envía un enlace de verificación; `REQUIRE_EMAIL_VERIFICATION=true` bloquea el inicio de sesión y trata cualquier sesión sin verificar existente como invitado (limpiándola en rutas protegidas) hasta que la cuenta esté verificada, y `/email/verify/resend` emite un enlace nuevo para cuentas sin verificar. La página de perfil (`/profile`, también accesible en `/account`) muestra el estado verificado/sin verificar, permite cambiar la contraseña con la contraseña actual y permite a usuarios no-admin eliminar su propia cuenta. Las cuentas admin no se pueden eliminar. Los correos de restablecimiento y verificación se envían con `Mail.try_send`, así que los fallos SMTP se registran y se informan en lugar de ignorarse silenciosamente.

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

`DatabaseQueue` guarda `priority` y `unique_key` con la migración `900007`, aplicada automáticamente por `DatabaseQueue.new` y `DatabaseQueue.open`.

### Demonios y bucles trabajadores

`WorkerConfig { sleep_ms, max_iterations, duration_ms, stop_when_empty }` controla los bucles trabajadores; con los valores por defecto (`sleep_ms = 500`, límites en `0`, `stop_when_empty = false`) el bucle corre hasta que se detiene el proceso, apto para systemd/supervisor o un comando `blood run`:

```blood
let worker: WorkerConfig = WorkerConfig { sleep_ms: 500 }
let report: WorkReport = queue.work_loop(worker)          // manejador puro almacenado: DatabaseQueue/RedisQueue/SqsQueue/Queue
let effect_report: WorkReport = queue.work_loop_with(worker, handle_job)  // manejador needs { Log, Mail, ... }
// alias: queue.daemon(worker), queue.daemon_with(worker, handle_job)
// en pruebas: WorkerConfig { sleep_ms: 0, stop_when_empty: true } o max_iterations/duration_ms
```

`Queue.work_loop`/`Queue.daemon` (memoria), `DatabaseQueue.work_loop`/`daemon`, `RedisQueue.work_loop`/`daemon` y `SqsQueue.work_loop`/`daemon` acumulan los `WorkReport` de cada tick con `WorkReport.merge`; las variantes `*_with` aceptan una función nombrada o closure en línea que puede usar servicios (`Log`, `Mail`, `sql.Db`, ...) aportados por quien llama. `std.sys.Clock` impulsa `worker_now_ms()`/`worker_sleep_ms()`; en producción usa un bucle por proceso y deja que el supervisor gestione el reinicio.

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
// Predicados correlacionados columna-columna dentro de la subconsulta:
QueryBuilder.table("users").where_exists(
    QueryBuilder.table("posts")
        .where_column_eq("posts.user_id", "users.id")
        .where_eq("published", sql.bool(true)),
)
QueryBuilder.table("users").where_exists(
    QueryBuilder.table("posts").where_column_gt("posts.views", "users.min_views"),
)
let in_sub: Vec<User> = QueryBuilder.table("users")
    .where_in_subquery(
        "id",
        QueryBuilder.table("posts")
            .select(["posts.user_id"])
            .where_column_eq("posts.user_id", "users.id"),
    )
    .get()?
// También: where_column, where_column_ne/gt/gte/lt/lte, or_where_column_eq/ne,
// y los equivalentes en WhereBuilder dentro de where_any/where_all.
let matches: Vec<Post> = QueryBuilder.table("posts").where_full_text(["title", "body"], "blood").get()?
let delivered: u64 = QueryBuilder.table("posts").order_by_asc("id").chunk<Post>(100, { batch => true })?
```

La búsqueda full-text usa `LIKE` en SQLite, `to_tsvector`/`plainto_tsquery` en PostgreSQL y `MATCH ... AGAINST` en MySQL. `chunk` pagina sin cargar todo y se detiene si el cuerpo devuelve `false`. Los predicados correlacionados comparan dos columnas citando cada segmento (`"posts"."user_id" = "users"."id"`); `bsqlite` 0.0.30 ejecuta correlaciones de igualdad en `EXISTS`/`IN`, mientras que las comparaciones correlacionadas con `<`/`>`/`<=`/`>=` se compilan para todos los dialectos y se ejecutan en PostgreSQL/MySQL (limitación conocida de `bsqlite`).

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

## Transporte SMTP real

`SmtpConfig` configura host, puerto, credenciales, remitente y cifrado (`None`, `StartTls` o `Tls` implícito), y `Mail.Smtp` es la capa de correo que habla SMTP de verdad:

```blood
let smtp: SmtpConfig = SmtpConfig.from_config(config)
    .with_credentials("user", "secret")
    .with_encryption(.StartTls)
    .with_from("app@example.test")

provide {
    std.sys.Host,
    crypto.Unaudited,
    tls.Unaudited,
    Log.File("storage/logs/laravel.log"),
    Mail.Smtp(smtp),
} {
    // Mail.send(MailMessage.new(...)) entrega por SMTP
    let outcome: Result<(), SmtpError> = Mail.try_send(message)
}
```

`Smtp.send(config, message)` realiza la conversación completa: saludo `220`, `EHLO`, `STARTTLS` o TLS implícito, `AUTH PLAIN`/`LOGIN`, `MAIL FROM`, un `RCPT TO` por destino de To/Cc/Bcc, `DATA` con dot-stuffing y `QUIT`; los fallos se devuelven como `SmtpError`. `Mail.send` sigue siendo infalible por compatibilidad (ignora el fallo); usa `Mail.try_send` para propagarlo. `Mail.Configured(SmtpConfig, mailer)` elige `Log.info` para `MAIL_MAILER=log` y SMTP en caso contrario; el starter lo usa (`log` por defecto en `local`/`testing`, `smtp` fuera de ahí y `log` se rechaza en producción). Funciones puras para pruebas: `smtp_envelope`, `smtp_data`, `smtp_parse_reply`, `smtp_parse_capabilities`, `smtp_auth_plain`, `smtp_auth_login_step` y `smtp_address`.

## Drivers Redis, S3 y SQS

**Redis:** `RedisConfig` (host/puerto/usuario/contraseña/base/TLS) y `Redis.command(config, args)` implementan RESP2 sobre TCP o TLS con `AUTH` y `SELECT`; `redis_encode_command`/`redis_decode_reply` codifican y decodifican respuestas (simples, errores, enteros, bulk y arrays) sin red.

```blood
let redis: RedisConfig = RedisConfig.from_config(config).with_password("default", "secret")
provide { std.sys.Host, crypto.Unaudited, tls.Unaudited, CacheStore.Redis(redis.clone()), Sessions.Redis(redis.clone()) } { ... }
let queue: RedisQueue<Job> = RedisQueue.open(redis, "jobs")
// despacha trabajos y luego drena con un manejador con efectos:
let _: WorkReport = queue.work_with(now_ms, handle_job)?
```

`CacheStore.Redis` guarda las claves de caché bajo el prefijo `laravel:cache:` con `SET`/`GET`/`DEL`/`INCRBY`; `flush`/`len` solo afectan ese prefijo y conserva los métodos avanzados (`remember`, bloqueos, etiquetas) del servicio. `Sessions.Redis` guarda sesiones en `laravel_session:<id>` con TTL y cifrado opcional. `RedisQueue<J>` persiste sobres JSON en listas `<prefijo>:jobs`/`:failed` y ofrece `dispatch`, `later`, `dispatch_priority`, `dispatch_unique`, `work`, `pending`, `failed`, `retry_failed` y `clear`.

**S3:** `S3Config` + `S3Disk.new(config)` implementan almacenamiento de objetos compatible con S3. Las operaciones `put`/`put_text`, `get`/`get_text`, `exists`, `delete`, `public_url` y `presigned_get` usan `HttpTransport` (`Fake` en pruebas, `Live` en producción) con firma AWS SigV4 (`aws_sign_v4`, `aws_presign_v4`, `aws_uri_encode`, `aws_canonical_query`, `aws_dates`):

```blood
let disk: S3Disk = S3Disk.new(S3Config.from_config(config))
provide { std.sys.Host, crypto.Unaudited, tls.Unaudited, http.Client.Host, HttpTransport.Live } {
    disk.put_text("invoices/1.txt", "ok")?
    let body: Option<str> = disk.get_text("invoices/1.txt")?
    let link: Option<str> = disk.presigned_get("invoices/1.txt", 600, now_secs)
}
```

**SQS:** `SqsConfig` y `Sqs.send`, `Sqs.receive`, `Sqs.delete`, `Sqs.change_visibility`, `Sqs.approximate_count` y `Sqs.purge` hablan el protocolo JSON de SQS (`X-Amz-Target: AmazonSQS.*`) firmado con SigV4 sobre `HttpTransport`. `SqsQueue<J>` envuelve el manejador de trabajos con reintentos/backoff y borra o reprograma mensajes; cada cuerpo es un `SqsEnvelope` con `job_json` y `attempts`.

## WebSocket broadcasting

`Broadcast` (`Broadcast.Memory` por defecto) mantiene suscripciones por canal y una cola de mensajes por conexión; `BroadcastHub` es la versión pura para pruebas unitarias:

```blood
provide { Broadcast.Memory } {
    Broadcast.subscribe("chat", "conn-1")
    Broadcast.publish("chat", "message", "hola")
    let messages: Vec<BroadcastMessage> = Broadcast.drain("conn-1")
    let frame: Vec<u8> = WebSocket.broadcast_frame(messages[0])
    // el cliente puede enviar {"action":"subscribe","channel":"chat"}
    Broadcast.handle_client("conn-1", client_text)
}
```

`WebSocket` valida peticiones de upgrade (`is_upgrade`, `handshake_response` con `101` y `Sec-WebSocket-Accept`, `upgrade_response` con `426`/`400`), codifica frames RFC 6455 (`text_frame`, `client_text_frame`, `binary_frame`, `ping_frame`, `pong_frame`, `close_frame`, `encode_frame`, `encode_client_frame`) y decodifica frames (`decode_frame` -> `WebSocketDecode`). `Broadcast.handle_client` entiende comandos JSON `subscribe`, `unsubscribe` y `publish`. El hub no abre sockets: úsalo desde una ruta `http.Exchange`/`StreamApp` que haga el upgrade y bombee `Broadcast.drain` como frames; `WebSocket.broadcast_frames` concatena varios frames listos para escribir.

### Servidor externo tipo Reverb / Pusher

Si se requiere escalar conexiones WebSocket fuera del proceso de la app, configura `BroadcastConfig` y usa la capa `Broadcast.Reverb` (compatible con Laravel Reverb y el protocolo Pusher):

```blood
let broadcast_config: BroadcastConfig = BroadcastConfig.from_config(config)
    .with_endpoint("reverb.example.test", 443, "https")
// con BROADCAST_CONNECTION=reverb y REVERB_APP_ID/KEY/SECRET/HOST/PORT/SCHEME en .env:
provide {
    std.sys.Host,
    crypto.Unaudited,
    tls.Unaudited,
    http.Client.Host,
    HttpTransport.Live,
    Broadcast.Reverb(broadcast_config),
} {
    Broadcast.publish("chat", "message", "hola")
    // o para propagar el error: Broadcast.try_publish(...) -> Result<(), BroadcastError>
}
let browser_ws: str = BroadcastConfig.websocket_url(broadcast_config) // ws(s)://.../app/<key>?protocol=7...
let auth: BroadcastAuth = Reverb.channel_auth(broadcast_config, socket_id, "private-chat")
let presence: BroadcastAuth = Reverb.presence_auth(
    broadcast_config,
    socket_id,
    "presence-room",
    Reverb.presence_channel_data("42", "{\"name\":\"Ada\"}"),
) // expón auth/channel_data desde /broadcasting/auth
```

`Reverb.publish_request`/`publish_request_many` construyen la petición `POST /apps/<app_id>/events` firmada (`auth_key`, `auth_timestamp`, `auth_version=1.0`, `body_md5`, `auth_signature`), y `Reverb.publish_at` permite un timestamp determinista en pruebas con `HttpTransport.Fake`. `BroadcastConfig.from_config` lee `BROADCAST_CONNECTION`, `REVERB_*` (y admite `PUSHER_*` como alias), `BROADCAST_PATH_PREFIX` y `BROADCAST_TIMEOUT_MS`; `BroadcastConfig.events_url`/`base_url`/`websocket_url` generan las URLs. `Broadcast.Reverb` no mantiene suscripciones locales: las conexiones, canales y autorizaciones viven en el servidor externo. Copia su configuración en estado inmutable propio, de modo que conectarlo junto a `HttpTransport.Live` y `app.Http`/`app.AppActions` pasa las comprobaciones de acceso a workers de `blood build --release` en apps HTTP (el pool de workers del starter puede publicar desde manejadores de forma segura).

## Límites conocidos

Los bucles `work_loop`/`daemon` no incluyen un supervisor de procesos: ejecútalos bajo systemd/supervisor o un comando `blood run`. El hub local no abre sockets por sí solo (necesita una ruta `http.Exchange`/`StreamApp` con upgrade) y en SQLite/bsqlite 0.0.30 las correlaciones con `<`/`>` en subconsultas requieren PostgreSQL/MySQL para ejecutarse en vivo.
