# 05 — Vistas, parciales y Tailwind CSS v4

El motor de plantillas de Laravel Bloodline es deliberadamente pequeño y no tiene dependencias. Las vistas son funciones Blood normales que devuelven cadenas, por lo que las plantillas se comprueban por tipos junto con el resto de tu código.

## Renderizar una plantilla

```blood
pub fn card(title: str, body: str) -> str {
    let data: laravel.Input = laravel.Input.from_pairs([
        ("title", title.clone()),
        ("body", body.clone()),
    ])
    let template: str = r#"<article class="rounded-xl border p-4">
  <h2>{{ title }}</h2>
  <p>{{ body }}</p>
</article>"#
    laravel.View.render(template, data)
}
```

- `{{ key }}` escapa el valor para HTML. `{{{ key }}}` inserta HTML sin procesar. Una clave faltante se renderiza vacía.
- `{{! comment }}` elimina un comentario.
- `{{#if key}}...{{else}}...{{/if}}` y `{{#unless key}}...{{else}}...{{/unless}}` se anidan; verdadero significa presente, no vacío y distinto de `0`, `false`, `off`, `no` o `null`.
- `{{> name }}` incluye una plantilla parcial del `Vec<(str, str)>` pasado a `View.render_with` / `View.render_layout_with` / `View.render_sections`.
- `View.render_sections(layout, page, data, partials)` extrae los bloques `{{#section name}}...{{/section}}` de `page`, renderiza el resto de la página y expone las secciones capturadas a `layout` como `section.name` (`{{{ section.name }}}` para HTML). Incluye `{{{ content }}}` en la plantilla de página para que el contenido renderizado se pase al layout.

El archivo `resources/views/layout.blood` de la app inicial muestra el patrón:

```blood
pub struct ShellPage {
    pub title: str,
    pub content: str,
    pub flash: str,
    pub csrf: str,
}

pub fn render_shell(settings: AppSettings, page: ShellPage) -> str {
    let data: Input = Input.new()
    data.set("app_name", settings.app_name)
    data.set("app_env", settings.app_env)
    data.set("app_version", settings.app_version)
    data.set("framework_version", settings.framework_version)
    data.set("flash", page.flash)
    data.set("csrf_token", page.csrf)
    data.set("css_url", Asset.versioned(Asset.url("/assets", "app.css"), "0.1.14"))
    let template: str = r#"{{#section title}}{{ page_title }}{{/section}}{{{ content }}}"#
    data.set("page_title", page.title)
    data.set("content", page.content)
    View.render_sections(layout_template(), template, data, base_partials())
}
```

`layout_template()` contiene el envoltorio HTML y los parciales `{{> header }}` / `{{> footer }}`; `base_partials()` en `resources/views/partials.blood` proporciona esos parciales. El pie de página muestra el nombre de la app y `APP_VERSION` (`{{ app_name }} v{{ app_version }} · {{ app_env }} · Built with Laravel Bloodline (v{{ framework_version }})`, por ejemplo `My App v1.0.0 · local · Built with Laravel Bloodline (v0.46.3)`), donde la versión del framework proviene de `vendor/laravel_bloodline/package.blood`.

### Estados de carga en botones de envío

Todos los envíos de `<form>` muestran automáticamente un estado de carga: el botón de envío pulsado recibe la clase `.lb-loading` (spinner CSS, apariencia atenuada, `pointer-events: none`, `aria-busy="true"`, `aria-disabled="true"`), y se bloquea un segundo envío del mismo formulario mientras el primero sigue en curso. El comportamiento está definido por el script inline `LAYOUT_SCRIPT_SUBMIT_LOADING` en `layout.blood` (con hash para el CSP mediante `layout_script_bodies()`) y los estilos `.lb-loading` en `resources/css/app.css` / `compiled.blood`, y se restablece al volver mediante la caché de avance/retroceso del navegador.

Para desactivarlo en un formulario o en un botón concreto, agrega `data-loading="false"`:

```html
<form method="post" action="/profile/password" data-loading="false">
  ...
  <button type="submit" data-loading="false">Save changes</button>
</form>
``` La plantilla de página sin procesar conserva las etiquetas `{{ ... }}` para el motor de vistas; `{{ page_title }}` dentro de la sección `title` se renderiza a partir de `data` y se convierte en `{{ section.title }}` en el `<title>` del layout (evitando la propia interpolación `$variable` de Blood, que de lo contrario convertiría un `$title` literal en texto de la pestaña del navegador).

## Paso a paso: añadir una vista Acerca de

1. Crea `resources/views/about.blood`:

```blood
namespace laravel

pub fn about_content() -> str {
    let template: str = r#"<section class="rounded-2xl border border-slate-200 bg-white p-8 shadow-sm dark:border-slate-800 dark:bg-slate-900">
  <p class="text-sm font-semibold uppercase tracking-wider text-indigo-600 dark:text-indigo-400">About</p>
  <h1 class="mt-1 text-3xl font-bold tracking-tight">Built with Laravel Bloodline</h1>
  <p class="mt-3 text-slate-600 dark:text-slate-400">Views are Blood functions, so your HTML is checked by the compiler.</p>
</section>"#
    laravel.View.render(template, laravel.Input.new())
}
```

2. En una función de controlador, llámala y envuélvela con el layout:

```blood
let content: str = laravel.about_content()
let shell: laravel.ShellPage = laravel.ShellPage {
    title: "About",
    content,
    flash: ctx.flash,
    csrf: ctx.csrf,
}
let page: str = laravel.render_shell(settings, shell)
laravel.Response.html(200, page).with_cookie(ctx.cookie)
```

3. Registra la ruta y el id de acción (ver [Capítulo 3](03-project-layout-and-effects.md#agregar-una-p-gina-consciente-de-servicios-paso-a-paso)).
4. Prueba el estado `200` y una frase visible como `assert page.see("Built with Laravel Bloodline")`.

Cuando construyas HTML en Blood en lugar de una plantilla, escapa tú mismo los valores no confiables:

```blood
let name: str = laravel.escape_html(user_input)
let html: str = "<p>Hello $name</p>"
```

Nunca interpoles entrada de usuario sin procesar en atributos o URL sin escapar y validar.

## Diseño, parciales y flujo de datos

- Conserva el marcado compartido en `layout.blood` y `partials.blood`. Un parcial se renderiza con el mismo mapa de datos que su llamador y puede incluir otros parciales hasta una profundidad de 32.
- Pasa datos estructurados mediante `laravel.Input`: `Input.new()`, `Input.from_pairs([...])`, `data.set("key", value)`. Para listas (filas de tarjetas, filas de tabla), construye el fragmento HTML en un bucle de Blood e insértalo con `{{{ rows }}}`. El motor mínimo de Blood no tiene bloque `each`: recorre en Blood y pasa el fragmento unido como valor sin procesar.
- El contenido de las secciones se captura antes de que se renderice el resto de la página; mantén la plantilla de página con las secciones más `{{{ content }}}`.
- Los valores insertados con `{{ }}` se escapan; usa llaves triples solo para HTML que hayas construido o auditado tú mismo.

## Renderizar Markdown con `laravel_markdown`

`laravel_markdown` es un paquete opcional de primera parte en `vendor/laravel_markdown/` (`namespace markdown`), no forma parte del esqueleto base. Instálalo con `laravel-blood package:install laravel_markdown` (el paquete `laravel_docs` lo instala automáticamente y añade `app/Http/Controllers/DocsController.blood` para el visor `/docs`). Una vez instalado, reutilízalo para páginas README, registros de cambios o documentación de usuario:

```blood
// Render Markdown to a safe HTML fragment.
let html: str = markdown.render("# Hello **Blood**\n\nA paragraph with `code`.")

// Extract the first H1 (or use a fallback) and wrap in the viewer article.
let doc: markdown.MarkdownDocument = markdown.document(source, "Documentation")
assert doc.title.len() > 0
// Use doc.title as the ShellPage title and doc.html as the page content.
```

API:

- `markdown.render(source: str) -> str` — convierte Markdown a HTML: encabezados con ids de ancla, párrafos, negrita/cursiva, código en línea, enlaces, bloques de código cercados, listas desordenadas/ordenadas, citas en bloque, tablas, reglas horizontales y escape HTML para texto sin procesar. Los bloques cercados `blood` (y los bloques sin etiqueta, ya que Blood es el lenguaje predeterminado de la guía) y los bloques `bash`/`sh`/`shell`/`zsh`, `env`/`dotenv`, `config`/`ini`/`toml`/`yaml`/`yml`, `nginx`, `apache`/`apache2`/`httpd`, `json` y `xml` se resaltan sintácticamente en tokens `<span class="tok-...">` escapados (palabras clave, tipos, constantes, anotaciones, cadenas, números, comentarios, funciones y operadores) con una clase `language-<name>` en `<code>`; los demás lenguajes cercados (`text`, `css`, `python`, ...) permanecen como código plano escapado. Los destinos de los enlaces están restringidos a `http:`, `https:`, `mailto:` y rutas/consultas/fragmentos relativos; otros esquemas (`javascript:`, `data:`, `vbscript:`, etc.) y trucos de protocolo relativo o barra invertida renderizan la etiqueta del enlace como texto plano sin `<a>`.
- `markdown.highlight_blood(code: str) -> str` — resalta sintácticamente código Blood en spans HTML escapados (`tok-keyword`, `tok-type`, `tok-constant`, `tok-annotation`, `tok-string`, `tok-number`, `tok-comment`, `tok-function`, `tok-operator`). Existen ayudantes públicos equivalentes para los demás lenguajes: `highlight_bash`, `highlight_env`, `highlight_config`, `highlight_nginx`, `highlight_apache`, `highlight_json` y `highlight_xml`.

Ejemplos de bloques de código en el visor:

```bash
blood check --verbose
if [ -f .env ]; then
  echo "ready"
fi
```

```env
APP_NAME="Laravel Bloodline App"
APP_DEBUG=false
```

```config
[app]
name = "Demo"
debug = true
```

```json
{"name": "Demo", "ok": true}
```

```xml
<root id="1"><item name="a">text</item></root>
```
- `markdown.title(source: str, fallback: str) -> str` — devuelve el texto del primer `# Heading` o `fallback`.
- `markdown.document(source: str, fallback_title: str) -> markdown.MarkdownDocument` — devuelve `MarkdownDocument { title, html }` donde `html` está envuelto en `<article class="markdown-body">...</article>`.
- `markdown.escape(text: str) -> str` — escapa texto para HTML en fragmentos personalizados.

El archivo `resources/css/app.css` del esqueleto da estilo a `.markdown-body` (encabezados, párrafos, bloques de código, tablas, listas, citas en bloque, enlaces en modo claro/oscuro), `.table-scroll` y las clases de tokens de sintaxis dentro de bloques de código oscuros (`.tok-keyword`, `.tok-type`, `.tok-string`, `.tok-comment`, `.tok-number`, `.tok-function`, `.tok-operator`, `.tok-annotation`, `.tok-constant`), además de bloques de configuración de Nginx/Apache (`.language-nginx`, `.language-apache`, `.language-httpd`); reconstruye el CSS compilado después de cambiar esos estilos. La página visor está disponible en `/docs` (redirige a `/docs/README.md`), `/docs/{file}` y `/docs/es/{file}` para las traducciones de capítulos al español en `local` y `testing`; fuera de esos entornos las rutas no se registran y responden `404`.

## Configuración de Tailwind CSS v4

La app inicial ya incluye una configuración de Tailwind CSS v4:

- `resources/css/app.css` es la fuente:

```css
@import "tailwindcss";

@custom-variant dark (&:where(.dark, .dark *));

@source "../views/**/*.blood";
@source "../../app/Http/Controllers/**/*.blood";
```

- `resources/css/app.compiled.css` es la salida minificada de la CLI.
- `resources/css/compiled.blood` incrusta ese CSS en `laravel.compiled_app_css()` para que `blood run` sirva `/assets/app.css` sin Node en tiempo de ejecución.
- `app/Http/Controllers/HomeController.blood` expone `asset_css()` y `routes/web.blood` lo asigna a `/assets/app.css`.
- `render_shell` versiona la URL con `Asset.versioned(Asset.url("/assets", "app.css"), "0.1.0")`.
- El script del layout alterna `document.documentElement.classList` y guarda la elección en `localStorage` bajo `theme`; las utilidades `dark:` de Tailwind dependen de la clase `.dark`.

### Reconstruir el CSS compilado

Después de añadir o cambiar clases de Tailwind en `resources/views/**/*.blood` o de editar `resources/css/app.css`:

```sh
TMP=$(mktemp -d)
(cd "$TMP" && npm install --silent --no-audit --no-fund tailwindcss@4 @tailwindcss/cli@4)
mkdir -p "$TMP/resources/css"
ln -sfn "$PWD/resources/views" "$TMP/resources/views"
cp resources/css/app.css "$TMP/resources/css/app.css"
"$TMP/node_modules/.bin/tailwindcss" -i "$TMP/resources/css/app.css" -o resources/css/app.compiled.css --minify
rm -rf "$TMP"
```

Luego vuelve a incrustar `resources/css/app.compiled.css` en `resources/css/compiled.blood`:

```python
from pathlib import Path
css = Path("resources/css/app.compiled.css").read_text()
# ensure the chosen delimiter does not appear in css
delim = "#" * 16
out = (
    "namespace laravel\n\n"
    "/// Generated Tailwind CSS v4 output; rebuild with the Tailwind v4 CLI.\n"
    "pub fn compiled_app_css() -> str {\n"
    f'    r{delim}"{css}"{delim}\n'
    "}\n"
)
Path("resources/css/compiled.blood").write_text(out)
```

Reinicia `blood run` después de volver a incrustarlo. Mantén `app.compiled.css` y `compiled.blood` sincronizados siempre que cambien las clases. El archivo compilado está incluido en el repositorio; los usuarios finales no necesitan Node para ejecutar la app.

Tailwind v4 busca nombres de clase en el texto fuente, por lo que las cadenas de clase dinámicas construidas solo en tiempo de ejecución pueden no emitirse. Prefiere nombres de clase completos en las plantillas o en los ayudantes de Blood (por ejemplo, un `let class: str = if done { "bg-emerald-50" } else { "bg-slate-100" }` por estado).

## Incluir recursos locales

```blood
let css_url: str = laravel.Asset.url("/assets", "app.css")
let versioned: str = laravel.Asset.versioned(css_url, "0.1.0") // /assets/app.css?v=0.1.0
let manifest_url: Option<str> = laravel.Asset.manifest([("app.css", "/assets/app.abc123.css")], "app.css")
```

`Asset.url` une con una sola barra y deja las URL absolutas sin cambios; `Asset.versioned` elige `?` o `&` según los parámetros de consulta existentes y codifica la versión como formulario.

Siguiente: [Capítulo 6 — Validación, formularios y CSRF](06-validation-forms-csrf.md).
