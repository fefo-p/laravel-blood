# 03 — Estructura del proyecto y efectos

Este capítulo explica cómo se cablea una aplicación de Laravel Bloodline generada: manifiestos de workspace y paquete, la estructura de `vendor/`, la configuración `.env`, servicios/capas, `AppActions`, controladores y pasos de arranque.

## Paquetes y el directorio vendor

Una aplicación generada contiene una raíz de workspace:

```blood
// workspace.blood
Workspace {
    members: [".", "vendor/*"]
    toolchain: "0.0.30"
    grants: [
        Grant { via: ["http", "schedule"], source: .Blood, caps: [.Clock] }
        Grant { via: ["http", "tls.io"], source: .Blood, caps: [.Fs, .Net] }
        Grant { via: ["sql.sqlite", "bsqlite"], source: .Blood, caps: [.Clock, .Fs, .Random, .Stdio] }
    ]
}
```

- `members: [".", "vendor/*"]` trata la raíz del proyecto como tu paquete de aplicación y a cada directorio inmediato dentro de `vendor/` que tenga un `package.blood` como otro paquete del workspace.
- `toolchain` fija el compilador de Blood (`0.0.30`).
- `grants` aprueba el paso de capacidades para dependencias transitivas (`http` → `schedule`/`tls.io`, `sql.sqlite` → `bsqlite`) y debe indicar un `source` (`.Blood` para el almacén de paquetes o `.Git { url, path? }` para un origen git). Los grants pertenecen a la raíz del workspace (o a un manifiesto de paquete independiente que no es workspace), no a un `package.blood` miembro. Un paquete declarado como `Dep` directo en cualquier manifiesto (por ejemplo `pg`, `crypto` o `tls`, que `public/index.blood` usa directamente) lleva sus capacidades en esa arista `Dep` y no debe aparecer también en un `Grant` raíz.

El manifiesto del paquete de aplicación en la raíz del proyecto:

```blood
// package.blood
Package {
    name: "app"
    version: "0.1.0"
    entry: "laravel.main"
    caps: [.Clock, .Env, .Fs, .Net, .Process, .Random, .Scheduler, .Stdio]
    test_caps: [.Env]
    deps: [
        Dep {
            name: "laravel_bloodline"
            source: .Path { path: "./vendor/laravel_bloodline" }
            caps: [.Clock, .Env, .Fs, .Net, .Process, .Random, .Scheduler, .Stdio]
        }
        Dep { name: "http", source: .Blood, caps: [.Clock, .Fs, .Net, .Process, .Random, .Scheduler] }
        Dep { name: "sql", source: .Blood, caps: [.Clock] }
        Dep { name: "sql.sqlite", source: .Blood, caps: [.Clock, .Fs, .Random, .Stdio] }
        Dep { name: "sql.pg", source: .Blood, caps: [.Clock, .Fs, .Net, .Random] }
        Dep { name: "pg", source: .Blood, caps: [.Clock, .Fs, .Net, .Random] }
        Dep { name: "crypto", source: .Blood }
        Dep { name: "tls", source: .Blood, caps: [.Fs] }
    ]
}
```

- `entry` nombra el programa predeterminado (`laravel.main` en `public/index.blood`).
- `caps` limita el acceso al host que tu paquete puede proporcionar/usar; `test_caps` lo amplía para pruebas que necesitan persistencia en el sistema de archivos local (`TempDir`, `SystemFs`, `SystemEnv`).
- `deps` enumera cada paquete que esta aplicación referencia directamente. Blood 0.0.30 rechaza referencias a paquetes no declarados, así que los archivos de la aplicación que usan `http.*`, `sql.*`, `sql.sqlite.*`, `sql.pg.*`, `pg.*`, `crypto.*` o `tls.*` deben listar esos paquetes aquí aunque `laravel_bloodline` también dependa de ellos. `.Path` apunta a un miembro del workspace; `.Blood` extrae una dependencia externa de biblioteca estándar/paquete fijada en `package.lock`.
- El paquete del framework declara por sí mismo las dependencias externas de Blood (`http`, `sql`, `sql.sqlite`, `sql.pg`, `config`) y sus `caps` más restringidas.
- `package.lock` fija esas dependencias externas (14 con `crypto`). Mantenlo en el control de versiones y ejecuta `blood pkg lock` después de cambiar los manifiestos.
- `sql.sqlite.Memory`/`sql.sqlite.Open` necesitan `std.sys.Random` (lo proporciona `std.sys.Host` en tiempo de ejecución; agrega `std.sys.Random.Fixed` a los ámbitos de prueba con SQLite). El pool `sql.pg` de PostgreSQL necesita `crypto.Crypto` y `tls.Tls`: `public/index.blood` envuelve `main` en `provide { std.sys.Host, crypto.Unaudited, tls.Unaudited }` (puedes cambiar a capas auditadas o `tls.Disabled` para fallar cerrado).

El framework base vive en `vendor/laravel_bloodline/`:

```text
vendor/
  laravel_bloodline/
    package.blood        # name: "laravel_bloodline", namespace laravel sources
    src/
      application.blood  # Application, Actions, HandlerError
      routing.blood      # Router, resources, redirects
      http.blood         # Request, Response, Input, Cookie
      packages.blood     # catálogo y gestor de paquetes
      package_source.blood # proveedor de fuente de release (Git/Directory/None)
      ...
```

La aplicación base generada instala solo `laravel_bloodline`; los paquetes opcionales first-party se instalan bajo demanda en `vendor/<paquete>/` (por ejemplo `laravel_docs` con su dependencia `laravel_markdown`, `laravel_ai`, `laravel_graphql`, `laravel_aws`, ...). El gestor de paquetes agrega la dependencia `.Path` correspondiente a `package.blood`, aplica los archivos `overlay/` del paquete, copia docs cuando está declarado y regenera `app/InstalledPackages.blood`. Mencionar un paquete en el código sin una entrada en `deps`/`test_deps` hace fallar `blood check` con `rejected undeclared_dep`. Consulta el [Capítulo 18](18-paquetes-y-admin.md) para el catálogo y los flujos admin/CLI.

### Agregar un paquete futuro

Para agregar un paquete (por ejemplo un paquete interno de facturación), crea `vendor/acme_billing/` con su propio `package.blood` (consulta el [Capítulo 18](18-paquetes-y-admin.md#crear-un-paquete-personalizado) para el recorrido completo de paquetes personalizados):

```blood
// vendor/acme_billing/package.blood
Package {
    name: "acme_billing"
    version: "0.1.0"
    caps: [.Clock, .Fs]
}
```

Coloca sus fuentes bajo `vendor/acme_billing/src/` usando **su propio espacio de nombres**, por ejemplo:

```blood
// vendor/acme_billing/src/ledger.blood
namespace acme.billing

pub fn total_label(cents: i64) -> str {
    "Total: $cents cents"
}
```

Luego agrega la dependencia al manifiesto de la aplicación y úsala por espacio de nombres completo:

```blood
// package.blood — add inside deps:
Dep {
    name: "acme_billing"
    source: .Path { path: "./vendor/acme_billing" }
    caps: [.Clock, .Fs]
}
```

```blood
// app/Http/Controllers/HomeController.blood
let label: str = acme.billing.total_label(1200)
```

Ejecuta `blood check` después de agregar la dependencia. El comodín del workspace `vendor/*` mantiene el paquete en el workspace; cada paquete de vendor conserva su propio espacio de nombres para que nunca colisionen. El framework mismo usa `namespace laravel`; tu código de aplicación usa `namespace app`.

## Configuración con `.env`

`config/app.blood` define `AppSettings` y `config_keys()`:

```blood
pub const APP_KEY_PLACEHOLDER: str = "laravel-bloodline-dev-key-change-me"

@derive(Eq, Show)
pub struct AppSettings {
    pub app_name: str = "Laravel Bloodline App",
    pub app_env: str = "local",
    pub app_version: str = "1.0.0",
    pub framework_version: str = "unknown",
    pub debug: bool = false,
    pub app_key: str = APP_KEY_PLACEHOLDER,
    pub session_cookie: str = "laravel_session",
    pub session_lifetime_ms: u64 = 86_400_000,
    pub session_secure: bool = false,
    pub cors_allowed_origins: Vec<str> = [],
}
```

`public/index.blood` carga `.env` en cada inicio, valida la clave de la aplicación antes de abrir la base de datos y endurece los archivos SQLite antes de `sql.sqlite.Open`:

```blood
let base_config: laravel.Config = laravel.Config.load(".env", config_keys())?
let env_name: str = base_config.get("APP_ENV", "local")
let config: laravel.Config = laravel.Config.load_cascade(".env", env_name, config_keys())?
let settings: laravel.AppSettings = laravel.AppSettings.from_config(config)
settings.framework_version = load_framework_version()
laravel.validate_app_settings(settings)?
harden_sqlite_database(db_path)?
```

`APP_VERSION` define la versión de la app que se muestra junto al nombre en el pie de página y usa `1.0.0` por defecto cuando falta o está vacía; `framework_version` se carga al arrancar con `load_framework_version()` desde `vendor/laravel_bloodline/package.blood`, así el pie de página muestra la versión instalada del framework. `config_keys()` lista todas las claves de entorno que lee la app inicial (aplicación, sesión, rate limiting, base de datos, correo, Redis, AWS y broadcast); consulta `.env.example`. Las claves faltantes usan los valores predeterminados en `config/app.blood` y `config/database.blood`; los valores inválidos vuelven de forma segura a los predeterminados desde los getters tipados. Fuera de `local`/`testing` el arranque también exige `SESSION_SECURE=true` y un `SESSION_SAME_SITE` válido (`Strict`, `Lax` o `None`).

`APP_DEBUG` solo se respeta cuando `APP_ENV` es `local` o `testing` (`debug_enabled` en `config/app.blood`); cualquier otro entorno fuerza el modo de depuración desactivado, y `build_app_with` aplica la misma restricción al construir la aplicación.

`APP_TRUSTED_PROXIES` es una lista separada por comas de IPs/CIDR de proxies de confianza para cabeceras de IP reenviada al limitar peticiones, `RATE_LIMITER` selecciona `cache` del starter (base de datos mediante `RateLimiter.Cache`, por defecto) o `redis` (`RateLimiter.Redis`), y `HTTP_WORKERS` fija el tamaño del pool acotado de workers HTTP (`0` = automático). `APP_KEY` se valida con `validate_app_key` tanto en `main` como en `boot_app`/`boot_demo`: fuera de `APP_ENV` `local`/`testing`, se rechaza (`laravel.ConfigError`) un valor vacío, el marcador inicial/de Helix, un valor `base64:` inválido, una clave con menos de 32 bytes de material de clave o una clave repetitiva trivial. Genera una clave de producción con `laravel-blood -k .` u `openssl rand -base64 32` (opcionalmente con el prefijo `base64:`). `CORS_ALLOWED_ORIGINS` es una lista separada por comas de orígenes exactos (`parse_cors_origins`) montada solo en el grupo de middleware `api`; vacía deniega todas las peticiones de origen cruzado. `docs_enabled` limita el visor `/docs` incluido a `local`/`testing`, y `harden_sqlite_database` crea previamente los archivos de base de datos SQLite faltantes (y aplica `chmod` a los archivos principales/auxiliares existentes) a `0600` antes de que SQLite los abra.

Precedencia: valor de respaldo del getter → archivo `.env` → variables de entorno reales del proceso para las claves en `config_keys()` → `Config.with_override` explícito. Ejemplo:

```sh
APP_PORT=9000 APP_DEBUG=true blood run
```

`.env` se lee de nuevo en cada inicio de `blood run`, así que reinicia después de editarlo. Nunca hagas commit de `.env` (está ignorado); documenta las claves nuevas en `.env.example`.

## Servicios y capas

Las capacidades del framework son **servicios** de Blood con **capas** intercambiables:

```blood
service Sessions {
    fn configure(cookie_name: str, ttl_ms: u64, cookie_secure: bool, same_site: str) fails { sql.Error }
    fn begin(req: Request, now_ms: u64) -> Session fails { sql.Error }
    fn commit(session: Session, now_ms: u64) -> Cookie fails { sql.Error }
    // ...
}
```

Producción cablea capas respaldadas por base de datos en `public/index.blood`:

```blood
provide { std.sys.Host, crypto.Unaudited, tls.Unaudited } {
    provide {
        sql.sqlite.Open(db_path, .{}),
        laravel.Sessions.Database,
        laravel.CacheStore.Database,
        laravel.Log.File("storage/logs/laravel.log"),
        laravel.Mail.Smtp(laravel.SmtpConfig.from_config(config)),
        laravel.RateLimiter.Memory,
        app.AppActions(settings.clone()),
        app.Http(settings.clone()),
    } {
        app.serve_app(config, settings, connection)?
    }
}
```

Las pruebas cablean capas rápidas en memoria:

```blood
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
} { /* ... */ }
```

Reglas clave:

- `provide { L1, L2, ... } { body }` construye las capas una vez para el ámbito y las desmonta en orden inverso. Las capas `.Memory` con estado viven durante ese ámbito (un proceso o una prueba).
- Una capa puede declarar `needs { OtherService }` (dependencias ordenadas automáticamente), `fails`, pasos `let` de arranque y `defer`/`errdefer`.
- `std.sys.Host` es el host de la máquina que se usa en las raíces del programa (`main`): suministra Stdio, Clock, Random, Fs, Env, Net, etc. Solo las raíces `pub fn main()` pueden proporcionarlo.
- Una función que usa un servicio declara `needs { Service }` y propaga `fails { sql.Error }` (o maneja errores con `try`/`catch`/`??`). Los controladores de aplicación ordinarios usan `needs { laravel.Sessions }`, etc.

Consulta el [Capítulo 10](10-services-cache-queue-mail-events-log.md) para las operaciones de cada servicio.

## Acciones, controladores y el kernel

Como los punteros a funciones manejadoras simples no pueden llamar servicios, las rutas conscientes de servicios usan **ids de acción** explícitos:

```blood
// app/Http/Actions.blood
namespace app

pub const ACTION_HOME: u32 = 1
pub const ACTION_HEALTH: u32 = 2
pub const ACTION_ASSET_CSS: u32 = 3
```

Las rutas registran los ids dentro de un grupo de middleware:

```blood
// routes/web.blood
web.get_action("/", app.ACTION_HOME)
web.name("home")
web.get_action("/health", app.ACTION_HEALTH)
web.name("health")
```

La capa `AppActions` implementa `laravel.Actions` y despacha los ids a funciones de controlador:

```blood
// app/Http/Kernel.blood
namespace app

pub layer AppActions(move settings: laravel.AppSettings): laravel.Actions needs { sql.Db, laravel.Sessions } fails { sql.Error } {
    let booted: () = boot_app(settings)?

    fn run(action: u32, req: laravel.Request) -> laravel.Response fails { laravel.HandlerError } {
        let result: Result<laravel.Response, sql.Error> = try {
            .Ok(match action {
                ACTION_HOME => home(req, settings)?,
                ACTION_HEALTH => health(),
                ACTION_ASSET_CSS => asset_css(),
                _ => laravel.error_response(req, 404, "Not Found"),
            })
        } catch { e => .Err(e) }
        match result {
            .Ok(response) => response,
            .Err(error) => fail laravel.HandlerError { status: 500, message: "Database error: $error" },
        }
    }
}
```

La capa `Http` adapta la aplicación a un servidor HTTP real:

```blood
pub layer Http(move settings: laravel.AppSettings): http.App needs { laravel.Actions, laravel.Log } {
    let app: laravel.Application<()> = laravel.build_app_with(settings)

    fn routes(mut b: http.RouterBuilder) fails { http.RouteConflict } {
        laravel.register_catch_all(mut b)?
    }

    fn handle(mut raw: http.Request) -> http.Response {
        let req: laravel.Request = laravel.Request.from_http(raw)
        let res: laravel.Response = app.dispatch(req, ())
        res.to_http()
    }
}
```

`Application.dispatch` ejecuta el enrutamiento, el middleware global y de grupo, la acción, la conversión/registro de errores y el registro de peticiones. `HandlerError` lleva un estado/mensaje; los mensajes 4xx se muestran, los mensajes 5xx se registran mediante `Log.error` y se ocultan a menos que `APP_DEBUG=true` en `local`/`testing` (o `with_debug(true)`). El `Application.handle` simple omite `Actions` y responde a las rutas de acción con `500 Action route requires Application.dispatch`.

Paso de arranque: `boot_app(settings)` en `app/Services/AppService.blood` ejecuta las migraciones pendientes, configura `Sessions` y activa el cifrado de cargas de sesión una vez por construcción de capa:

```blood
pub fn boot_app(settings: laravel.AppSettings) -> () needs { sql.Db, laravel.Sessions, std.sys.Clock } fails { sql.Error } {
    let _applied: u64 = laravel.Migrator.up(migrations())?
    laravel.Sessions.configure(settings.session_cookie, settings.session_lifetime_ms, false, "Lax")?
    laravel.Sessions.use_encryption(settings.app_key)
}
```

Los pasos `let` de capa deben llamar directamente con el parámetro de la capa (no `settings.clone()` dentro del paso de arranque); los constructores de `provide { ... }` pueden usar `.clone()`.

## Agregar una página consciente de servicios, paso a paso

1. Agrega `pub const ACTION_ABOUT: u32 = 4` en `app/Http/Actions.blood`.
2. Crea `app/Http/Controllers/AboutController.blood`:

```blood
namespace app

pub fn about_page(req: laravel.Request, settings: laravel.AppSettings) -> laravel.Response needs { laravel.Sessions } fails { sql.Error } {
    let ctx: WebContext = begin_web(req, settings)?
    let content: str = "<div class=\"rounded-2xl border border-slate-200 bg-white p-8 shadow-sm dark:border-slate-800 dark:bg-slate-900\"><h1 class=\"text-2xl font-bold\">About Laravel Bloodline</h1><p class=\"mt-2 text-slate-600 dark:text-slate-400\">Built with Laravel Bloodline.</p></div>"
    let shell: laravel.ShellPage = laravel.ShellPage {
        title: "About",
        content,
        flash: ctx.flash,
        csrf: ctx.csrf,
    }
    let page: str = laravel.render_shell(settings, shell)
    laravel.Response.html(200, page).with_cookie(ctx.cookie)
}
```

Renderiza una vista real en `resources/views/about.blood` cuando llegues al [Capítulo 5](05-views-partials-and-tailwind.md).

3. Llámala desde `AppActions.run` con `ACTION_ABOUT => about_page(req, settings)?,`.
4. Registra la ruta en `routes/web.blood`: `web.get_action("/about", app.ACTION_ABOUT)` y `web.name("about")`.
5. Agrega una prueba en `tests/Feature/app_tests.blood` usando `client.get(application, "/about")` y `assert res.see("About")`.
6. Ejecuta `blood check`, `blood test`, `blood lint` y `blood run`.

Si tu nuevo controlador necesita un servicio (por ejemplo `laravel.CacheStore`), agrégalo al `needs { ... }` de la función, al `needs { ... }` de `AppActions` y a cada bloque `provide` que construya `AppActions` (producción `public/index.blood` y pruebas).

Siguiente: [Capítulo 4 — Enrutamiento, HTTP y middleware](04-routing-http-middleware.md).
