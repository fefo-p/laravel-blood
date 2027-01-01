# 10 — Servicios, caché, colas, correo, eventos y registro

Este capítulo cubre los servicios auxiliares disponibles para controladores y helpers.

## CacheStore

El servicio `laravel.CacheStore` almacena valores de tipo cadena con un TTL opcional. El tiempo siempre es explícito (`now_ms`) para que las pruebas sean deterministas.

```blood
let now: u64 = now_ms()   // milisegundos Unix epoch del reloj de pared

laravel.CacheStore.put("stats:projects", "12", .Some(15_000), now)?  // 15s TTL
laravel.CacheStore.forever("site:tagline", "Plan work. Ship with clarity.")?
let cached: Option<str> = laravel.CacheStore.get("stats:projects", now)?
let exists: bool = laravel.CacheStore.has("stats:projects", now)?
let hits: i64 = laravel.CacheStore.increment("api:requests", 1, now)?
let removed: bool = laravel.CacheStore.forget("stats:projects")?
laravel.CacheStore.flush()?
let size: u64 = laravel.CacheStore.len()?
let expired: u64 = laravel.CacheStore.gc(now)?
```

- En producción se usa `CacheStore.Database` (tabla `cache_entries`, migración 900002 aplicada automáticamente al arrancar) o `CacheStore.Redis(RedisConfig)` (Capítulo 15); las pruebas usan `CacheStore.Memory`.
- Todas las operaciones declaran `fails { sql.Error }`; las personas que llaman usan `?` o manejan los errores.
- Cachea JSON o cadenas simples; decodifica con `std.json.decode<T>(text)` dentro de `try`/`catch` cuando la forma en caché pueda cambiar (consulta `dashboard_stats` en Helix).
- Invalida las claves cuando las escrituras cambien el valor calculado. No cachees secretos por usuario salvo que la clave incluya el id del usuario.
- Las capas `.Memory` se comparten mediante `Shared<Mutex<...>>` dentro de un mismo ámbito `provide` y se reinician por cada prueba o proceso.

## Colas y DatabaseQueue

`laravel.Queue<J>` es una cola FIFO en memoria con despacho diferido, reintentos e inspección de trabajos fallidos. `laravel.DatabaseQueue<J>` persiste los trabajos como filas JSON en `queue_jobs` (migración 900003, aplicada automáticamente por `DatabaseQueue.new` y `DatabaseQueue.open`). Usa `DatabaseQueue` en producción, o `RedisQueue`/`SqsQueue` (Capítulo 15) cuando quieras Redis o SQS.

```blood
@derive(std.Json, Eq, Show)
pub struct TaskNotification {
    pub task_id: u64,
    pub project_id: u64,
    pub title: str,
}

fn handle_notification(job: TaskNotification, _attempt: u64) -> laravel.JobResult needs { laravel.Log } {
    laravel.Log.info("notify task ${job.task_id}: ${job.title}")
    .Done
}

pub fn enqueue(task: TaskNotification, now_ms: u64) -> () needs { sql.Db } fails { sql.Error } {
    let queue: laravel.DatabaseQueue<TaskNotification> = laravel.DatabaseQueue.open()?
    queue.set_max_attempts(3)
    queue.set_backoff_ms(1_000)
    let _id: i64 = queue.dispatch(task, now_ms)?
}

pub fn drain(now_ms: u64) -> laravel.WorkReport needs { sql.Db, laravel.Log } fails { sql.Error } {
    let queue: laravel.DatabaseQueue<TaskNotification> = laravel.DatabaseQueue.open()?
    queue.work_with(now_ms, handle_notification)?
}
```

- Firma del manejador: `(J, u64) -> JobResult` (o un `fn(J, u64) -> JobResult` simple), donde el intento comienza en 1. Devuelve `.Done`, `.Retry(reason)` (se reintenta hasta `max_attempts`, esperando `backoff_ms * attempt` ms) o `.Fail(reason)`.
- Manejadores con efectos: un `fn` almacenado no puede usar servicios ambientales, así que `new(handler)` solo almacena manejadores puros. Usa `open()` (sin manejador almacenado, aplica migraciones) con `work_with(now_ms, handler)` cuando el manejador necesite `Log`, `Mail`, `sql.Db`, etc. El callback se pasa en el sitio de llamada, por lo que sus efectos pertenecen a los `needs` de quien llama (ver `drain`). Las closures en línea también funcionan: `queue.work_with(now_ms, { job, attempt => ... })`.
- `dispatch(job, now_ms)` se ejecuta de inmediato (disponible ahora); `later(job, delay_ms, now_ms)` programa la ejecución; `pending()`, `failed_count()`, `failed()`, `retry_failed(now_ms)`, `work(now_ms)`, `clear()`.
- `WorkReport { processed, succeeded, released, failed }`.
- La `Queue` en memoria tiene la misma semántica de manejador y reintentos, además de `work_until_empty(q, now)` y `work_for(q, start, duration, tick)` para tiempo simulado y sus variantes `_with` (`work_until_empty_with`, `work_for_with`) para manejadores con efectos; las pruebas cubren ambos drivers.
- Una petición o acción de controlador debería encolar trabajo y dejar que un proceso trabajador lo drene. Usa `queue.work(now_ms)`/`work_with(now_ms, handler)` en bucle o los bucles `Queue.work_loop`/`DatabaseQueue.work_loop`/`RedisQueue.work_loop`/`SqsQueue.work_loop` con `WorkerConfig` (o sus variantes `work_loop_with(config, handler)` para manejadores con efectos) (Capítulo 15); ejecútalos como proceso supervisado por systemd/supervisor o `blood run`.

Los cuatro drivers (`Queue`, `DatabaseQueue`, `RedisQueue`, `SqsQueue`) exponen las mismas APIs `open()` + `work_with(now, handler)` y `work_loop_with(config, handler)`/`daemon_with(config, handler)`.

## Correo

`laravel.Mail` es un servicio:

```blood
pub fn notify_task(task: Task, recipient: str) -> () needs { laravel.Mail } {
    let subject: str = "New task: ${task.title}"
    let body: str = "Task #${task.id} was added to project #${task.project_id}."
    laravel.Mail.send(
        laravel.MailMessage.new("noreply@example.com", recipient, subject).text(body)
    )
}
```

`MailMessage` admite `.text(body)`, `.html(body)` (ambos generan `multipart/alternative`), `.cc`, `.bcc`, `.reply_to` y overrides opcionales de cabeceras `.with_date` / `.with_message_id`. `render()` genera una cabecera `Date` UTC RFC 5322 y un `Message-ID` único `<random@from-domain>` cuando no se proporcionan. Los valores de las cabeceras se sanean contra inyección por CR/LF. `send`, `len`, `is_empty`, `messages`, `last` y `clear` son operaciones del servicio.

Capas: `Mail.Memory` mantiene una bandeja de salida en memoria para las pruebas (`Mail.len()`, `Mail.last()`, `Mail.messages()`); `Mail.Log` renderiza cada mensaje mediante `Log.info` y no mantiene bandeja de salida; `Mail.Smtp(SmtpConfig)` entrega por SMTP real con TLS/STARTTLS y autenticación; y `Mail.Configured(SmtpConfig, mailer)` elige entre `log` y `smtp` en tiempo de ejecución. El starter cablea `Mail.Configured` desde `MAIL_MAILER`: `log` es el valor por defecto en `local`/`testing` (se renderiza en `storage/logs/laravel.log` para ver enlaces de restablecimiento y verificación sin servidor SMTP), `smtp` es el valor por defecto fuera de ahí y producción rechaza `MAIL_MAILER=log`. Usa `Mail.try_send` para propagar `SmtpError` (Capítulo 15).

## Notificaciones

Las notificaciones se envían a uno o más canales, configurados globalmente mediante
`NOTIFICATION_CHANNELS` (separados por comas; por defecto `mail,database`) o por notificación con
`Notification.via([...])`. Los canales integrados son `mail` (alias `email`), `database` (alias
`db`), `sms`, `broadcast` y `log`; los alias se normalizan y los duplicados se eliminan.

```blood
let cfg: laravel.NotificationConfig = laravel.NotificationConfig.from_config(config)
let recipient: laravel.NotificationRecipient = laravel.NotificationRecipient.new(user_id)
    .with_email("ada@example.test")
    .with_phone("+5491100000000")
    .with_broadcast_channel("users.$user_id")
let n: laravel.Notification = laravel.Notification.new("Invoice", "Payment received")
    .via(["email", "db", "sms"])   // omite .via para usar NOTIFICATION_CHANNELS
let report: laravel.NotificationReport = laravel.Notifications.send(n, recipient, cfg, now_ms)?
```

`Notifications.send` requiere `Mail`, `Sms`, `Broadcast`, `Log` y `sql.Db`. Cada intento de canal
queda en `NotificationReport` (`delivered_channels()`, `failed_channels()`, `all_delivered()`,
`database_id`); la falta de datos de destino (email/teléfono/canal de broadcast) o un canal no
soportado se informa como no entregado sin abortar los demás canales. El canal de base de datos
guarda las mismas filas de la bandeja `notifications` que `Notifications.push`; `sms` usa las capas
del servicio `Sms` (`Sms.Memory`, `Sms.Log`, `Sms.Null` o una capa propia para un proveedor real);
`broadcast` publica un evento `"notification"` con el JSON de la notificación; `log` escribe la
notificación en su nivel PSR-3 mapeado mediante `Log.write` (`warning`/`warn` -> `warning`,
`error` -> `error`, `info`/`success` -> `info`, por lo que `success` sigue sujeto a `LOG_LEVEL`).
Los helpers por canal siguen disponibles:
`Notifications.send_mail(n, from, to)`, `Notification.to_mail(...)`, `Notification.to_sms(...)` y
`Notifications.push(...)`.

## Eventos

`laravel.EventDispatcher` es un bus de eventos síncrono y puro. Los oyentes son punteros a función `fn(event: str, payload: str) -> str` que transforman el payload en el orden de registro:

```blood
fn add_prefix(event: str, payload: str) -> str {
    let out: str = ""
    out.push(event)
    out.push(": ")
    out.push(payload)
    out
}

fn add_check_mark(_event: str, payload: str) -> str {
    let out: str = ""
    out.push(payload)
    out.push(" ✓")
    out
}

pub fn record_activity(event: str, payload: str) -> str needs { laravel.Log } {
    let dispatcher: laravel.EventDispatcher = laravel.EventDispatcher.new()
    dispatcher.listen(event.clone(), add_prefix)
    dispatcher.listen(event.clone(), add_check_mark)
    let line: str = dispatcher.dispatch(event, payload)
    laravel.Log.info(line)
    line
}
```

Están disponibles `forget(event)`, `has_listeners`, `listener_count`, `event_names` y `clear`. Como las listas de oyentes con punteros a función no se pueden almacenar en un servicio `Shared<Mutex<...>>` en Blood 0.0.30, construye un `EventDispatcher` donde se use (o mantenlo como un valor puro que se pasa a través de los helpers).

## Registro (logging)

Los despliegues escriben las líneas de peticiones y errores en `storage/logs/laravel.log` (y en stderr), así que da al usuario del servicio un directorio `storage/logs/` escribible y envíalo al journal de systemd o a un rotador de logs; consulta [Capítulo 13 — Despliegue](13-deploy.md).

Operaciones del servicio `laravel.Log`: `write(level, message)`, `debug`, `info`, `notice`, `warn`/`warning`, `error`, `critical`, `alert`, `emergency`, `min_level()`, `set_min_level(level)`, `configure(level)`, `entries()`, `clear()`. Los niveles siguen el orden de Laravel/PSR-3 (`debug < info < notice < warning < error < critical < alert < emergency`; `warn` se acepta como alias de `warning`). Las entradas por debajo del nivel mínimo se descartan antes de llegar a cualquier capa. El mínimo por defecto es `info` y se lee de `LOG_LEVEL` en `.env` (si falta o es inválido vuelve a `info`); la app de inicio llama a `Log.set_min_level(settings.log_level)` al arrancar.

- `Log.Stdio` (predeterminado; requiere `std.sys.Stdio`) escribe `[level] message` en stderr.
- `Log.Json` (requiere `std.sys.Stdio`) escribe `{"level":...,"message":...}` como una línea JSON por registro en stderr.
- `Log.File(path)` (requiere `std.sys.Fs` y `std.sys.Stdio`) añade las mismas líneas JSON a `path`, creando los directorios padre y el archivo cuando sea necesario, y refleja cada línea en stderr. La app de inicio en producción usa `Log.File("storage/logs/laravel.log")`, por lo que las líneas de petición también aparecen en `storage/logs/laravel.log` (`storage/logs/` estaba vacío antes porque `Log.Json` solo escribía en stderr).
- `Log.Memory` registra valores `LogRecord` para las pruebas (`Log.entries()`, `Log.clear()`).
- `Log.Null` descarta todo.

`Application.dispatch` registra una línea de petición `info` por cada petición (`GET / -> 200 (1ms)`) y registra los errores 5xx del manejador mediante `Log.error`. Usa `Log.info`/`warn`/`error` en los controladores para registrar eventos de dominio.

La consola de la aplicación (`laravel-blood migrate`, `migrate:status`, `migrate:rollback`, `route:list`, `config:validate` y `make:*`) también proporciona `Log.File("storage/logs/laravel.log")` y aplica `LOG_LEVEL` desde `.env`. Todas las rutas de error de la consola (carga/validación de configuración, errores de tabla de rutas, comandos desconocidos, fallos de generadores y fallos de conexión SQL o migración con contexto de `connection`, `host`, `port` y `database`) se escriben mediante `Log.error` además de en stderr, para que los fallos nunca aparezcan solo como una línea cruda `blood failure: sql.Error`.

## Ejemplo con enlace a servicios: panel en caché

```blood
@derive(Copy, std.Json, Eq, Show)
pub struct DashboardStats {
    pub projects: u64,
    pub tasks: u64,
    pub done: u64,
}

pub fn dashboard_stats(now_ms: u64) -> DashboardStats needs { sql.Db, laravel.CacheStore } fails { sql.Error } {
    if laravel.CacheStore.get("stats:dashboard", now_ms) is .Some(text) {
        let cached: Option<DashboardStats> = try {
            .Some(std.json.decode<DashboardStats>(text)?)
        } catch {
            std.json.Bad { .. } => .None,
        }
        if cached is .Some(stats) {
            return stats
        }
    }
    let projects: u64 = laravel.QueryBuilder.table("projects").count()?.to_u64()
    let tasks: u64 = laravel.QueryBuilder.table("tasks").count()?.to_u64()
    let done: u64 = laravel.QueryBuilder.table("tasks").where_eq("status", sql.text("done")).count()?.to_u64()
    let stats: DashboardStats = DashboardStats { projects, tasks, done }
    laravel.CacheStore.put("stats:dashboard", std.json.encode(stats), .Some(15_000), now_ms)?
    stats
}

pub fn invalidate_dashboard() -> () needs { laravel.CacheStore } fails { sql.Error } {
    let _ = laravel.CacheStore.forget("stats:dashboard")?
}
```

Pasos para añadir una página o API en caché:
1. Crea una estructura de estadísticas que derive `std.Json` (además de `Copy` si todos los campos son copiables y el linter lo pide).
2. Implementa un helper con `needs { sql.Db, laravel.CacheStore }` que lea la caché, decodifique de forma defensiva, recalcule con `QueryBuilder` y almacene con un TTL.
3. Llama a `invalidate` en las mutaciones de proyectos y tareas.
4. Añade el servicio o servicios a los `needs` del controlador, a los `needs` de `AppActions` y a cada bloque `provide` (producción y pruebas).
5. Prueba los aciertos y fallos de caché y la invalidación comprobando las salidas antes y después de las escrituras.

El starter también incluye páginas de demostración interactivas que ejercitan estos servicios de extremo a extremo y muestran su configuración efectiva: [correo](/docs/es/demo/mail), [evento encolado](/docs/es/demo/event), [correo encolado](/docs/es/demo/queued-mail) y [notificación encolada](/docs/es/demo/notification); consulta el [Capítulo 17](17-demo-playground.md).

Siguiente: [Capítulo 11 — Pruebas](11-testing.md).
