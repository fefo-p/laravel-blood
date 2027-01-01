# Guía de Laravel Bloodline

Este directorio es la guía capítulo por capítulo para crear aplicaciones web con **Laravel Bloodline** y el [lenguaje de programación Blood](https://blood-lang.org/). Comienza con una aplicación "Hola, mundo" en funcionamiento y avanza hasta SQL, relaciones, autenticación, colas, eventos y despliegue en producción.

Esta guía se distribuye con el paquete opcional `laravel_docs`. Instálalo para copiar el directorio `docs/` a tu aplicación y servir `/docs` en `local` y `testing` (deshabilitado en producción, `404`). La versión en inglés está en [`../README.md`](../README.md).

## Primera instalación

Instala primero el ejecutable `laravel-blood` (ver el README del repositorio) y luego crea la aplicación base:

```sh
# Aplicación base mínima (auth local + centro de paquetes admin)
laravel-blood my-app

# O incluir paquetes opcionales al crearla
laravel-blood my-docs-app --with laravel_docs
laravel-blood my-full-app --with laravel_docs,laravel_ai

cd my-app
blood check
blood test
blood lint
blood run     # http://127.0.0.1:8080/
```

El instalador descarga el esqueleto de la aplicación, el framework base `laravel_bloodline` y el lockfile desde el repositorio público [`fefo-p/laravel-blood`](https://github.com/fefo-p/laravel-blood) en el tag de versión correspondiente (`v<VERSION>`). Los paquetes opcionales (`packages/`) solo se instalan con `--with`, con `laravel-blood package:install <nombre>` o desde el centro de paquetes admin. Solo el ejecutable `laravel-blood` se distribuye por separado.

Qué crea la instalación:

- `.env` copiado de `.env.example`, con `APP_NAME` actualizado a partir del nombre del directorio de destino (`my-app` → `APP_NAME="My App"`, `my_cool_app` → `APP_NAME="My Cool App"`; `.`/`..`/la raíz usan `Laravel Bloodline App` como valor de respaldo).
- Una nueva `APP_KEY=base64:...` (32 bytes aleatorios, base64 estándar) escrita automáticamente durante la instalación, incluso sin `-k`.
- `herd.yml` en la raíz del proyecto, con `name` igual al nombre del directorio, `php: '8.5'` y una sección `app_server` que ejecuta `blood run` en el puerto que asigne Laravel Herd (`APP_HOST`/`APP_PORT`). Herd con soporte de app-server puede servir la aplicación en `http://<nombre-del-directorio>.test` e iniciarla/detenerla bajo demanda.
- Un usuario administrador verificado creado de forma idempotente al arrancar desde `ADMIN_NAME` / `ADMIN_EMAIL` / `ADMIN_PASSWORD` (por defecto `Admin`, `admin@example.test`, `password`). Puede abrir el centro de paquetes en `/admin/packages`. Cambia `ADMIN_PASSWORD` antes de desplegar.

Opciones del instalador:

```sh
./laravel-blood -v                  # or --version: laravel-blood 0.44.0 (Laravel Bloodline 0.44.0)
./laravel-blood my-app              # default install: creates app, .env (derived APP_NAME), generated APP_KEY
./laravel-blood -k my-app           # same default install (flag accepted; useful for key rotation on existing apps)
./laravel-blood -k my-existing-app  # updates/rotates APP_KEY in an existing app's .env (prompts before replacing)
./laravel-blood my-app --with laravel_docs # instalar paquetes opcionales al crear la app (repetible/lista con comas)
./laravel-blood --update            # desde la raíz de una app: actualiza framework base + paquetes instalados
./laravel-blood --update 0.44.0     # desde la raíz de una app: actualiza a una versión específica (v0.44.0 también aceptado)
./laravel-blood package:list        # desde la raíz de una app: lista paquetes instalados y disponibles
./laravel-blood package:install laravel_docs  # desde la raíz de una app: instala un paquete y sus dependencias
./laravel-blood package:update [pkg] # desde la raíz de una app: actualiza un paquete o todos
./laravel-blood --help              # usage, options y comandos de la app
./laravel-blood migrate             # desde la raíz de la app: aplica migraciones pendientes
./laravel-blood migrate:status      # desde la raíz de la app: muestra el estado de migraciones
./laravel-blood make:model Post     # desde la raíz de la app: genera app/Models/Post.blood
```

Desde la raíz de una aplicación existente, `laravel-blood --update` actualiza el framework base (`vendor/laravel_bloodline/`) y los archivos del esqueleto (excepto el generado `app/InstalledPackages.blood`) y luego actualiza los paquetes instalados, a la última versión o a la versión pasada como argumento (`X.Y.Z`). Los archivos base modificados se listan antes de escribir nada y el comando pregunta `Overwrite these files and update? [y/N]`; responde `y`/`yes` para aplicar la actualización, o cualquier otra cosa para cancelar sin cambiar archivos. `.env` queda intacto; los overlays/docs de paquetes modificados localmente se preservan. El centro de paquetes admin en `/admin/packages` ofrece las mismas acciones de actualización de paquetes y framework.

Si un `.env` existente ya contiene una `APP_KEY` real, rotarla con `-k` muestra una advertencia con el valor actual y pregunta `Replace existing APP_KEY with a newly generated value? [y/N]`; responde `y`/`yes` para reemplazarla o cualquier otra cosa/Enter/EOF para conservarla. Las claves de marcador iniciales (`laravel-bloodline-dev-key-change-me`) se reemplazan automáticamente durante una instalación nueva sin preguntar. Pasar `-k` contra un directorio de aplicación existente que tiene un `.env` actualiza solo la clave y no sobrescribe los archivos de la aplicación.

En este repositorio el ejecutable se puede compilar desde el paquete de CLI:

```sh
blood build cli.main -o laravel-blood
```

Un proyecto generado tiene la siguiente estructura:

```text
my-app/
  workspace.blood          # workspace root: members [".", "vendor/*"], toolchain, grants
  package.blood            # your application package (entry: laravel.main)
  package.lock             # locked Blood dependencies (http, sql, sql.sqlite, sql.pg, pg, crypto, tls, config, ...)
  .env.example             # every config key with defaults; copy to .env
  herd.yml                 # manifiesto de app-server de Herd (name = directorio; ejecuta blood run)
  app/                     # your application code (namespace app)
  bootstrap/               # build_app / build_app_with
  config/                  # AppSettings and database helpers
  database/                # migrations, seeders
  app/InstalledPackages.blood  # ganchos generados para paquetes instalados (no editar)
  docs/                    # agregado por el paquete opcional laravel_docs; servido en /docs/{file}
  public/                  # entrypoint (laravel.main)
  resources/               # views and Tailwind CSS
  routes/                  # web and API action routes
  storage/                 # runtime placeholders
  tests/                   # feature tests
  vendor/
    laravel_bloodline/     # paquete framework base (namespace laravel)
      package.blood
      src/
    <paquete-opcional>/    # agregado bajo demanda, p. ej. laravel_docs + laravel_markdown o laravel_ai
```

Solo los archivos bajo `app/` usan `namespace app`. Los archivos del esqueleto (`config/`, `bootstrap/`, `routes/`, `resources/views/`, `public/`, `database/migrations/`, `tests/Feature/`) usan `namespace laravel` en la aplicación inicial, igual que el espacio de nombres del framework. El framework en sí vive en `vendor/laravel_bloodline/` con su propio manifiesto de paquete y su espacio de nombres (`namespace laravel`). Los paquetes opcionales first-party se instalan en `vendor/<name>/` mediante el gestor de paquetes (centro admin o CLI), que agrega su dependencia `.Path` a `package.blood`, aplica sus archivos `overlay/` y regenera `app/InstalledPackages.blood`. Consulta el [Capítulo 3](03-project-layout-and-effects.md#paquetes-y-el-directorio-vendor) y el [Capítulo 18](18-paquetes-y-admin.md).

## Mapa de capítulos

Léelos en orden si eres nuevo en Blood o en el framework. Cada capítulo es lo bastante autocontenido para volver a él más tarde como referencia.

1. [Hola, mundo](01-hello-world.md) — crea una aplicación, ejecuta las comprobaciones, agrega tu primera ruta y tu primera prueba.
2. [Conceptos básicos del lenguaje Blood](02-language-basics.md) — sintaxis, tipos, structs, enums, coincidencia de patrones, errores, cadenas, bucles y propiedad.
3. [Estructura del proyecto y efectos](03-project-layout-and-effects.md) — paquetes, `vendor/`, `.env`, servicios/capas, acciones, controladores y cableado de arranque.
4. [Enrutamiento, HTTP y middleware](04-routing-http-middleware.md) — parámetros, grupos, nombres, recursos, redirecciones, peticiones, respuestas, CORS, CSRF y errores.
5. [Vistas, parciales y Tailwind CSS v4](05-views-partials-and-tailwind.md) — plantillas, escapes, diseños, secciones, parciales y reconstrucción del CSS compilado.
6. [Validación, formularios y CSRF](06-validation-forms-csrf.md) — reglas de validación, reglas personalizadas, peticiones de formulario, datos flash y formularios protegidos por CSRF.
7. [Sesiones, autenticación y gates](07-sessions-auth-gates.md) — sesiones, datos flash, inicio/cierre de sesión, sesiones recordadas, `Gate` y hash PBKDF2.
8. [SQL, migraciones y repositorios](08-database-migrations-repositories.md) — capas SQL, migraciones, reversión, esquema, repositorios y transacciones.
9. [Constructor de consultas y relaciones](09-query-builder-relationships.md) — filtros, grupos, agregados, upsert, relaciones estilo Eloquent, carga anticipada, pivotes y morfs.
10. [Servicios, caché, colas, correo, eventos y registro](10-services-cache-queue-mail-events-log.md) — capas de servicio, TTL de caché, colas SQL, correo, cadenas de eventos y destinos de registro.
11. [Pruebas](11-testing.md) — `TestClient`, `TestResponse`, capas explícitas, pruebas de persistencia y `http.call` a nivel de conexión.
12. [Patrones avanzados y publicación](12-advanced-openapi-inertia-deployment.md) — recursos, redirecciones, OpenAPI, helper de Inertia, activos, paginación, configuración de producción y límites.
13. [Despliegue](13-deploy.md) — compila un binario de producción, ejecútalo con systemd y publícalo detrás de Nginx o Apache (proxy inverso con TLS y servicio directo del binario).
14. [Extras de la plataforma](14-platform-extras.md) — límite de peticiones, URLs firmadas, localización, tareas programadas, almacenamiento/subidas, cliente HTTP saliente y fakes, soft deletes, factorías/seeders, comandos de scaffolding y validación de configuración.
15. [Autenticación, cifrado, respuestas resilientes y escala](15-auth-crypto-responses-scale.md) — cifrado AES-GCM y sesiones cifradas, rehash de contraseñas/tokens API/tokens de acción, problem+json/SSE/compresión/ETag/request-id/mantenimiento/páginas de error, métricas/salud, colas, bloqueos/etiquetas de caché, consultas CTE/subconsulta/full-text, route model binding, mailables y notificaciones.
16. [Auditoría externa de seguridad y funcionalidad](16-auditoria-externa-seguridad-funcionalidad.md) — brechas frente a Laravel/Rust/Go y guía paso a paso de verificación externa.
17. [Páginas de demostración interactivas](17-demo-playground.md) — formularios y botones que envían correo, encolan eventos/correos/notificaciones, muestran la configuración efectiva y registran cada acción en el log (se instalan con `laravel_docs`).
18. [Paquetes y administración](18-paquetes-y-admin.md) — framework base vs paquetes opcionales, catálogo/comandos CLI, creación de paquetes personalizados, el centro `/admin/packages`, usuario admin por defecto y actualización de paquetes y framework.

English: [English](../README.md).

## El ciclo diario

```sh
blood check     # type-check and ownership
blood test      # run every test in the workspace
blood lint      # soundness, style, and dead-code checks (keep 0 findings)
blood run       # compile and serve; Ctrl-C to stop
```

Usa `blood map`, `blood show SYMBOL --sig` y `blood guide <topic>` siempre que necesites inspeccionar el framework o la biblioteca estándar. El código fuente del framework se puede leer en `vendor/laravel_bloodline/src/`.

## Convenciones usadas en esta guía

- Los bloques de código son código Blood a menos que estén marcados con un lenguaje como `bash`/`sh`, `env`, `config`, `json`, `xml`, `nginx`, `apache`, `text` o `yaml`; los bloques `blood`/sin etiqueta y los de bash, env, config, nginx, apache/httpd, JSON y XML se resaltan con colores de tokens en el visor `/docs` (otros lenguajes se muestran como código plano escapado).
- `laravel.*` significa un símbolo del paquete del framework (por ejemplo `laravel.Response` o `laravel.SqlRepository`).
- Los archivos bajo `app/` pueden llamar a sus propias funciones sin prefijo; los archivos en `namespace laravel` (como `routes/web.blood` o las pruebas) llaman a los símbolos de la aplicación como `app.*`.
- Blood no tiene imports ni alias de tipos; escribe las rutas completas.
- Los comandos asumen que el ejecutable `blood` está en tu `PATH` (`export PATH="$HOME/.blood/bin:$PATH"` en esta máquina).
