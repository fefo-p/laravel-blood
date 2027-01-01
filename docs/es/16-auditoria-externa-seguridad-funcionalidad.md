# 16 — Auditoría externa: brechas frente a Laravel, Rust y Go, y guía de verificación

Documento de trabajo relevado sobre **Laravel Bloodline 0.31.9** (toolchain Blood 0.0.27). La sección 6 registra las correcciones aplicadas en 0.32.0.
Fecha de relevamiento: 2026-12-30.
Aplicación de prueba: `/Users/fefo/Developer/Sites/testing` (copia descartable en `/tmp` o en el directorio temporal del laboratorio).

> **Advertencia metodológica.** Ningún framework es "100 % seguro" de forma demostrable. Las pruebas externas producen **evidencia** y permiten exigir un **gate de aceptación**; no reemplazan una auditoría criptográfica, una revisión de código ni una prueba de penetración profesional. Blood sigue en pre-alpha y su criptografía/TLS están **sin auditar**, por lo que el uso con datos reales requiere aceptación explícita de riesgo o una capa auditada.

---

## 1. Resumen ejecutivo de lo verificado

En una copia descartable de `testing` se ejecutaron:

| Verificación | Resultado observado |
| --- | --- |
| `blood check` | `ok: check` |
| `blood test` | `ok listed=0 picked=5 executed=5 passed=5 failed=0 skipped=0 refused=0` |
| `blood lint` | Exit code `0`, pero emite avisos `advice lint` (`unmarked_copy`, `unused_fails`) porque el `blood-lint.json` generado no incluye todos los tipos `affine` del repo |
| `blood build laravel.main -o /tmp/audit-app` | Genera un binario único de ~7,5 MB |
| Rutas del starter en `APP_ENV=testing` | `/` 200, `/health` 200, `/api/health` 200, `/assets/app.css` 200, `/docs` 302, `/docs/README.md` 200, `/docs/es/README.md` 200, `/missing` 404, `POST /api/health` 405, `OPTIONS /api/health` 204 |
| Headers de seguridad | `CSP` con hashes de scripts inline, `HSTS`, `nosniff`, `X-Frame-Options: DENY`, `Referrer-Policy`, `Permissions-Policy`, `Cache-Control: no-store` en HTML |
| Cookies | `HttpOnly`, `SameSite=Lax`, `Max-Age=86400`; en producción/HTTPS también `Secure`; IDs aleatorios base64url de 43 caracteres |
| Traversal en `/docs` | Payloads `../`, `..%2f`, `%2e%2e%2f`, `%00`, `.env.md`, mayúsculas y doble encoding devuelven 400/404 sin filtrar `APP_KEY` |
| CSRF en ruta de laboratorio | Sin token: 419; con token y cookie de sesión: 201; token alterado: 419 |
| Validación | Inválida: 422 con `message` y `errors`; válida: 201 |
| Rotación de sesión al login | La cookie vieja deja de autenticar (`user:0`); la nueva devuelve `user:7` |
| Throttle en ruta de laboratorio | 3 respuestas 200 y la 4.ª 429 con `Retry-After: 60`, `X-RateLimit-Limit: 3`, `X-RateLimit-Remaining: 0` |
| `APP_KEY` débil en producción | Clave vacía, placeholder, corta, repetitiva, base64 inválida o de baja entropía: el binario sale con código 1 y `laravel.ConfigError` |
| SQLite | `database/database.db`, `-wal` y `-shm` con permisos `0600` |
| `/docs` en producción | 404 y sin enlace en la home |
| CORS | Allowlist vacía no devuelve `Access-Control-Allow-Origin`; con `https://spa.test` devuelve origen exacto, `Vary: Origin` y `Access-Control-Allow-Credentials: true`; orígenes no listados quedan sin cabeceras CORS |

Hallazgos concretos que requieren corrección antes de usar el framework con datos reales:

1. **`SignedUrl` no firma la query string.** Firma solo `path + expires`; cambiar `?file=report-one` por `?file=secret` manteniendo `expires` y `signature` sigue validando (confirmado en el laboratorio: `signed-ok:secret`). Está documentado como intencional en el código, pero es una trampa de seguridad grave si la URL firmada autoriza un recurso cuyo identificador viaja en query.
2. **Throttle sin identidad de cliente en el starter.** `skeleton/app/Http/Kernel.blood` usa `Request.from_http(raw)` y `Request.from_http_with_peer` nunca se llama; `peer_addr` queda vacío. En una ruta con `Middleware.Throttle` sin cookie, todas las peticiones reales se agrupan en la clave `"anonymous"`: un cliente agota la cuota de todos. Además el starter no monta `Throttle` en ninguna ruta (ni login ni API).
3. **Mail en producción no está cableado a SMTP.** `skeleton/public/index.blood` provee siempre `laravel.Mail.Log`; `MAIL_*` no se usa en el starter. Los correos (incluidos posibles tokens de reset) se escriben completos en `storage/logs/laravel.log` y stderr, y el log se creó con permisos `0644`.
4. **Clientes salientes en modo Fake.** El starter no provee `HttpTransport.Live`, `http.Client.Host`, `S3Disk`, `SqsQueue`, `RedisQueue`, `Broadcast.Reverb` ni `Storage`; las llamadas salientes usan el default `HttpTransport.Fake` (200 vacío) salvo que el desarrollador las cablee a mano.
5. **MySQL no es apto para producción tal como está.** TCP plano sin TLS, solo `mysql_native_password`, sin sentencias preparadas del servidor (los valores se escapan e interpolan en `mysql_bind`), sin pooling (una conexión por worker/proceso) y con límite de paquetes de 16 MiB. Hay que aislar la red o terminar TLS en un proxy confiable y auditar el escape/inyección con payloads reales.
6. **Errores de worker opacos.** Un hijo de request que falla antes de responder JSON devuelve `500 Worker response was not valid JSON` sin correlación ni detalle en logs. En la app `testing` con `APP_ENV=production` y `DB_CONNECTION=mysql` sin MySQL disponible, Herd pasó de ese 500 opaco a `blood failure: sql.Error` al reiniciar. Es fail-closed, pero dificulta el diagnóstico.
7. **Configuración de producción incompleta.** Solo `APP_KEY` se valida al arranque; `SESSION_SECURE=false` se acepta en producción, `SameSite="Lax"` está fijo en `boot_app`, y el starter usa `Config.load` en lugar de `Config.load_cascade`, por lo que `.env.production` no se aplica aunque la función exista.
8. **Primitivas de auth, no flujo completo.** No hay registro/login/logout/reset/verificación cableados, ni middleware `auth`/`guest`/`can`; `login_remember` solo guarda un flag en sesión; `ActionToken` de reset/verificación es HMAC stateless, **reutilizable** hasta expirar y no queda ligado al hash de contraseña ni revocado al usarlo; solo PBKDF2 (sin Argon2id/bcrypt) y sin rotación de claves.
9. **`/health` es liveness, no readiness.** `HealthController.health()` responde siempre `{"status":"ok"}`; `laravel.Health.ready()` (que sí hace `SELECT 1` y devuelve 503) existe pero el starter no lo usa.
10. **Paridad funcional incompleta** frente a Laravel PHP, Rust y Go (detalle en la sección 2).

---

## 2. Qué falta respecto de Laravel PHP, Rust y Go

### 2.1 Matriz comparativa por área

| Área | Laravel Bloodline 0.31.9 | Laravel (PHP) | Rust (Axum/Loco/Actix + ecosistema) | Go (net/http, Gin/Echo/Fiber + ecosistema) |
| --- | --- | --- | --- | --- |
| Servidor HTTP | `pkg/http` + worker pool por request; HTTP plano, sin TLS/HTTP2/3 propio; sin streaming real | PHP-FPM/Octane/RoadRunner; TLS en proxy | `hyper`/`axum`/`actix-web`: HTTP/1.1, HTTP/2, TLS con `rustls`, timeouts, graceful shutdown, tower layers | `net/http`: TLS, HTTP/2, timeouts, graceful shutdown, `http.Server` maduro |
| Routing | Router propio con params, wildcards, grupos, recursos, redirects; sin constraints regex ni route:list | Router completo con constraints, bindings implícitos, resources, cache de rutas | `axum` extractors/typed state, `tower` middleware, `matchit`; Loco con rutas estilo Rails/Laravel | `chi`/Gin/Echo con params, grupos, middleware; `http.ServeMux` 1.22+ con patrones |
| Middleware | CORS, CSRF, security headers, throttle, compress, ETag, request-id, maintenance, hooks | Pipeline completo + auth/guest/can/verified/signed/throttle/bindings/trust proxies | `tower`/`tower-http`: CORS, compression, limits, timeout, tracing, auth; extractores | Cadenas de middleware maduras (Gin/Echo/Chi), `http.Handler` estándar |
| Validación | Reglas pipe (required, email, min/max, in, confirmed, etc.) + reglas custom; sin unique/exists, arrays anidados, archivos, fechas, regex, condicionales | Validación muy completa (DB rules, arrays, archivos, fechas, regex, condicionales, Form Requests) | `validator`/`garde`, extractores tipados, `serde` + validación; en Loco validators | `go-playground/validator`, binding de Gin/Echo; validación manual con `encoding/json` |
| Vistas | Motor mínimo con `{{ }}` escapado, `#if/#unless`, partials, sections; sin loops/componentes/slots/caché; triples llaves crudas | Blade con componentes, slots, directivas, layouts, caché, stacks | `askama`/`maud`/`tera`/`leptos` con tipado, autoescape, componentes; Loco templates | `html/template` con autoescape contextual, `templ`, Jet, Pongo2 |
| Autenticación | Helpers `Auth`, PBKDF2, `ApiTokens`, `ActionToken`; sin flujos completos ni middleware | Breeze/Fortify/Jetstream, guards, remember-me real, reset/verificación, 2FA, passkeys, Socialite | `argon2`/`bcrypt` auditados, `jsonwebtoken`, `oauth2`, extractores; Loco auth incluido | `golang.org/x/crypto/bcrypt/argon2`, JWT/OAuth2, sesiones/middleware maduros |
| Autorización | `Gate` con funciones por habilidad y string de recurso; sin policies/modelos/roles/equipos | Policies, Gates, roles/permisos, multi-guard, teams (Jetstream), multi-tenancy | `casbin`, extractores/policies propias; Loco policies | `casbin`, middleware de roles/permisos, autorización por handler |
| Sesiones/CSRF | Sesiones en SQL/Redis (starter solo SQL), AES-GCM en payload, CSRF HMAC por sesión, cookies `HttpOnly`/`SameSite=Lax`/`Secure` opcional | Drivers file/cookie/database/redis/dynamodb, remember token, SameSite configurable, CSRF con rotación y máscaras, cifrado de cookies | `tower-sessions`, `axum-sessions`, cookies `private`/`signed` (cookies crate), CSRF crates | `gorilla/sessions`, `scs`, cookies firmadas/cifradas, CSRF (`gorilla/csrf`, `nosurf`) |
| Criptografía | AES-256-GCM y PBKDF2 sobre `std.crypto` **sin auditar**; sin rotación de claves/Key IDs | OpenSSL/libsodium auditados vía PHP; bcrypt/argon2 | `rustls`/`ring`/`RustCrypto`, `argon2`, `age`, `ring` ampliamente auditados y usados | `crypto/*` de stdlib, `x/crypto`, TLS/bcrypt/argon2 maduros y auditados |
| Base de datos/ORM | Repositorios tipados, QueryBuilder, relaciones con eager loading, SQLite/PostgreSQL/MySQL; sin capa de modelos dinámica | Eloquent ORM completo (casts, accessors, observers, scopes, eventos, morphs, factories) | `sqlx` (verificación en compilación), `diesel`, `sea-orm`; pooling; migraciones | `database/sql` + `pgx`/`sqlc`/GORM; pooling estándar; migraciones goose/atlas |
| Migraciones/seeders | DSL SQLite/PostgreSQL/MySQL con checksum, alter limitado; seeders/factories como librería; sin `db:seed` | Migraciones reversibles, schema dump, seeders, factories, `migrate:fresh` | `sqlx::migrate!`, `diesel_migrations`, `sea-orm-migration`; seeders propios | `goose`, `golang-migrate`, `atlas`; seeders propios |
| Cache | Memory/DB/Redis; locks/tags/remember; increment y locks no atómicos en DB (read-modify-write) | Drivers file/database/redis/memcached/dynamodb, locks atómicos, tags, rate limiting | `moka`, Redis crates, `deadpool`; locks atómicos | `bigcache`/`ristretto`/`go-redis`; locks atómicos |
| Colas | Memory/DB/Redis/SQS con prioridades, backoff, únicos, batches, `work_loop`; sin CLI `queue:work` ni supervisor/Horizon | Queue + workers, Horizon, retries, batches, chains, failed jobs UI, supervisor | `apalis`, `sqlx`/Redis queues, `tokio` tasks; Loco jobs con workers | `asynq`, `machinery`, `river`; workers y dashboards |
| Scheduler | Librería cron + `Scheduler.run_due`; sin runner/daemon ni comando | `schedule:run`/`schedule:work`, timezone, overlap locks | `tokio-cron-scheduler`, `clokwerk`; Loco tasks | `robfig/cron`, `gocron`; daemons |
| Mail | SMTP real (STARTTLS/TLS/AUTH), Mailables, `Mail.Log` por defecto; sin adjuntos, proveedores (SES/Mailgun/Postmark), cola, DKIM, rebotes | Mail con drivers, Markdown mail, adjuntos, colas, notificaciones, DKIM/SES, eventos de rebote | `lettre`, `askama`/`tera` mail, proveedores; Loco mailer | `net/smtp`, `gomail`, proveedores AWS SES/SendGrid; colas |
| Notificaciones | Mail + inbox DB; sin broadcast/SMS/push/cola | Canales mail/database/broadcast/SMS/push, colas, preferencias | Crates propios/terceros | Librerías/implementaciones propias |
| Storage/uploads | `Storage` memoria, `LocalDisk`, `S3Disk` básico, `Multipart.parse` en memoria; sin streaming/multipart S3/presigned PUT/MIME scan | Flysystem (local, S3, etc.), uploads, validación de archivos, `Storage::fake` | `aws-sdk-s3`, `object_store`, `tower-http` limits/body streaming | SDK AWS, `minio`, multipart upload, streaming |
| Tiempo real/streaming | WebSocket frames/hub local sin sockets; Reverb/Pusher externo; SSE helper no streaming | Reverb/Echo, broadcasting, SSE, Octane | `tokio-tungstenite`, `axum` WebSocket/SSE, gRPC/Tonic | `gorilla/websocket`, `nhooyr`, SSE, gRPC |
| Observabilidad | Metrics Prometheus manual, `DebugPanel`, health liveness; sin instrumentación automática, tracing/OTel, rotación de logs, audit log | Telescope/Pulse/Horizon, logs rotados, Sentry/Bugsnag, OpenTelemetry | `tracing` + `tracing-subscriber`, `opentelemetry`, `metrics`, `pprof`/flamegraph | `slog`/`zap`, Prometheus, OpenTelemetry, `pprof` |
| Config/secretos | `.env`, validación parcial, `APP_KEY` validado; sin config cache, cascada no usada en starter | Config cache, `.env.{env}`, secretos, `config:cache` | `figment`/`config`, `envy`, secret managers | `viper`/`env`, secret managers |
| CLI/tooling | Instalador + `migrate*`, `make:*`; sin `route:list`, `queue:work`, `schedule:work`, `db:seed`, `config:cache`, `tinker`, `down/up`, `storage:link` | Artisan completo | Cargo + `cargo audit/deny`, migraciones, Loco CLI | `go tool`, `govulncheck`, `go test -race/-fuzz`, `pprof`, migraciones |
| API/OpenAPI | Emisión OpenAPI mínima desde tabla de rutas; `openapi.yaml` manual; sin validación runtime ni problem+json por defecto; sin GraphQL/gRPC/JWT/OAuth2 | OpenAPI/Scramble, Sanctum/Passport, GraphQL (Lighthouse), validación | `utoipa`/`aide`, `serde`, gRPC/Tonic, OpenAPI codegen | `swaggo`, `oapi-codegen`, gRPC, GraphQL (`gqlgen`) |
| i18n | `Translator` con fallback, interpolación y plural `one/other`; sin reglas por locale ni middleware/routing | Localización completa con archivos, pluralización por locale, middleware | `fluent`, `rust-i18n`, `gettext` | `go-i18n`, `golang.org/x/text` |
| Testing | `TestClient`/`TestResponse` zero-socket, tests de framework amplios; sin E2E, fuzzing, mutación, cobertura integrada | PHPUnit/Pest, Dusk, mocking extenso, parallel | `cargo test`, `proptest`, `loom`, `insta`, `mockall`; `cargo llvm-cov` | `testing`, `testify`, `httptest`, `-race`, `-fuzz`, `go-cov` |
| Cadena de suministro | `package.lock` con hashes, instalador con `SHASUMS256.txt`; sin firma de binarios/SBOM/auditoría de vulnerabilidades | Composer audit, Dependabot, SBOM | `cargo audit`, `cargo deny`, `cargo vet`, SBOM | `govulncheck`, `go mod verify`, SBOM, firma de artefactos (cosign) |
| Ecosistema | Librería propia pequeña, `vendor/*` por path/local | Enorme (paquetes, Filament/Nova, Livewire, Inertia, Cashier, Scout, Socialite) | Ecosistema creciente y maduro en infraestructura; Loco.rs como framework "batteries included" | Ecosistema enorme y estándar en backend/cloud |

### 2.2 Faltantes priorizados

**P0 — bloqueantes para producción con datos reales**

- Criptografía/TLS sin auditar (declarado en README y docs). Sin Argon2id/bcrypt, sin rotación de `APP_KEY`/`previous_keys`, sin cifrado de sobre (KEK/DEK) ni versionado de claves; `Encrypter.encrypt_hex_digest` es en realidad HMAC y el nombre induce a error.
- `SignedUrl` solo firma `path + expires`; no cubre query string, método HTTP, host ni esquema. No usar para autorizar descargas/recursos con parámetros en query.
- Throttling: no montado por defecto; en el starter `peer_addr` vacío ⇒ bucket `"anonymous"` compartido; sin límites para login/API; `CacheStore.Database` y `RateLimiter.Cache` hacen `has`→`put` e `increment` en pasos separados (no atómicos bajo concurrencia); usar Redis/edge para multi-instancia.
- Correo: `Mail.Log` es el default del starter y registra el mensaje completo; no hay SMTP cableado por `.env`; logs `0644`; no hay adjuntos ni proveedores.
- MySQL: TCP plano, sin TLS, sin `caching_sha2_password`, sin sentencias preparadas de servidor, escape propio (`mysql_bind`) y una conexión por proceso; aislar red/TLS y auditar inyección.
- Flujos de autenticación ausentes: registro, login, logout, reset de contraseña de un solo uso/revoacable, verificación de email, 2FA, passkeys, OAuth/OIDC/SAML, remember-me persistente, middleware de auth/guest.
- Uploads en memoria sin tamaño máximo configurable en la app, sin validación MIME/extensión/antivirus/streaming; `LocalDisk` valida `..` pero no resuelve symlinks dentro del root.
- Cliente HTTP/S3/SQS/Reverb sin capa `Live` en el starter (default Fake), sin política SSRF/allowlist de destinos documentada.
- `/health` no es readiness; no verifica DB/cache/cola; fallos de worker devuelven 500 opaco.
- No hay validación de configuración de producción más allá de `APP_KEY`; `SESSION_SECURE=false` y otros defaults inseguros no bloquean el arranque.

**P1 — paridad funcional y operativa**

- Starter no cablea Redis/S3/SQS/colas/broadcast/storage/SMTP ni drivers de sesión/cache configurables; varias claves de `.env` (`MAIL_*`, `REDIS_*`, `AWS_*`, `REVERB_*`, `BROADCAST_CONNECTION`) son inertes salvo que el desarrollador provea las capas a mano. `BROADCAST_CONNECTION=memory` no monta servicio.
- Sin ORM tipo Eloquent: sin modelos dinámicos, casts/accessors, observers, scopes globales, eventos de modelo, lazy loading controlado; relaciones solo con funciones explícitas.
- QueryBuilder sin `group_by`/`having`, `union`, `FOR UPDATE`/locking, operadores JSON, `whereRaw`/expresiones tipadas; correlaciones `<`/`>` limitadas en SQLite.
- Migraciones: sin cambio de tipo/rename de índice/FK alter completo, sin dump de schema; seeders/factories sin comando `db:seed`.
- Vistas: sin loops (`each`), componentes/slots, caché de plantillas ni escape contextual (URL/JS/CSS); `{{{ }}}` crudo es un footgun; sin adaptador JS de Inertia/Livewire/Vite; Tailwind requiere rebuild manual con Node.
- Validación: faltan `unique`/`exists`, arrays/objetos anidados (el parser JSON ignora arrays y `null`), `file`/`image`/`mimes`, `regex`, `date`/`timezone`, `ip`, `mac`, `json`, reglas condicionales (`required_if`, etc.).
- Autorización: `Gate` sin policies por modelo, roles/permisos, equipos ni multi-tenancy.
- Sesiones/cookies: sin timeout absoluto, binding a IP/UA, límite de sesiones concurrentes, revocación global, `SameSite` configurable desde `.env`, cookie prefijo `__Host-`; CSRF determinista sin máscara (considerar BREACH) y sin fallback Origin/Referer.
- API/HTTP: sin HTTP/2/3/TLS en el binario, sin streaming real (SSE helper es buffered), sin gRPC/GraphQL, sin versionado/negociación de contenido, sin validación de OpenAPI en runtime, sin `problem+json` por defecto (opt-in), sin límites de body/header/tiempo de request documentados en el starter.
- Cache: sin file/dynamodb, locks/tags/remember no atómicos en DB, sin stampede protection; colas sin supervisor, sin UI/Horizon, sin `queue:work` en consola; scheduler sin daemon/comando; eventos solo síncronos, sin listeners en cola ni subscribers.
- Mail/notificaciones: sin adjuntos, proveedores, cola, DKIM, rebotes; notificaciones solo mail+DB sin broadcast/SMS/push.
- Observabilidad: métricas manuales sin middleware automático, sin tracing/OpenTelemetry, sin rotación de logs, sin audit log, sin pprof; health liveness solamente.
- i18n limitado a catálogo en memoria con plural `one/other`; sin reglas por locale, routing de locale ni carga desde archivos.
- CLI: faltan `route:list`, `config:cache/clear`, `queue:work`, `schedule:work/run`, `db:seed`, `storage:link`, `down/up` (maintenance solo middleware), `tinker`, `optimize`, generadores de jobs/listeners/mail/policies/rules/tests/commands/observers, y comando de auditoría de dependencias.
- Testing/calidad: sin E2E/navegador, fuzzing, property testing, mutación, cobertura integrada, ni suite HTTP externa contra el binario/worker pool; `blood lint` del starter emite avisos (aunque exit 0) y su `blood-lint.json` está desactualizado respecto del repo.
- Documentación desactualizada: capítulos mencionan `demo/` ausente, `docs/08-sql-and-migrations` cuando el archivo es `08-database-migrations-repositories`, "16 environment keys" cuando `config_keys()` lista 62, tablas de producción que no coinciden con `skeleton/public/index.blood`, y límites de capítulo 12 que contradicen mejoras posteriores (rehash existe en capítulo 15).

**P2 — diferencias de ecosistema a asumir**

- Laravel PHP: el hueco principal es el ecosistema de paquetes y producto (Blade/Livewire/Inertia, Sanctum/Passport, Breeze/Fortify/Jetstream, Horizon, Telescope/Pulse, Scout, Cashier, Filament/Nova, Dusk).
- Rust: falta la madurez del stack async/HTTP (`tokio`/`hyper`/`axum`/`tower`), cripto auditada (`rustls`/`ring`/`argon2`), `sqlx` con SQL verificado en compilación, `serde`/`utoipa`/`tracing`/OTel, gRPC/HTTP2/3, y herramientas `cargo audit/deny/vet`.
- Go: falta la robustez de `net/http` (TLS/HTTP2/timeouts/graceful shutdown), `database/sql`/`pgx`/`sqlc`/GORM, migraciones goose/atlas, `html/template` contextual, `gorilla/websocket`/gRPC/OTel/pprof, y `govulncheck`/race/fuzz.

### 2.3 Lo que ya está bien y conviene preservar

- Tipado estático Blood con efectos/capacidades explícitas y sin dispatch dinámico; el contrato `needs`/`fails` hace visible el acceso a servicios.
- Valores parametrizados en la API de `sql`/`SqlRepository`/`QueryBuilder` (aunque el adapter MySQL los interpole tras escapar); identificadores citados por dialecto.
- Headers de seguridad por defecto en todas las respuestas, incluidos 404/405/OPTIONS; CSP con hashes para los scripts inline del starter; HSTS en producción.
- CSRF en el grupo `web`, cookies `HttpOnly`/`SameSite`, rotación de sesión en login/logout, sesiones DB cifradas con AES-GCM, `APP_KEY` obligatoria y validada fuera de `local`/`testing`, SQLite y sidecars `0600`, `/docs` deshabilitado en producción y validación estricta de nombres con bloqueo de traversal.
- `TestClient`/`TestResponse` zero-socket, suite de tests de framework amplia (seguridad, crypto, transporte, escala), y diagnóstico de errores 5xx oculto al cliente en producción.

---

## 3. Preparación del laboratorio externo

No modificar la app real durante las pruebas destructivas. Trabajar sobre una copia:

```sh
export PATH="$HOME/.blood/bin:$PATH"
APPSRC=/Users/fefo/Developer/Sites/testing
LAB=/tmp/testing-audit-$(date +%s)
cp -R "$APPSRC" "$LAB"
rm -f "$LAB"/database/database.db* "$LAB"/.env.swp
cd "$LAB"

blood --version
blood check
blood test
blood lint || true   # en 0.31.9 devuelve 0 pero imprime avisos advice
```

Si en la app real `/docs` o `/health` fallan con `blood failure: sql.Error`, revisar `.env`: el estado observado en `testing` era `APP_ENV=production` + `DB_CONNECTION=mysql` sin servicio MySQL escuchando. Para el laboratorio se fuerzan variables de entorno (tienen prioridad sobre `.env`):

```sh
export BASE='http://127.0.0.1:18080'
export STRONG_KEY="base64:$(openssl rand -base64 32)"
export APP_ENV=testing
export APP_HOST=127.0.0.1
export APP_PORT=18080
export DB_CONNECTION=sqlite
export DB_DATABASE=./audit.db
export APP_KEY="$STRONG_KEY"
export SESSION_SECURE=false
blood run
```

En macOS/Linux usar otra terminal para los `curl`. **No usar `path` como nombre de variable en zsh** (rompe `PATH`); usar `u`, `p` o `url`.

Para el perfil producción se compila el binario y se inicia en otro puerto:

```sh
blood build laravel.main -o /tmp/audit-app
APP_ENV=production APP_HOST=127.0.0.1 APP_PORT=18081 \
DB_CONNECTION=sqlite DB_DATABASE=./audit-prod.db \
APP_KEY="$STRONG_KEY" SESSION_SECURE=true \
/tmp/audit-app
```

---

## 4. Pruebas externas paso a paso

### 4.1 Gate de compilación, tests y binario

```sh
blood check
blood test
blood lint
blood build laravel.main -o /tmp/audit-app
/tmp/audit-app --help >/dev/null 2>&1 || true
```

**Esperado:** `blood check` ok; `blood test` sin fallos; `blood build` genera binario ejecutable. **Registrar:** número de tests, avisos de lint (no ignorar los `advice` sin revisar), SHA-256 del binario si se publica.

### 4.2 Funcionalidad HTTP base (perfil `testing`)

```sh
for u in / /health /api/health /assets/app.css /docs /docs/README.md /docs/es/README.md /missing; do
  code=$(curl -sS -o /dev/null -w '%{http_code}' --max-time 5 "$BASE$u")
  loc=$(curl -sSI --max-time 5 "$BASE$u" | awk 'tolower($1)=="location:"{print $2}' | tr -d '\r')
  printf '%-24s %s %s\n' "$u" "$code" "$loc"
done

curl -sS --max-time 5 "$BASE/health"
curl -sS -D - -o /dev/null --max-time 5 "$BASE/api/health" | grep -iE '^(HTTP|content-type)'
curl -sS -D - -o /dev/null -X POST --max-time 5 "$BASE/api/health" | grep -iE '^(HTTP|allow)'
curl -sS -D - -o /dev/null -X OPTIONS --max-time 5 "$BASE/api/health" | grep -iE '^(HTTP|allow)'
```

**Esperado:** `200 /health` con `{"status":"ok"}`; `302 /docs` a `/docs/README.md`; `404 /missing`; `405` con `Allow` para método incorrecto; `204` con `Allow` para OPTIONS. **Registrar** cualquier diferencia.

### 4.3 Headers de seguridad, CSP y cookies

```sh
curl -sSI --max-time 5 "$BASE/" | grep -iE '^(HTTP|content-security-policy|strict-transport-security|x-content-type-options|x-frame-options|referrer-policy|permissions-policy|cache-control|set-cookie)'
```

**Esperado en HTML:** `X-Content-Type-Options: nosniff`, `X-Frame-Options: DENY`, `Referrer-Policy: strict-origin-when-cross-origin`, `Permissions-Policy` con camera/microphone/geolocation/payment deshabilitados, `Cache-Control: no-store`, CSP con `default-src 'self'`, `object-src 'none'`, `base-uri 'self'`, `frame-ancestors 'none'` y hashes `sha256-...` de los tres scripts inline, `Strict-Transport-Security: max-age=31536000; includeSubDomains`.

Verificar que los hashes CSP correspondan al contenido real de los scripts inline:

```sh
python3 - <<'PY'
import re, hashlib, base64, urllib.request
base = 'http://127.0.0.1:18080'
html = urllib.request.urlopen(base + '/').read().decode()
csp = urllib.request.urlopen(base + '/').headers.get('Content-Security-Policy', '')
body = re.sub(r'^\s*|\s*$', '', html, flags=re.S)
# Extraer cada <script> sin src y comparar sha256 con el CSP
scripts = re.findall(r'<script>(.*?)</script>', body, flags=re.S)
for s in scripts:
    digest = base64.b64encode(hashlib.sha256(s.encode()).digest()).decode()
    print('script hash', digest, 'present=', digest in csp)
PY
```

Cookies y entropía de sesión:

```sh
for i in 1 2 3 4 5; do
  curl -sS -D - -o /dev/null --max-time 5 "$BASE/" | grep -i '^set-cookie:'
done

# Reutilizar una cookie válida y una falsificada
JAR=$(mktemp)
curl -sS -c "$JAR" -o /dev/null --max-time 5 "$BASE/"
COOKIE=$(awk '$6=="laravel_session"{print $7}' "$JAR")
echo "cookie_len=${#COOKIE}"
curl -sS -D - -o /dev/null --max-time 5 -H "Cookie: laravel_session=attacker-id" "$BASE/" | grep -i '^set-cookie:'
```

**Esperado:** valores de sesión distintos en cada arranque sin cookie, longitud ~43 base64url, flags `HttpOnly; SameSite=Lax; Max-Age=86400` (y `Secure` en el perfil HTTPS); una cookie inventada no se reutiliza, el servidor emite una nueva. **Registrar:** si aparece `Secure` en HTTP local (sería esperado solo si `SESSION_SECURE=true`) o si `SameSite` no es el deseado.

Perfil producción (puerto 18081): repetir §4.3 y comprobar `Secure` en `Set-Cookie` y que `/docs`, `/docs/README.md`, `/docs/es/README.md` devuelvan 404 y la home no contenga `href="/docs"`.

### 4.4 CORS

Con `CORS_ALLOWED_ORIGINS` vacío (perfil base):

```sh
curl -sS -D - -o /dev/null -H 'Origin: https://evil.example' --max-time 5 "$BASE/api/health" | grep -iE '^(HTTP|access-control|vary)'
curl -sS -D - -o /dev/null -X OPTIONS -H 'Origin: https://evil.example' \
  -H 'Access-Control-Request-Method: GET' --max-time 5 "$BASE/api/health" | grep -iE '^(HTTP|access-control|vary)'
curl -sS -D - -o /dev/null -H 'Origin: https://evil.example' --max-time 5 "$BASE/" | grep -iE '^(HTTP|access-control|vary)'
```

**Esperado:** ninguna cabecera `Access-Control-Allow-Origin`. Luego reiniciar con `CORS_ALLOWED_ORIGINS=https://spa.test` y verificar:

```sh
curl -sS -D - -o /dev/null -H 'Origin: https://spa.test' --max-time 5 "$BASE/api/health" | grep -iE '^(HTTP|access-control|vary)'
curl -sS -D - -o /dev/null -X OPTIONS -H 'Origin: https://spa.test' \
  -H 'Access-Control-Request-Method: GET' --max-time 5 "$BASE/api/health" | grep -iE '^(HTTP|access-control|vary|allow)'
curl -sS -D - -o /dev/null -H 'Origin: https://spa.test' --max-time 5 "$BASE/health" | grep -iE '^(HTTP|access-control|vary)'
```

**Esperado:** `Access-Control-Allow-Origin: https://spa.test`, `Vary: Origin`, `Access-Control-Allow-Credentials: true` solo en `/api/*` permitido; la ruta HTML `/health` no debe recibir CORS; un `Origin` no listado no debe recibir `Access-Control-Allow-Origin`.

### 4.5 Traversal, archivos sensibles y fuga de información

```sh
for u in \
  '/docs/../.env' '/docs/..%2f.env' '/docs/%2e%2e%2f.env' \
  '/docs/README.md%00.txt' '/docs/.env.md' '/docs/README.MD' \
  '/docs/..%252f.env' '/docs/es/../.env' \
  '/.env' '/../.env' '/database/database.db' '/storage/logs/laravel.log' \
  '/docs/missing.md' '/docs/es/missing.md'; do
  code=$(curl -sS --path-as-is -o /tmp/audit_trav.html -w '%{http_code}' --max-time 5 "$BASE$u")
  leak=$(grep -cE 'APP_KEY|DB_PASSWORD|MAIL_PASSWORD|SECRET' /tmp/audit_trav.html || true)
  printf '%-30s %s leak=%s\n' "$u" "$code" "$leak"
done

curl -sS --path-as-is -o /dev/null -w '/docs/%%52EADME.md -> %{http_code}\n' --max-time 5 "$BASE/docs/%52EADME.md"
```

**Esperado:** todas las variantes peligrosas devuelven 400/404 y `leak=0`; `/docs/%52EADME.md` 200 (decodificación correcta); nunca aparece el contenido de `.env`, DB ni logs. En producción, `/docs/*` debe ser 404 incluso para archivos válidos. Repetir con `APP_DEBUG=true` en `APP_ENV=production` para verificar que el debug sigue forzado a off (mensajes 5xx genéricos, sin stack traces).

### 4.6 Arranque seguro con `APP_KEY` inválida

```sh
cd "$LAB"
for k in '' 'laravel-bloodline-dev-key-change-me' 'x' \
         'production-key-0123456789abcdef' 'xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx' \
         'base64:eHh4eHh4eHh4eHh4eHh4eA==' 'base64:not-base64!!'; do
  out=$(APP_ENV=production APP_KEY="$k" DB_CONNECTION=sqlite DB_DATABASE=./k.db \
        APP_PORT=18099 /tmp/audit-app 2>&1)
  code=$?
  printf 'key=%-45q exit=%s msg=%s\n' "$k" "$code" "$(echo "$out" | tail -1 | cut -c1-120)"
done
```

**Esperado:** todas las claves débiles salen con código distinto de 0 (`laravel.ConfigError`) antes de escuchar. Una clave fuerte inicia el servidor. Verificar también que el mensaje de error no imprime la clave completa.

### 4.7 Base de datos SQLite y fallos de DB

Perfil con SQLite:

```sh
stat -f '%Lp %N' audit.db audit.db-wal audit.db-shm 2>/dev/null || stat -c '%a %n' audit.db audit.db-wal audit.db-shm
curl -sS --path-as-is -o /dev/null -w 'GET /database/database.db -> %{http_code}\n' --max-time 5 "$BASE/database/database.db"
```

**Esperado:** permisos `600` para DB y sidecars; GET 404. Borrar `audit.db*` con el servidor detenido, reiniciar y comprobar que recrea esquema/sesiones y vuelve a funcionar. Probar DB no disponible (por ejemplo perfil MySQL con puerto cerrado o `DB_CONNECTION=mysql DB_PORT=1`): el proceso debe fallar al arrancar o devolver 5xx genérico sin credenciales/stack trace, nunca servir datos con una conexión caída. Si se usa MySQL/PostgreSQL, probar además credenciales inválidas, red privada/TLS y concurrencia.

Prueba de inyección SQL (solo sobre una ruta de aplicación real o de laboratorio que consulte la DB; nunca sobre terceros): enviar `' OR 1=1 --`, `\`, NUL, comillas dobles y UTF-8 multibyte en parámetros; el repositorio/QueryBuilder debe tratar todo como dato (`?`/binding). En MySQL, al no haber prepared statements, revisar específicamente el escape de `mysql_bind` y el charset de conexión.

### 4.8 Laboratorio de CSRF, XSS, validación, sesión/auth, throttle y URL firmada

Añadir las rutas y el controlador de laboratorio del **Apéndice A** a la copia descartable, ejecutar `blood check`, reiniciar el servidor y correr:

```sh
BASE=http://127.0.0.1:18080
JAR=$(mktemp)
rm -f "$JAR"

# XSS reflejado a través del motor de vistas escapado
curl -sS --max-time 5 "$BASE/lab/reflect?q=%3Cscript%3Ealert(1)%3C%2Fscript%3E"; echo

# CSRF + validación + sesión
curl -sS -c "$JAR" -o /tmp/audit_home.html --max-time 5 "$BASE/"
TOKEN=$(python3 -c "import re;print(re.search(r'name=\"_token\" value=\"([^\"]+)\"',open('/tmp/audit_home.html').read()).group(1))")
printf 'token_len=%s\n' "${#TOKEN}"

curl -sS -o /tmp/out.txt -w 'sin token: %{http_code} ' -b "$JAR" -X POST -d 'name=Ada' --max-time 5 "$BASE/lab/echo"; cat /tmp/out.txt; echo
curl -sS -o /tmp/out.txt -w 'con token: %{http_code} ' -b "$JAR" -X POST -H "X-CSRF-Token: $TOKEN" -d 'name=Ada' --max-time 5 "$BASE/lab/echo"; cat /tmp/out.txt; echo
curl -sS -o /dev/null -w 'token alterado: %{http_code}\n' -b "$JAR" -X POST -H "X-CSRF-Token: 00${TOKEN:2}" -d 'name=Ada' --max-time 5 "$BASE/lab/echo"

curl -sS -o /tmp/val.json -w 'validacion invalida: %{http_code}\n' -b "$JAR" -X POST \
  -H "X-CSRF-Token: $TOKEN" -H 'Accept: application/json' -d 'name=A&email=nope' --max-time 5 "$BASE/lab/validate"; cat /tmp/val.json; echo
curl -sS -o /tmp/val.txt -w 'validacion valida: %{http_code} ' -b "$JAR" -X POST \
  -H "X-CSRF-Token: $TOKEN" -d 'name=Ada&email=ada%40example.com' --max-time 5 "$BASE/lab/validate"; cat /tmp/val.txt; echo

# Rotación de sesión al autenticar
OLD=$(awk '$6=="laravel_session"{print $7}' "$JAR")
RESP=$(curl -sS -D - -o /dev/null -b "$JAR" -X POST -H "X-CSRF-Token: $TOKEN" -d '' --max-time 5 "$BASE/lab/login")
echo "$RESP" | grep -iE '^(HTTP|location|set-cookie)'
NEW=$(echo "$RESP" | awk 'tolower($1)=="set-cookie:"{print $2}' | cut -d';' -f1)
curl -sS -o /tmp/me_new.txt -w 'me nueva: %{http_code} ' -H "Cookie: $NEW" --max-time 5 "$BASE/lab/me"; cat /tmp/me_new.txt; echo
curl -sS -o /tmp/me_old.txt -w 'me vieja: %{http_code} ' -H "Cookie: $OLD" --max-time 5 "$BASE/lab/me"; cat /tmp/me_old.txt; echo

# Throttle: 3 permitidas, 4.ª denegada
for i in 1 2 3 4; do curl -sS -o /dev/null -w "throttle $i: %{http_code}\n" --max-time 5 "$BASE/lab/throttle"; done
curl -sS -D - -o /dev/null --max-time 5 "$BASE/lab/throttle" | grep -iE '^(HTTP|retry-after|x-ratelimit)' || true

# URL firmada: integridad de path, expiry y query
URL=$(curl -sS --max-time 5 "$BASE/lab/signed?issue=1"); echo "url=$URL"
curl -sS --max-time 5 "$BASE$URL"; echo
TAMPERED=$(echo "$URL" | sed 's/file=report-one/file=secret/')
curl -sS --max-time 5 "$BASE$TAMPERED"; echo
BADSIG=$(echo "$URL" | sed 's/signature=./signature=0/')
curl -sS -o /dev/null -w 'firma alterada: %{http_code}\n' --max-time 5 "$BASE$BADSIG"
```

**Esperado y resultado observado en 0.31.9:**

| Prueba | Esperado | Observado |
| --- | --- | --- |
| Reflejo XSS | `<script>` escapado como `&lt;script&gt;` | OK |
| CSRF sin token / alterado | 419 | 419 |
| CSRF con token + cookie | 201 `ok:Ada` | OK |
| Validación inválida | 422 con `message`/`errors` | OK |
| Validación válida | 201 | OK |
| Login rota sesión | cookie nueva y vieja inválida (`user:0`) | OK (`old != new`) |
| Throttle | 3×200, 4.ª 429 + `Retry-After`/`X-RateLimit-*` | OK |
| URL firmada con query intacta | 200 `signed-ok:report-one` | OK |
| **URL firmada con `file` alterado** | **403** | **FALLO: 200 `signed-ok:secret`** |
| Firma alterada | 403 | OK |

El fallo de query en `SignedUrl` es reproducible: no usar `SignedUrl` para autorizar parámetros de query hasta que firme el path completo con query canónica y el método HTTP (o cambiar el diseño para incluir esos datos en el path firmado).

Prueba adicional de throttle/proxy: el starter deja `peer_addr` vacío (`Request.from_http` en `Kernel.blood`), por lo que una ruta con `Throttle` sin cookie usa la clave `"anonymous"`. Enviar 3 peticiones con cookies distintas/`X-Forwarded-For` distintos y comprobar que la 4.ª ya es 429: confirma que la cuota es global por ruta, no por cliente. Para corregirlo temporalmente en la app habría que usar `Request.from_http_with_peer` con la IP del peer real (o cookie de identidad) y no confiar en `X-Forwarded-For` salvo con `APP_TRUSTED_PROXIES` configurado correctamente.

### 4.9 Logs, observabilidad y errores

```sh
tail -n 20 storage/logs/laravel.log
grep -nE 'APP_KEY|DB_PASSWORD|MAIL_PASSWORD|Authorization|Bearer' storage/logs/laravel.log || true
stat -f '%Lp %N' storage/logs/laravel.log 2>/dev/null || stat -c '%a %n' storage/logs/laravel.log
curl -sS -D - --max-time 5 "$BASE/missing" | head -20
```

**Esperado:** líneas JSON con `level`, `message`, `request_id`; sin secretos ni tokens en logs; permisos de log restringidos (el starter creó `0644`; endurecer a `0600`/`0640` o usar journald); `404` mantiene headers; `5xx` no expone detalles en producción. Revisar que `/health` no sirva como readiness si DB está caída: hoy `HealthController` siempre devuelve 200; se debe agregar una ruta que use `Health.ready()` o ampliar el contrato.

### 4.10 Pruebas de robustez y límites

- **Métodos y protocolo:** `TRACE /` debe ser 405/404 sin eco; enviar peticiones crudas malformadas con `nc`/`printf` (request line inválida, headers sin `Host`, `Content-Length` y `Transfer-Encoding` contradictorios, ruta con `%00`/UTF-8 inválido) y verificar 400/431/cerrado sin caída del servidor.
- **Límites de tamaño:** enviar cuerpos de 1 MB, 10 MB y >20 MB a una ruta de laboratorio que los lea; verificar que el proxy (`client_max_body_size`) y la app rechazan de forma controlada y que el worker no consume memoria sin límite. `Multipart.parse` carga todo en memoria: no exponer uploads grandes sin límite.
- **Disponibilidad del worker pool:** lanzar carga con `hey`/`ab`/`k6` contra `/` y `/health`; confirmar que `/health` sigue respondiendo mientras hay handlers lentos (si se agrega uno de laboratorio con `sleep`), que no hay agotamiento de workers y que errores de hijos no rompen el proceso padre.
- **Resiliencia:** matar un worker hijo durante una racha de requests, llenar disco de logs, quitar permisos de `storage/logs`, y confirmar que el servidor sigue respondiendo o falla de forma explícita y logueada; no debe devolver 200 silencioso ante fallos de DB/mail/queue.
- **Escáneres opcionales:** sobre un entorno propio y autorizado, `nmap -sV -p 18080 127.0.0.1` (debe estar solo en loopback), OWASP ZAP baseline (`docker run --rm -t zaproxy/zap-stable zap-baseline.py -t "$BASE" -r zap.html` con `host.docker.internal` si aplica) y `curl`/scripts de fuzzing de rutas. No ejecutar escáneres contra sistemas de terceros.

### 4.11 Despliegue, TLS y operación

- Construir binario release y ejecutarlo bajo systemd con usuario dedicado, `NoNewPrivileges`, `ProtectSystem`, `ReadWritePaths` solo para `storage` y DB, `.env` `0600`, `SESSION_SECURE=true`, `APP_DEBUG=false`, `APP_ENV=production`.
- Exponer solo Nginx/Apache TLS en 443 delante de `127.0.0.1:8080`; verificar con `openssl s_client -connect host:443 -tls1_2` y `-tls1_3`, redirección HTTP→HTTPS, HSTS del edge o de la app (no duplicar), y que el puerto de la app no sea accesible desde Internet.
- Probar backup/restore de DB y `.env`, rotación de `APP_KEY` (invalida sesiones/datos cifrados: planificar), actualización con `laravel-blood --update` revisando lista de archivos antes de pisar, y arranque tras reinicio con sesiones DB persistentes.
- Si se usan Redis/S3/SQS/SMTP/broadcast: cablear explícitamente las capas `Live`/`Smtp`/`S3Disk`/`SqsQueue`/`Broadcast.Reverb` (hoy el starter no lo hace), con TLS/credenciales fuera de `.env` versionado y pruebas de caída (fail-closed o degradación definida).

### 4.12 Dependencias, suministro y contratos

- Verificar `package.lock` con `blood pkg fetch`/revisión de commits y hashes; no hay aún `blood audit`/SBOM/firma de releases, así que documentar la revisión manual y verificar `SHASUMS256.txt` del release instalado (`grep` + `shasum -a 256`).
- `npx --yes @redocly/cli@latest lint openapi.yaml` (0 errores/avisos) y contrastar `openapi.yaml` con las rutas realmente registradas; hoy la emisión OpenAPI es mínima y el contrato es manual.
- Buscar secretos accidentalmente versionados (`git grep -nE 'APP_KEY=|DB_PASSWORD=|SECRET='`), revisar permisos de `.env` (`600`) y que `.gitignore` excluya `.env` y `database/*.db*`.

---

## 5. Criterios de salida ("100 % funcional" y gate de seguridad)

No declarar producción hasta que todos estos puntos tengan evidencia adjunta (comandos, salida, fecha, commit/tag):

**Funcionalidad**
- [ ] `blood check`, `blood test`, `blood build` verdes; `blood lint` sin avisos no justificados.
- [ ] Todas las rutas de `openapi.yaml` responden códigos/cuerpos/headers esperados en `local/testing` y `production`.
- [ ] Migraciones aplican desde cero, son idempotentes y el rollback/backup está probado.
- [ ] Login/logout/sesión/CSRF/validación/errores 404/405/5xx probados de extremo a extremo; sesiones sobreviven reinicio con DB.
- [ ] `/health` (liveness) y readiness real con DB/cache/cola verificados; fallo de DB no devuelve 200 falso.
- [ ] Carga concurrente con worker pool estable; logs JSON con `request_id`; sin workers huérfanos.

**Seguridad**
- [ ] `APP_KEY` fuerte, `.env` `0600`, DB/SQLite `0600`, logs restringidos, secretos fuera de git.
- [ ] `SignedUrl` corregido para firmar query/método/host (o prohibido para parámetros de autorización).
- [ ] Throttle por cliente real con `peer_addr`/proxy confiable y límites en login/API; probado con concurrencia y reinicios.
- [ ] Mail/SMTP/Redis/S3/SQS/broadcast cableados y con TLS/credenciales; sin `Mail.Log` filtrando correos en producción.
- [ ] MySQL/PostgreSQL con TLS o red privada; prueba de inyección SQL y multibyte pasada; sin `mysql_native_password` expuesto.
- [ ] Auth completa con reset de un solo uso/revocable, verificación de email, hash Argon2id/bcrypt o aceptación documentada de PBKDF2, y cripto auditada o riesgo aceptado formalmente.
- [ ] Headers/CSP/HSTS/cookies/CORS/traversal/XSS/CSRF verificados en HTTPS real; ZAP/pen-test sin hallazgos altos/críticos abiertos.
- [ ] Uploads con tamaño máximo, validación de tipo, almacenamiento fuera de webroot y sin traversal/symlink; límites de body/header/tiempo en proxy y app.
- [ ] Dependencias y binarios verificados; `blood audit`/SBOM/firma incorporados o riesgo aceptado; procedimiento de actualización y respuesta a incidentes documentado.

**Limitación residual**
- Blood/TLS/crypto sin auditar y el ecosistema del framework siguen siendo el riesgo principal; las pruebas externas reducen el riesgo conocido, pero no sustituyen la auditoría formal ni garantizan seguridad absoluta.

---

## Apéndice A — Arneses de laboratorio (solo copia descartable)

Estos archivos son los usados para verificar CSRF, validación, sesión/auth, throttle y URL firmada. **No incluirlos en producción.**

### A.1 `app/Http/Controllers/LabController.blood`

`now_ms()` es el helper de `app/Http/Controllers/WebHelpers.blood` en `namespace app`.

```blood
namespace app

pub fn lab_reflect(req: laravel.Request) -> laravel.Response {
    let q: str = req.query("q") ?? ""
    let data: laravel.Input = laravel.Input.from_pairs([("q", q)])
    let template: str = r#"<div id="reflect">{{ q }}</div>"#
    laravel.Response.html(200, laravel.View.render(template, data))
}

pub fn lab_echo(req: laravel.Request) -> laravel.Response {
    let name: str = req.input_value("name") ?? ""
    let body: str = "ok:$name"
    laravel.Response.text(201, body)
}

pub fn lab_validate(req: laravel.Request) -> laravel.Response {
    let result: laravel.ValidationResult = laravel.FormRequest.new(req).validate([
        ("name", "required|string|min:2|max:20"),
        ("email", "required|email"),
    ])
    if result.failed() {
        return result.to_response()
    }
    laravel.Response.text(201, "valid")
}

pub fn lab_throttle(req: laravel.Request, _settings: laravel.AppSettings) -> laravel.Response {
    let _ = req
    laravel.Response.text(200, "throttled-ok")
}

pub fn lab_signed(req: laravel.Request, settings: laravel.AppSettings) -> laravel.Response needs { std.sys.Clock } {
    let now: u64 = now_ms()
    if req.query("issue") is .Some(_) {
        let url: str = laravel.SignedUrl.temporary("/lab/signed?file=report-one", settings.app_key, 600_000, now)
        return laravel.Response.text(200, url)
    }
    if laravel.SignedUrl.verify(req, settings.app_key, now) {
        let file: str = req.query("file") ?? ""
        return laravel.Response.text(200, "signed-ok:$file")
    }
    laravel.Response.text(403, "invalid-signature")
}

pub fn lab_login(req: laravel.Request, _settings: laravel.AppSettings) -> laravel.Response needs { laravel.Sessions, std.sys.Clock } fails { sql.Error } {
    let now: u64 = now_ms()
    let session: laravel.Session = laravel.Sessions.begin(req, now)?
    laravel.Auth.login(mut session, 7)
    let cookie: laravel.Cookie = laravel.Sessions.commit(session, now)?
    laravel.Response.see_other("/lab/me").with_cookie(cookie)
}

pub fn lab_me(req: laravel.Request, _settings: laravel.AppSettings) -> laravel.Response needs { laravel.Sessions, std.sys.Clock } fails { sql.Error } {
    let now: u64 = now_ms()
    let session: laravel.Session = laravel.Sessions.begin(req, now)?
    let user: u64 = laravel.Auth.id(session) ?? 0
    let cookie: laravel.Cookie = laravel.Sessions.commit(session, now)?
    laravel.Response.text(200, "user:$user").with_cookie(cookie)
}
```

### A.2 `app/Http/Actions.blood` — agregar IDs

```blood
pub const ACTION_LAB_REFLECT: u32 = 10
pub const ACTION_LAB_ECHO: u32 = 11
pub const ACTION_LAB_VALIDATE: u32 = 12
pub const ACTION_LAB_THROTTLE: u32 = 13
pub const ACTION_LAB_SIGNED: u32 = 14
pub const ACTION_LAB_LOGIN: u32 = 15
pub const ACTION_LAB_ME: u32 = 16
```

### A.3 `app/Http/Kernel.blood` — agregar ramas en `AppActions.run`

Dentro del `match action { ... }`, antes de `_ =>`:

```blood
ACTION_LAB_REFLECT => lab_reflect(req),
ACTION_LAB_ECHO => lab_echo(req),
ACTION_LAB_VALIDATE => lab_validate(req),
ACTION_LAB_THROTTLE => lab_throttle(req, settings),
ACTION_LAB_SIGNED => lab_signed(req, settings),
ACTION_LAB_LOGIN => lab_login(req, settings)?,
ACTION_LAB_ME => lab_me(req, settings)?,
```

### A.4 `routes/web.blood` — agregar rutas dentro de `with_group("web", ...)`

```blood
web.get_action("/lab/reflect", app.ACTION_LAB_REFLECT)
web.name("lab.reflect")
web.post_action("/lab/echo", app.ACTION_LAB_ECHO)
web.name("lab.echo")
web.post_action("/lab/validate", app.ACTION_LAB_VALIDATE)
web.name("lab.validate")
web.get_action("/lab/signed", app.ACTION_LAB_SIGNED)
web.name("lab.signed")
web.get_action("/lab/me", app.ACTION_LAB_ME)
web.name("lab.me")
web.post_action("/lab/login", app.ACTION_LAB_LOGIN)
web.name("lab.login")
web.with(laravel.Middleware.Throttle(laravel.ThrottleConfig.per_minute(3)), |mut lab: laravel.Router<()>| {
    lab.get_action("/lab/throttle", app.ACTION_LAB_THROTTLE)
    lab.name("lab.throttle")
})
```

Después de editar: `blood check` debe decir `ok: check`. Para limpiar el laboratorio, detener `blood run` y borrar la copia `/tmp/testing-audit-*`; nunca copiar estas rutas al proyecto real.


---

## 6. Estado de correcciones (0.32.0)

Las brechas P0/P1 detectadas en la auditoría se corrigieron o mitigaron en 0.32.0 y quedaron trazadas como issues #10–#23:

- **#10 `SignedUrl`**: ahora firma método HTTP + ruta con query canónica ordenada + expiración; añadidos `sign_method` / `temporary_method` y pruebas de tampering.
- **#11 throttle**: el starter resuelve el peer desde cabeceras de proxy solo si `APP_TRUSTED_PROXIES` está configurado, monta limitación por ruta (`RATE_LIMIT_PER_MINUTE`, por defecto 120) y documenta que el puerto debe quedar en loopback detrás del proxy.
- **#12 correo**: el starter cablea `Mail.Smtp(SmtpConfig.from_config(config))` en todas las ramas de base de datos y `Log.File` crea/ajusta el log a `0600`; `Mail.Log` queda solo como capa explícita de desarrollo/pruebas.
- **#13 drivers**: el starter provee `HttpTransport.Live`/`http.Client.Live`/`http.DnsLookup` y `Broadcast.Configured` (Memory o Reverb/Pusher según `.env`), además de SMTP; S3/SQS/Redis queue/storage siguen siendo constructores configurables para el código de aplicación.
- **#14 caché/rate limit**: `CacheStore.Database` usa transacciones con bloqueo/actualizaciones atómicas para `put`/`increment`/locks/tags; `RateLimiter.Cache` usa `increment_with_ttl`; `CacheStore.Memory` serializa operaciones compuestas.
- **#15 readiness**: el starter expone `/ready` y `/api/ready` mediante `Health.ready()` con `SELECT 1` y 503 seguro.
- **#16 errores de worker**: el hijo captura estado/stderr; el padre registra el fallo con método/ruta y devuelve un error seguro estructurado en vez de `Worker response was not valid JSON`.
- **#17 configuración**: `validate_app_settings` exige `SESSION_SECURE=true` y un `SESSION_SAME_SITE` válido fuera de `local`/`testing`; el starter usa `Config.load_cascade`; SameSite es configurable.
- **#18 tokens de acción**: se añadió `ActionTokens` con almacenamiento SQL, hash BLAKE3, consumo atómico de un solo uso, huella de credencial, revocación y limpieza; el flujo de reset/verificación del starter lo usa.
- **#19 auth**: el starter incluye registro, login, logout, cuenta protegida, remember-me firmado, reset de contraseña, verificación de email y guardas `Auth.require_user`/`require_guest`; middleware de auth/guest/can quedan documentados como guardas de handler por las restricciones de servicios del kernel.
- **#20 MySQL**: se mantiene la advertencia explícita en README y docs sobre TCP plano, autenticación `mysql_native_password` e interpolación con escape propio; para producción se exige TLS en un proxy confiable y red privada. TLS nativo, prepared statements del servidor y pooling completo siguen fuera de 0.32.0 y quedan documentados como limitación conocida de esta capa.
- **#21 uploads/storage**: `MultipartConfig` con límites de cuerpo/archivo/campo/partes, helpers de tipo/extensión/nombre seguro y `LocalDisk` con resolución canónica que rechaza symlinks fuera de la raíz.
- **#22 paridad**: añadidas reglas de validación `ip`/`ipv4`/`ipv6`/`mac`/`date`/`json` y comandos `route:list`/`config:validate`; el resto del backlog queda inventariado en la sección 2.
- **#23 docs**: documentación actualizada (claves, cascada, SignedUrl, ActionTokens, uploads, auth, links) y `skeleton/blood-lint.json` sincronizado con el repo.
