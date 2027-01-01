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

La actualización de paquetes sobrescribe archivos de vendor pero preserva `.env` y archivos
overlay/docs modificados localmente. Para probar contra un checkout local en lugar de GitHub,
define `LARAVEL_BLOOD_SOURCE=/ruta/a/laravel-blood` (sirve para instalación, actualización, comandos
CLI de paquetes y la fuente del centro admin).

## Admin por defecto y `/admin/packages`

La app base crea un administrador verificado de forma idempotente al arrancar:

```dotenv
ADMIN_NAME="Admin"
ADMIN_EMAIL=admin@example.test
ADMIN_PASSWORD=password
```

Inicia sesión en `/login` y abre `/admin/packages` (también enlazado como **Packages** en la
cabecera/account para admins). La página muestra la versión del framework, paquetes instalados y
paquetes disponibles. Los admins pueden:

- instalar un paquete disponible (resolviendo dependencias);
- actualizar un paquete instalado o todos los paquetes;
- actualizar el framework base (`vendor/laravel_bloodline/`).

Cada acción está protegida por CSRF y se registra en el log como línea de auditoría
`info`/`warning`. Los invitados se redirigen a `/login` (401 para JSON) y los usuarios no-admin
reciben `403`. Cambia `ADMIN_PASSWORD` antes de desplegar; fuera de `local`/`testing` el arranque
registra un warning mientras siga la contraseña de desarrollo.

El proveedor de fuente del centro admin es `laravel.PackageSource.Git`: usa
`LARAVEL_BLOOD_SOURCE` si está definido; si no, clona `LARAVEL_BLOOD_REPO` en `LARAVEL_BLOOD_TAG`
(por defecto `v<versión del framework>`) en un directorio temporal y lo elimina al terminar. En
pruebas puedes proveer `laravel.PackageSource.Directory("/ruta")` para operar offline o
`laravel.PackageSource.None` para fallar cerrado.

## Notas de seguridad

- Cambia `ADMIN_PASSWORD` (e idealmente `ADMIN_EMAIL`) antes de desplegar; rota `APP_KEY` con
  `laravel-blood -k .`.
- Mantén `/admin/packages` detrás de autenticación; no lo expongas públicamente sin TLS y
  credenciales fuertes.
- Prefiere instalar/actualizar paquetes desde un tag de release conocido o un checkout local
  revisado (`LARAVEL_BLOOD_SOURCE`); reinicia el servidor después de cambios de paquetes.
