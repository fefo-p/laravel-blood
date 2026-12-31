# 01 — Hola, mundo

En este capítulo crearás un proyecto de Laravel Bloodline, ejecutarás las comprobaciones, cambiarás la página de inicio, agregarás una ruta que salude a un visitante por su nombre y escribirás tu primera prueba.

## Paso 1 — Crear la aplicación

Desde un directorio donde el ejecutable `laravel-blood` esté disponible:

```sh
./laravel-blood my-app
cd my-app
```

El generador crea un esqueleto de aplicación completo, copia el framework en `vendor/laravel_bloodline/` y el visor Markdown en `vendor/laravel_markdown/`, agrega `workspace.blood`, `package.blood`, `.env.example` y este directorio `docs/`. Se niega a sobrescribir un directorio de destino no vacío.

El instalador crea automáticamente `.env` a partir de `.env.example`:

- `APP_NAME` se deriva del nombre del directorio de destino (`my-app` pasa a ser `APP_NAME="My App"`).
- Se genera y escribe automáticamente en `.env` una nueva `APP_KEY=base64:...` (32 bytes aleatorios).
- No se necesita `cp .env.example .env` manual ni generar una clave para iniciar una nueva aplicación.

También escribe `herd.yml` en la raíz del proyecto con `name` igual al directorio de instalación (`my-app`), `php: '8.5'` y una sección `app_server` que inicia `blood run` con `APP_HOST=127.0.0.1` y `APP_PORT` igual al puerto que asigna Herd. En Laravel Herd con soporte de app-server (Herd 2.3+), la aplicación se puede servir en `http://my-app.test` y Herd la inicia o detiene bajo demanda.

Banderas opcionales útiles:

```sh
./laravel-blood -v               # print installer/framework version (same as --version)
./laravel-blood -k my-app        # accepted on install; also used to rotate keys on existing apps
./laravel-blood --update         # from an app root: update all app files to the latest version
./laravel-blood --update 0.35.4  # from an app root: update to a specific version
```

`-k`/`--generate-key` genera 32 bytes aleatorios codificados como `APP_KEY=base64:...`. En una instalación nueva, la clave de marcador de `.env.example` se reemplaza automáticamente. Si el `.env` de una aplicación existente ya tiene una `APP_KEY` real, ejecutar `laravel-blood -k <existing-app-dir>` muestra una advertencia con el valor actual y pregunta si se debe reemplazar (`[y/N]`); responde `y` o `yes` para reemplazarla; de lo contrario, conserva el valor existente y no reescribe los archivos fuente.

Desde la raíz de una aplicación existente, `laravel-blood --update [version]` actualiza cada archivo generado (esqueleto de la aplicación, framework y visor Markdown incluidos en vendor, `docs/`, `.env.example` y `package.lock`) a la última versión, o a `version` cuando se pasa una `X.Y.Z` válida (o `vX.Y.Z`). Si algún archivo existente se fuera a sobrescribir con contenidos diferentes, imprime la lista de archivos modificados y pregunta `Overwrite these files and update? [y/N]` antes de escribir nada; responde `y`/`yes` para continuar o cualquier otra cosa para cancelar. `.env` se conserva.

Si trabajas desde el propio repositorio de Laravel Bloodline, compila el ejecutable una vez:

```sh
blood build cli.main -o laravel-blood
./laravel-blood /tmp/my-app
```

## Paso 2 — Ejecutar las comprobaciones

```sh
blood check
blood test
blood lint
```

`blood check` verifica tipos y propiedad; `blood test` ejecuta la prueba de característica inicial; `blood lint` debería imprimir `ok: 0 lint findings`. La primera comprobación puede compilar dependencias; las ejecuciones posteriores son incrementales.

## Paso 3 — Iniciar el servidor

```sh
blood run
```

Abre <http://127.0.0.1:8080/> en un navegador. Deberías ver la página de inicio del esqueleto que dice **Hello, world.** con un conmutador claro/oscuro. Prueba el endpoint de salud:

```sh
curl -s http://127.0.0.1:8080/health
curl -s http://127.0.0.1:8080/api/health
```

Ambos devuelven JSON como `{"status":"ok"}`.

La página de inicio del esqueleto también tiene acciones **Iniciar sesión** y **Crear una cuenta** (además de enlaces **Iniciar sesión** y **Registrarse** en la cabecera) que apuntan a los formularios de autenticación del starter en `/login` y `/register`; una vez iniciada la sesión, la cabecera y la página de inicio cambian a **Account** y **Sign out**. También tiene un botón **Read the docs** en `local` y `testing`. Este botón enlaza a `/docs`, que redirige a `/docs/README.md`; los capítulos de la guía se sirven desde el directorio `docs/` incluido en `/docs/{file}` (por ejemplo `/docs/01-hello-world.md`) y las traducciones al español en `/docs/es/{file}` como HTML con estilo renderizado por el paquete visor `laravel_markdown` predeterminado (`vendor/laravel_markdown/`, `namespace markdown`). Los enlaces Markdown entre capítulos (`01-hello-world.md`, `02-language-basics.md`, ...) funcionan en el navegador, la barra del visor cambia entre English y Español, los encabezados reciben ids de ancla para enlaces de fragmento, y los bloques de código cercados de Blood, bash/sh, env, config, nginx, apache, JSON y XML se resaltan con colores de tokens para que los ejemplos destaquen en el visor. Las URL de los enlaces se comprueban por esquema (`http:`, `https:`, `mailto:` o rutas/fragmentos relativos; los esquemas inseguros se muestran como texto plano). Fuera de `local`/`testing` las rutas `/docs` no se registran, el visor responde `404` y la página de inicio oculta el enlace a la documentación.

`blood run` carga `.env` en cada inicio (si el archivo existe; de lo contrario se aplican los valores predeterminados), se niega a arrancar cuando `APP_KEY` falta, sigue siendo el marcador, tiene menos de 32 bytes o es trivialmente débil fuera de `local`/`testing` (genéralo con `laravel-blood -k .` u `openssl rand -base64 32`), selecciona la base de datos desde `DB_CONNECTION` (`sqlite` por defecto, archivo `database.db`), restringe los archivos de base de datos SQLite y sus archivos auxiliares a `0600`, ejecuta las migraciones pendientes, configura las sesiones y se enlaza a `APP_HOST:APP_PORT`. Detenlo con `Ctrl-C`.

## Paso 4 — Cambiar la página de inicio

Abre `resources/views/home.blood`. La función `home_content` devuelve el HTML para `/`. Cambia el texto del encabezado:

```blood
<h1 class="mt-5 text-4xl font-black tracking-tight text-slate-900 dark:text-white sm:text-5xl">Hello, Blood.</h1>
```

Reinicia `blood run`, actualiza la página y recarga el navegador. El diseño (`resources/views/layout.blood`) envuelve este contenido con los parciales de encabezado/pie y el CSS de Tailwind compilado en `/assets/app.css`.

Si agregas nuevas clases de utilidad de Tailwind, vuelve a compilar la hoja de estilos compilada más adelante (consulta el [Capítulo 5](05-views-partials-and-tailwind.md#reconstruir-el-css-compilado)); las clases existentes funcionan de inmediato.

## Paso 5 — Agregar una ruta con un parámetro

Las rutas viven en `routes/web.blood` dentro del grupo de middleware `web`:

```blood
pub fn register_web_routes(mut application: laravel.Application<()>, settings: AppSettings) {
    application.with_group("web", |mut web: laravel.Router<()>| {
        web.get_action("/", app.ACTION_HOME)
        web.name("home")
        web.get_action("/health", app.ACTION_HEALTH)
        web.name("health")
        web.get_action("/assets/app.css", app.ACTION_ASSET_CSS)
        web.name("assets.css")
        // The starter registers /docs and /docs/{file} only when docs_enabled(settings.app_env).

        // Add a plain handler route:
        web.get("/hello/{name?}", hello_name)
        web.name("hello")
    })
}

pub fn hello_name(req: laravel.Request, _state: ()) -> laravel.Response {
    let name: str = req.param("name") ?? "world"
    let escaped: str = laravel.escape_html(name)
    let body: str = "Hello, $escaped!"
    laravel.Response.text(200, body)
}
```

Notas:

- Un manejador de ruta simple tiene la firma `fn(Request, S) -> Response` y no puede usar servicios como `sql.Db`. Para trabajo con base de datos o sesiones, usa una ruta de acción (`*_action`) despachada a través de `AppActions` (consulta el [Capítulo 3](03-project-layout-and-effects.md#acciones-controladores-y-el-kernel)).
- `req.param("name")` devuelve `Option<str>`; `?? "world"` proporciona un valor de respaldo.
- Nunca coloques texto no confiable directamente en HTML o encabezados. Aquí usamos `escape_html` también para una respuesta de texto plano; para JSON usa `Response.json`.

Pruébalo:

```sh
curl -s http://127.0.0.1:8080/hello/Ada
curl -s http://127.0.0.1:8080/hello/%3Cscript%3E
```

Los valores de ruta codificados en porcentaje se decodifican antes de `req.param`, y la segunda respuesta renderiza `&lt;script&gt;` en lugar de ejecutar marcado.

## Paso 6 — Agregar una prueba

Abre `tests/Feature/app_tests.blood` y agrega un segundo bloque de prueba:

```blood
test "hello route greets the visitor and escapes names" {
    provide {
        std.sys.Clock.Fixed,
        std.sys.Random.Fixed,
        sql.sqlite.Memory,
        laravel.Sessions.Memory,
        laravel.CacheStore.Memory,
        laravel.Mail.Memory,
        laravel.Log.Memory,
        app.AppActions(AppSettings.default()),
        app.Http(AppSettings.default()),
    } {
        let application: laravel.Application<()> = laravel.build_app()
        let client: laravel.TestClient = laravel.TestClient.new()

        let res: laravel.TestResponse = client.get(application, "/hello/Ada")
        assert res.status_is(200)
        assert res.see("Hello, Ada!")

        let escaped: laravel.TestResponse = client.get(application, "/hello/%3Cscript%3E")
        assert escaped.see("Hello, &lt;script&gt;!")
    }
}
```

Ejecuta `blood test` de nuevo. Las pruebas usan `provide` para cablear capas explícitas (`Clock.Fixed`, `Random.Fixed`, SQL/sesiones/caché/correo/registro en memoria, `AppActions` y `Http` para comprobaciones a nivel de conexión). Aprenderás cada pieza en capítulos posteriores.

## Paso 7 — Mirar `.env`

Copia la plantilla para crear la configuración local:

```sh
# `.env` was already created by the installer; edit it as needed (or reset it with `cp .env.example .env`)
```

Edita `.env` y reinicia `blood run` para cambiar `APP_NAME`, `APP_ENV`, `APP_DEBUG`, `APP_PORT`, la configuración de sesiones, `CORS_ALLOWED_ORIGINS`, el controlador de base de datos, el envío de correo o la configuración de autenticación. El correo usa `MAIL_MAILER=log` por defecto en `local`/`testing` (los correos se escriben en `storage/logs/laravel.log`) y `smtp` fuera de ahí; el registro envía un enlace de verificación de email y `REQUIRE_EMAIL_VERIFICATION=true` bloquea el inicio de sesión hasta verificar el email (`/email/verify/resend` envía un enlace nuevo). Las variables de entorno del proceso anulan `.env` para las claves enumeradas en `config_keys()`:

```sh
APP_PORT=9000 APP_NAME="Demo Night" blood run
```

Nunca hagas commit de `.env`; está ignorado por `.gitignore`.

## Solución de problemas

- **`unbound_name`** — revisa la ortografía, los espacios de nombres (`namespace app` vs `namespace laravel`) y si olvidaste prefijar un símbolo de la aplicación con `app.` desde un archivo `namespace laravel`.
- **`untyped_literal`** — anota la vinculación (`let n: u64 = 1`) o agrega un sufijo al literal (`1u64`).
- **`moved_read_param`** — los parámetros son préstamos de solo lectura; agrega `mut`/`move` en la firma de la función y en el sitio de llamada, o usa `.clone()` cuando realmente se necesite un valor propio (consulta el [Capítulo 2](02-language-basics.md#propiedad-en-una-p-gina)).
- **Proveedor faltante** — las pruebas y los helpers deben proporcionar cada capa de servicio que usan; los errores nombran el servicio faltante.
- **Errores de base de datos** — restablece la base de datos inicial con `rm -f database.db*`.

Siguiente: [Capítulo 2 — Conceptos básicos del lenguaje Blood](02-language-basics.md).
