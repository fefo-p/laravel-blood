# 18 — Paquetes y administración

Laravel Bloodline está dividido en un **framework base** y **paquetes opcionales first-party**. Una
aplicación nueva arranca con autenticación local, base de datos/migraciones, correo, colas, caché,
eventos, notificaciones, broadcast y un centro de paquetes admin; features como visor de
documentación, helpers OAuth/2FA, IA, búsqueda, GraphQL, documentos, charts, frontend, OpenAPI,
browser testing, observabilidad y adaptadores AWS/datos se instalan bajo demanda.

## Primera instalación, paso a paso

```sh
# 1. Toolchain de Blood
curl -fsSLO https://github.com/anomalyco/blood/raw/HEAD/tools/install/install.sh
sh install.sh
export PATH="$HOME/.blood/bin:$PATH"

# 2. Ejecutable laravel-blood
curl -fsSL https://raw.githubusercontent.com/fefo-p/laravel-blood/main/scripts/install-laravel-blood.sh | sh
export PATH="$HOME/.local/bin:$PATH"

# 3. Crear una aplicación base (opcionalmente con paquetes)
laravel-blood my-app                      # solo base
laravel-blood my-app --with laravel_docs  # incluir docs al crear
cd my-app

# 4. Verificar, probar, lint y ejecutar
blood check
blood test
blood lint
blood run          # http://127.0.0.1:8080/
```

La instalación base copia `skeleton/`, el paquete framework `laravel_bloodline` y `package.lock`.
No copia paquetes opcionales ni `docs/`. Agrega paquetes al crear con `--with <pkg>` (repetible o
lista separada por comas) o luego desde la CLI o el centro admin.

## Catálogo de paquetes

El framework incluye un catálogo en `laravel.package_catalog()`:

| Paquete | Propósito | Requiere |
| --- | --- | --- |
| `laravel_markdown` | Renderizador Markdown | — |
| `laravel_docs` | Visor `/docs`, demos y contenido de la guía | `laravel_markdown` |
| `laravel_calendar` | Eventos recurrentes, vista mensual GUI en `/calendar` y API JSON en `/api/calendar` | — |
| `laravel_auth_oauth` | OAuth 2.0 + PKCE y helpers OIDC | — |
| `laravel_auth_two_factor` | TOTP, códigos de recuperación, WebAuthn/passkeys | — |
| `laravel_ai` | Cliente LLM agnóstico de proveedor (chat/embeddings/SSE) | — |
| `laravel_search` | Índice en memoria + driver HTTP Meilisearch | — |
| `laravel_graphql` | Parser/ejecutor/handler HTTP GraphQL schema-first | — |
| `laravel_documents` | Generación PDF, CSV, XLSX y DOCX | — |
| `laravel_charts` | Charts SVG accesibles renderizados en servidor | — |
| `laravel_frontend` | Adaptador estilo Inertia + UI kit accesible | — |
| `laravel_openapi` | Emisión OpenAPI 3.1 desde las rutas | — |
| `laravel_browser_testing` | Inspección HTML + adaptadores Playwright/WebDriver | — |
| `laravel_observability` | Métricas Prometheus, panel debug, Sentry/APM | — |
| `laravel_aws` | Disco S3 y cliente/cola SQS firmados con SigV4 | — |
| `laravel_data_adapters` | Adaptadores document-store y message-broker | — |

## Comandos CLI de paquetes

Desde la raíz de una aplicación:

```sh
laravel-blood package:list                    # instalados y disponibles del catálogo
laravel-blood package:install laravel_docs    # instala paquete + dependencias faltantes
laravel-blood package:update                  # actualiza todos los paquetes instalados
laravel-blood package:update laravel_docs     # actualiza un paquete
laravel-blood --update [version]              # actualiza framework base + paquetes instalados
```

El gestor copia `packages/<id>/package.blood` y `src/` en `vendor/<id>/`, aplica
`packages/<id>/overlay/` en la raíz de la app (por ejemplo rutas/controladores/tests de docs),
copia `docs/` cuando el paquete lo declara, agrega dependencias `.Path` a `package.blood` y
regenera `app/InstalledPackages.blood`. No edites `app/InstalledPackages.blood` a mano. Reinicia
`blood run` luego de instalar, actualizar o quitar paquetes.

La actualización de paquetes sobrescribe archivos de vendor y aplica cambios upstream a archivos
overlay/docs sin modificar, pero preserva `.env` y archivos overlay/docs modificados localmente. El
gestor registra las líneas base upstream en `vendor/<id>/overlay.lock` y `vendor/<id>/docs.lock`;
las entradas opcionales de `packages/<id>/legacy.lock` permiten reemplazar con seguridad archivos sin
modificar de versiones anteriores. Para probar contra un checkout local en lugar de GitHub, define
`LARAVEL_BLOOD_SOURCE=/ruta/a/laravel-blood` (sirve para instalación, actualización, comandos CLI de
paquetes y la fuente del centro admin).

## Crear un paquete personalizado

El catálogo en `laravel.package_catalog()` cubre los paquetes opcionales first-party administrados
por la CLI y `/admin/packages`. También puedes crear tu propio paquete para una aplicación (por
ejemplo un módulo interno de facturación o reportes). Los paquetes personalizados son miembros
normales del workspace Blood ubicados en `vendor/<id>/` con su propio `package.blood` y namespace;
el workspace inicial ya incluye `members: [".", "vendor/*"]`, así que no hace falta modificar el
workspace.

### 1. Crear el directorio y el manifiesto del paquete

```text
my-app/vendor/acme_billing/
  package.blood
  src/
    ledger.blood
  tests/
    billing_tests.blood   # pruebas opcionales del paquete
```

```blood
// vendor/acme_billing/package.blood
Package {
    name: "acme_billing"
    version: "0.1.0"
    caps: [.Clock, .Fs]
}
```

Usa un nombre de paquete único en minúsculas, mantén las fuentes bajo `src/`, dale su propio
namespace (por ejemplo `namespace acme.billing`) y declara solo las capacidades que necesita (`caps`).

### 2. Agregar el código fuente del paquete

```blood
// vendor/acme_billing/src/ledger.blood
namespace acme.billing

pub fn total_label(cents: i64) -> str {
    "Total: $cents cents"
}
```

### 3. Agregar la dependencia al manifiesto de la aplicación

Agrega una entrada de dependencia `.Path` dentro de `deps` en el `package.blood` de la app (usa la
misma lista de capacidades que el manifiesto del paquete):

```blood
Dep {
    name: "acme_billing"
    source: .Path { path: "./vendor/acme_billing" }
    caps: [.Clock, .Fs]
}
```

Si el paquete depende de otros paquetes Blood, decláralos en su manifiesto y pasa las capacidades
necesarias en la arista de dependencia. El código de la aplicación lo llama mediante su namespace
completo (Blood no tiene imports):

```blood
// app/Http/Controllers/HomeController.blood
let label: str = acme.billing.total_label(1200)
```

### 4. Verificar, probar y usar

```sh
blood check
blood test
blood lint
```

Las pruebas del paquete bajo `vendor/acme_billing/tests/` se ejecutan con las pruebas del workspace
de la aplicación. Para compartir un paquete mediante un árbol de fuentes de release, replica el
diseño de los paquetes first-party:

```text
packages/acme_billing/
  package.blood
  src/
  overlay/          # archivos opcionales copiados a la raíz de la app al instalar/actualizar
```

`laravel.install_package_from_source` y los comandos CLI/admin de paquetes solo instalan ids
declarados en `laravel.package_catalog()` (`is_known_package` rechaza ids desconocidos), así que los
paquetes personalizados se cablean manualmente mediante `vendor/` y `package.blood` como se indica
arriba. Si haces un fork de este framework y quieres un paquete personalizado en el catálogo
admin/CLI, agrega un `PackageDefinition` en `framework/src/packages.blood` y envía
`packages/<id>/` en tu árbol de fuentes de release; los archivos de `overlay` siguen las
actualizaciones upstream cuando no fueron modificados y preservan modificaciones locales, y `docs/`
se copia cuando la definición tiene `payload_docs: true`. Agrega hashes históricos a
`packages/<id>/legacy.lock` al cambiar un archivo overlay/docs para que instalaciones existentes sin
línea base puedan migrar. Reinicia `blood run` luego de cambiar paquetes.

## Admin por defecto y `/admin/packages`

La app base crea un administrador verificado de forma idempotente al arrancar:

```dotenv
ADMIN_NAME="Admin"
ADMIN_EMAIL=admin@example.test
ADMIN_PASSWORD=password
```

Inicia sesión en `/login` y abre `/admin/packages` (también enlazado como **Packages** en la
cabecera/account para admins). La página muestra primero una sección **Framework** dedicada, luego
**Installed packages** y después **Available packages**. La sección del framework muestra la
versión instalada del framework (y la versión disponible cuando la fuente de paquetes es accesible)
con la acción **Update framework**. Cuando la versión disponible coincide con la instalada, la
sección muestra **Up to date** y no se renderiza el botón Update framework.

Cada fila de paquete instalado muestra **Version** disponible (leída de la fuente de paquetes del
release), la **Installed version** actual (de `vendor/<id>/package.blood`) y una acción. Cuando ambas
versiones coinciden, la fila se marca **Up to date** y no se renderiza el botón Update. La tabla de
paquetes disponibles también muestra la **Version** de la fuente cuando es accesible. Los admins
pueden:

- instalar un paquete disponible (resolviendo dependencias);
- actualizar un paquete instalado o todos los paquetes;
- actualizar el framework base (`vendor/laravel_bloodline/`) **y** los archivos del esqueleto
  (`config/`, `public/`, `resources/views/`, `routes/`, etc.), preservando `.env`, `package.lock`,
  los hooks generados en `app/InstalledPackages.blood` y las dependencias de paquetes instalados en
  el manifiesto. Reinicia `blood run` luego de actualizar.

Cada acción está protegida por CSRF y se registra en el log como línea de auditoría
`info`/`warning`. Los invitados se redirigen a `/login` (401 para JSON) y los usuarios no-admin
reciben `403`. Cambia `ADMIN_PASSWORD` antes de desplegar; fuera de `local`/`testing` el arranque
registra un warning mientras siga la contraseña de desarrollo.

El proveedor de fuente del centro admin es `laravel.PackageSource.Git`: usa
`LARAVEL_BLOOD_SOURCE` si está definido; si no, clona `LARAVEL_BLOOD_REPO` en `LARAVEL_BLOOD_TAG`
(cuando está definido; si no, el tag de release semver más alto resuelto con
`git ls-remote --tags --refs`, con respaldo en `v<versión instalada del framework>` si no se
resuelve ningún tag) en un directorio temporal y lo elimina al terminar. En
pruebas puedes proveer `laravel.PackageSource.Directory("/ruta")` para operar offline o
`laravel.PackageSource.None` para fallar cerrado.

## Notas de seguridad

- Cambia `ADMIN_PASSWORD` (e idealmente `ADMIN_EMAIL`) antes de desplegar; rota `APP_KEY` con
  `laravel-blood -k .`.
- Mantén `/admin/packages` detrás de autenticación; no lo expongas públicamente sin TLS y
  credenciales fuertes.
- Prefiere instalar/actualizar paquetes desde un tag de release conocido o un checkout local
  revisado (`LARAVEL_BLOOD_SOURCE`); reinicia el servidor después de cambios de paquetes.
