# 07 — Sesiones, autenticación y gates

Este capítulo cubre sesiones del lado del servidor, mensajes flash, inicio y cierre de sesión de usuarios, sesiones recordadas, gates de políticas y hashing de contraseñas con PBKDF2.

## Sesiones

El servicio `laravel.Sessions` almacena datos de clave/valor y datos flash por cookie.

Capa de producción en `public/index.blood`: `Sessions.Database` almacena mapas JSON en la tabla `sessions` (versión de migración 900001, aplicada automáticamente al arrancar) y deriva ids de sesión impredecibles a partir de un secreto CSPRNG por arranque mediante HMAC-SHA256. Las pruebas usan `Sessions.Memory` (en proceso, con la misma derivación de ids con CSPRNG). Ambos requieren que se proporcione `std.sys.Random` (`std.sys.Host` proporciona `Random.Live` en `main`; las pruebas proporcionan `std.sys.Random.Fixed`).

Las cargas de sesión (`values_json` / `flash_json`) se almacenan como cifrado AES-GCM `v1.` porque el `boot_app` del starter llama a `Sessions.use_encryption(settings.app_key)` para las capas de sesión de base de datos y Redis. Mantén `APP_KEY` secreta y estable: rotarla (o activar el cifrado en una app antigua con filas en texto plano) invalida/ignora las cargas de sesión existentes, de modo que los usuarios afectados inician sesiones nuevas. Aun cifradas, prefiere guardar solo referencias/ids en lugar de secretos en los valores de sesión. La base de datos SQLite y sus archivos auxiliares WAL/SHM/journal quedan restringidos a `0600` mediante `harden_sqlite_database` antes de abrirla.

### Configurar una vez al arrancar

```blood
laravel.Sessions.configure(
    settings.session_cookie,       // cookie name, e.g. "laravel_session"
    settings.session_lifetime_ms,  // idle lifetime in milliseconds
    settings.session_secure,       // Secure flag from SESSION_SECURE (true behind HTTPS)
    "Lax",                         // SameSite policy: Lax, Strict, or None
)?
laravel.Sessions.use_encryption(settings.app_key)  // cargas de sesión AES-GCM "v1."
```

`boot_app(settings)` en `app/Services/AppService.blood` llama a esto cuando se construye la capa `AppActions`, activa `Sessions.use_encryption(settings.app_key)` y ejecuta `Sessions.gc(now_ms())` una vez. El helper `start_session` del starter (usado por `begin_web` y los demás helpers de entrada de sesión) también ejecuta `Sessions.gc(now)` antes de `Sessions.begin`, de modo que las sesiones expiradas se recuperan de forma perezosa en las peticiones con sesión sin necesidad de un planificador independiente. `Sessions.Database` aplica su propia migración de esquema automáticamente; `Sessions.Memory` es para pruebas/desarrollo local al proceso (el cifrado es no-op allí).

`now_ms()` en `app/Http/Controllers/WebHelpers.blood` devuelve milisegundos Unix epoch del reloj de pared (`std.sys.Clock.wall()`, acotado a `0` antes de la época), coherente con URLs firmadas, tokens de acción, caducidad de tokens API, TTL de caché y marcas de sesión. Usa `std.perf.now_ns()` solo para duraciones monótonas como ventanas de límite de peticiones o medición de tiempo transcurrido, nunca para expiraciones persistidas.

### Iniciar, usar y confirmar una sesión

```blood
pub fn visit(req: laravel.Request) -> laravel.Response needs { laravel.Sessions, std.sys.Clock } fails { sql.Error } {
    let now: u64 = now_ms()
    let session: laravel.Session = laravel.Sessions.begin(req, now)?

    let visits: str = session.get("visits") ?? "0"
    let count: u64 = std.num.parse_u64(visits) catch {
        std.Malformed { .. } => 0,
        std.Overflow { .. } => 0,
    }
    session.put("visits", "${count + 1}")
    session.flash("flash", "Welcome back!")

    let cookie: laravel.Cookie = laravel.Sessions.commit(session, now)?
    let body: str = "Visits: ${count + 1}"
    laravel.Response.text(200, body).with_cookie(cookie)
}
```

- `Sessions.begin(req, now)` lee la cookie configurada; los ids ausentes o expirados inician una sesión nueva.
- `session.get(key)` lee valores persistentes o los datos flash de la petición actual (`session.flash_value(key)` lee solo flash).
- `session.put(key, value)` persiste; `session.flash(key, value)` hace que un valor sea visible solo en la siguiente petición; `session.pull(key)` lee y elimina; `session.forget(key)` elimina; `session.has(key)` comprueba si existe.
- `Sessions.commit(session, now)` persiste la sesión y devuelve la cookie (rotando/creando un id cuando es necesario). Adjúntala con `Response.with_cookie(cookie)`.
- `session.regenerate()` rota el id al confirmar (inicio de sesión/cambio de privilegios); `session.invalidate()` limpia los datos y rota el id (cierre de sesión).
- Otros helpers: `Sessions.has(id)`, `Sessions.destroy(id)`, `Sessions.gc(now)`, `Sessions.len()`.
- Las cookies usan por defecto `Path=/`, `HttpOnly`, `SameSite=Lax` y el `Max-Age` configurado; `Sessions.configure` controla el nombre, el TTL, `Secure` y `SameSite`. Configura `SESSION_SECURE=true` en `.env` para cualquier despliegue HTTPS (incluido TLS terminado en un proxy); el `boot_app` del starter pasa `settings.session_secure` a `Sessions.configure`.

El helper `WebHelpers.begin_web` del starter envuelve el patrón común: iniciar o reanudar, leer `flash`, confirmar la cookie con commit y derivar el token CSRF a partir del valor de la cookie:

```blood
let session: laravel.Session = laravel.Sessions.begin(req, now)?
let flash: str = session.get("flash") ?? ""
let cookie: laravel.Cookie = laravel.Sessions.commit(session, now)?
let csrf: str = laravel.Csrf.token(settings.app_key, cookie.value)
```

### Cookies firmadas

Para valores que no deben manipularse (preferencias, indicios de recordar), usa `CookieSigner`:

```blood
let signer: laravel.CookieSigner = laravel.CookieSigner.new(settings.app_key)
let signed: str = signer.sign("dark")
assert signer.verify(signed) == .Some("dark")

let response: laravel.Response = laravel.Response.text(200, "ok")
    .with_signed_cookie(signer.clone(), laravel.Cookie.new("prefs", "dark"))
let value: Option<str> = req.signed_cookie(signer, "prefs")
```

La firma detecta manipulaciones pero **no** cifra el valor; no pongas secretos en cookies firmadas.

## Helpers de autenticación

`laravel.Auth` almacena el id numérico del usuario autenticado en la sesión bajo `auth.id`.

```blood
laravel.Auth.login(mut session, user.id)          // stores id, clears remember, regenerates session id
laravel.Auth.login_remember(mut session, user.id) // also sets auth.remember = "1"
laravel.Auth.check(session)                       // bool
laravel.Auth.id(session)                          // Option<u64>
laravel.Auth.remembered(session)                  // bool
laravel.Auth.logout(mut session)                  // invalidates and rotates the session
```

Llama a estas funciones después de `Sessions.begin` y antes de `Sessions.commit`. Al cerrar sesión, lanza un mensaje flash **después** de `Auth.logout` (invalidate limpia las bolsas flash):

```blood
pub fn logout_submit(req: laravel.Request, settings: laravel.AppSettings) -> laravel.Response needs { laravel.Sessions, std.sys.Clock } fails { sql.Error } {
    let now: u64 = now_ms()
    let session: laravel.Session = laravel.Sessions.begin(req, now)?
    laravel.Auth.logout(mut session)
    session.flash("flash", "You have been signed out.")
    let cookie: laravel.Cookie = laravel.Sessions.commit(session, now)?
    laravel.Response.see_other("/").with_cookie(cookie)
}
```

`login_remember` solo registra la bandera de recordar en la sesión; amplía tu propia implementación (por ejemplo, una cookie firmada de larga duración) si necesitas recordar-me más allá del TTL de la sesión.

## Hashing de contraseñas con PBKDF2

`laravel.PasswordHasher` usa PBKDF2-HMAC-SHA256 con sal (600.000 iteraciones, según la recomendación actual de OWASP, y una clave de 32 bytes por defecto):

```blood
fn hash_password(password: str, salt: str) -> str fails { sql.Error } {
    let hasher: laravel.PasswordHasher = laravel.PasswordHasher.new()
    let digest: str = try {
        hasher.hash(password, salt)?
    } catch {
        std.crypto.Pbkdf2Error.InvalidIterations => fail sql.Error.Usage,
        std.crypto.Pbkdf2Error.EmptyOutput => fail sql.Error.Usage,
        std.crypto.Pbkdf2Error.OutputTooLong => fail sql.Error.Usage,
    }
    digest
}

fn verify_password(password: str, salt: str, expected: str) -> bool {
    let hasher: laravel.PasswordHasher = laravel.PasswordHasher.new()
    hasher.verify(password, salt, expected)
}
```

- `hasher.with_iterations(1_000)` acelera las pruebas; mantén el valor predeterminado de 600k (o superior) en producción.
- `verify` es de tiempo constante (`constant_time_eq`) y devuelve `false` ante resúmenes malformados.
- Almacena el resumen junto con la sal (o una sal derivada del esquema como `"app:" + email`). Usa la **misma** construcción de sal al sembrar y al verificar; una discrepancia se comporta como una contraseña incorrecta.
- La criptografía de Blood está en pre-alpha y no auditada; no la uses aún para secretos de producción de alto valor. PBKDF2 soporta `needs_rehash` y migración a SHA-512 (capítulo 15); bcrypt/argon2 no están disponibles.

## Autorización con Gate

`laravel.Gate` es un registro sin estado de políticas indexadas por nombre de habilidad:

```blood
fn manage_project(user_id: u64, resource: str) -> bool {
    if user_id == 1 { return true } // seeded admin
    let expected: str = "owner:$user_id"
    resource == expected
}

fn gate() -> laravel.Gate {
    let g: laravel.Gate = laravel.Gate.new()
    laravel.Gate.define(mut g, "manage", manage_project)
    g
}
```

Comprueba desde un controlador o helper:

```blood
pub fn can_manage(user_id: u64, owner_id: u64) -> bool {
    let resource: str = "owner:$owner_id"
    laravel.Gate.can(gate(), user_id, "manage", resource)
}

// Or with a session (guests and unknown abilities deny):
let allowed: bool = laravel.Gate.check(gate(), session, "manage", resource)
```

Las políticas reciben solo `(user_id, resource)`; codifica el rol o la propiedad en el id de usuario (admin) y en una cadena de recurso (por ejemplo `"owner:7"`). Devuelve páginas `403` o protege las escrituras cuando `can` sea falso. Nunca confíes solo en ocultar botones de la interfaz: aplica la comprobación en el manejador POST.

## Paso a paso: añadir una página de cuenta protegida

1. Crea una tabla/repositorio de usuarios (consulta el [Capítulo 8](08-database-migrations-repositories.md)), o empieza con un usuario admin sembrado.
2. Añade acciones GET/POST de inicio de sesión y una acción POST de cierre de sesión a `Actions.blood`, `AppActions.run` y `routes/web.blood` (recuerda el `_token` CSRF en el formulario).
3. En POST `/login`, valida email/contraseña, busca el usuario por email, llama a `verify_password` y luego a `Auth.login(mut session, user.id)` (o `login_remember` cuando haya una casilla), lanza un mensaje de bienvenida flash y redirige con `see_other("/")`.
4. Añade un helper autenticado:

```blood
pub fn current_user(session: laravel.Session) -> Option<app.User> needs { sql.Db } fails { sql.Error } {
    match laravel.Auth.id(session) {
        .Some(id) => laravel.SqlRepository.find(app.user_repository(), id.to_i64())?,
        .None => .None,
    }
}
```

5. En el manejador POST protegido, comprueba `Auth.id(session)` y `Gate.can(...)`; redirige a `/login` cuando no esté autenticado y muestra una página HTML `403` cuando esté prohibido.
6. Añade pruebas para: redirección de invitado, credenciales no válidas, inicio de sesión correcto y flash, rotación de la cookie de sesión, cierre de sesión, borrado prohibido y borrado permitido para admin. Consulta `skeleton/tests/Feature/app_tests.blood` para el flujo de auth/CSRF del starter.

## Errores comunes

- Olvidar adjuntar la `Cookie` devuelta por `commit` hace que el navegador nunca reciba el id de sesión.
- Llamar a `Auth.login` después de `commit` no hace nada hasta el siguiente commit; muta siempre la sesión antes de confirmar.
- Leer un mensaje flash lo consume solo para la siguiente petición; usa `put` para valores persistentes.
- Los tokens están vinculados al id de la cookie de sesión; tras iniciar o cerrar sesión el id rota, así que las páginas renderizadas después de una redirección usan automáticamente el nuevo token.
- `Gate` deniega por defecto las habilidades desconocidas y a los invitados; construye y define las políticas antes de comprobar.

Siguiente: [Capítulo 8 — SQL, migraciones y repositorios](08-database-migrations-repositories.md).
