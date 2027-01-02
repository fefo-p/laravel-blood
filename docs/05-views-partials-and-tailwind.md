# 05 — Views, partials, and Tailwind CSS v4

Laravel Bloodline's template engine is deliberately small and dependency-free. Views are plain Blood functions that return strings, so templates are type-checked along with the rest of your code.

## Rendering a template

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

- `{{ key }}` HTML-escapes the value. `{{{ key }}}` inserts raw HTML. A missing key renders empty.
- `{{! comment }}` removes a comment.
- `{{#if key}}...{{else}}...{{/if}}` and `{{#unless key}}...{{else}}...{{/unless}}` nest; truthy means present, non-empty, and not `0`, `false`, `off`, `no`, or `null`.
- `{{> name }}` includes a partial template from the `Vec<(str, str)>` passed to `View.render_with` / `View.render_layout_with` / `View.render_sections`.
- `View.render_sections(layout, page, data, partials)` extracts `{{#section name}}...{{/section}}` blocks from `page`, renders the remaining page, and exposes captured sections to `layout` as `section.name` (`{{{ section.name }}}` for HTML). Include `{{{ content }}}` in the page template so the rendered content is handed to the layout.

The starter app's `resources/views/layout.blood` shows the pattern:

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

`layout_template()` contains the HTML shell and `{{> header }}` / `{{> footer }}` partials; `base_partials()` in `resources/views/partials.blood` supplies those partials. The footer shows the app name and `APP_VERSION` (`{{ app_name }} v{{ app_version }} · {{ app_env }} · Built with Laravel Bloodline (v{{ framework_version }})`, for example `My App v1.0.0 · local · Built with Laravel Bloodline (v0.46.3)`), where the framework version comes from `vendor/laravel_bloodline/package.blood`. The raw page template keeps `{{ ... }}` tags for the View engine; `{{ page_title }}` inside the `title` section is rendered from `data` and becomes `{{ section.title }}` in the layout `<title>` (avoiding Blood's own `$variable` interpolation, which would otherwise turn a literal `$title` into browser tab text).

### Submit button loading states

All `<form>` submissions automatically show a loading state: the clicked submit button gets the `.lb-loading` class (a CSS spinner, dimmed appearance, `pointer-events: none`, `aria-busy="true"`, `aria-disabled="true"`), and a second submission from the same form is blocked while the first is still running. The behavior is defined by the `LAYOUT_SCRIPT_SUBMIT_LOADING` inline script in `layout.blood` (hashed for the CSP via `layout_script_bodies()`) and the `.lb-loading` styles in `resources/css/app.css` / `compiled.blood`, and resets when returning via the browser back/forward cache.

To opt out for a form or a specific button, add `data-loading="false"`:

```html
<form method="post" action="/profile/password" data-loading="false">
  ...
  <button type="submit" data-loading="false">Save changes</button>
</form>
```

## Step-by-step: add an About view

1. Create `resources/views/about.blood`:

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

2. In a controller function, call it and wrap with the layout:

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

3. Register the route and action id (see [Chapter 3](03-project-layout-and-effects.md#add-a-service-aware-page-step-by-step)).
4. Test for status `200` and a visible phrase such as `assert page.see("Built with Laravel Bloodline")`.

When building HTML in Blood instead of a template, escape untrusted values yourself:

```blood
let name: str = laravel.escape_html(user_input)
let html: str = "<p>Hello $name</p>"
```

Never interpolate raw user input into attributes or URLs without escaping and validation.

## Layout, partials, and data flow

- Keep shared markup in `layout.blood` and `partials.blood`. A partial renders with the same data map as its caller and can include other partials up to depth 32.
- Pass structured data via `laravel.Input`: `Input.new()`, `Input.from_pairs([...])`, `data.set("key", value)`. For lists (rows of cards, table rows), build the HTML fragment in a Blood loop and insert it with `{{{ rows }}}`. Blood's minimal engine has no `each` block: loop in Blood and pass the joined fragment as a raw value.
- Section content is captured before the remaining page renders; keep the page template to sections plus `{{{ content }}}`.
- Values inserted with `{{ }}` are escaped; use triple braces only for HTML you built or audited yourself.

## Rendering Markdown with `laravel_markdown`

`laravel_markdown` is an optional first-party package under `vendor/laravel_markdown/` (`namespace markdown`), not part of the base skeleton. Install it with `laravel-blood package:install laravel_markdown` (the `laravel_docs` package installs it automatically and adds `app/Http/Controllers/DocsController.blood` for the `/docs` guide viewer). Once installed, reuse it for README pages, changelogs, or user documentation:

```blood
// Render Markdown to a safe HTML fragment.
let html: str = markdown.render("# Hello **Blood**\n\nA paragraph with `code`.")

// Extract the first H1 (or use a fallback) and wrap in the viewer article.
let doc: markdown.MarkdownDocument = markdown.document(source, "Documentation")
assert doc.title.len() > 0
// Use doc.title as the ShellPage title and doc.html as the page content.
```

API:

- `markdown.render(source: str) -> str` — converts Markdown to HTML: headings with anchor ids, paragraphs, bold/italic, inline code, links, fenced code blocks, unordered/ordered lists, blockquotes, tables, horizontal rules, and HTML escaping for raw text. Fenced `blood` blocks (and untagged fences, since Blood is the default language of the guide) and `bash`/`sh`/`shell`/`zsh`, `env`/`dotenv`, `config`/`ini`/`toml`/`yaml`/`yml`, `nginx`, `apache`/`apache2`/`httpd`, `json`, and `xml` fences are syntax-highlighted into escaped `<span class="tok-...">` tokens (keywords, types, constants, annotations, strings, numbers, comments, functions, and operators) with a `language-<name>` class on `<code>`; other language fences (`text`, `css`, `python`, ...) stay escaped plain code. Link targets are restricted to `http:`, `https:`, `mailto:`, and relative paths/queries/fragments; other schemes (`javascript:`, `data:`, `vbscript:`, etc.) and protocol-relative/backslash tricks render the link label as plain text without an `<a>`.
- `markdown.highlight_blood(code: str) -> str` — syntax-highlights Blood source into escaped HTML spans (`tok-keyword`, `tok-type`, `tok-constant`, `tok-annotation`, `tok-string`, `tok-number`, `tok-comment`, `tok-function`, `tok-operator`). Matching public helpers exist for the other languages: `highlight_bash`, `highlight_env`, `highlight_config`, `highlight_nginx`, `highlight_apache`, `highlight_json`, and `highlight_xml`.

Example code blocks in the viewer:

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
- `markdown.title(source: str, fallback: str) -> str` — returns the text of the first `# Heading` or `fallback`.
- `markdown.document(source: str, fallback_title: str) -> markdown.MarkdownDocument` — returns `MarkdownDocument { title, html }` where `html` is wrapped in `<article class="markdown-body">...</article>`.
- `markdown.escape(text: str) -> str` — HTML-escapes text for custom snippets.

The skeleton's `resources/css/app.css` styles `.markdown-body` (headings, paragraphs, code blocks, tables, lists, blockquotes, links in light/dark mode), `.table-scroll`, and the syntax token classes inside dark code blocks (`.tok-keyword`, `.tok-type`, `.tok-string`, `.tok-comment`, `.tok-number`, `.tok-function`, `.tok-operator`, `.tok-annotation`, `.tok-constant`), plus Nginx/Apache config blocks (`.language-nginx`, `.language-apache`, `.language-httpd`); rebuild the compiled CSS after changing those styles. The viewer page is available at `/docs` (redirects to `/docs/README.md`), `/docs/{file}`, and `/docs/es/{file}` for the Spanish chapter translations in `local` and `testing`; outside those environments the routes are not registered and answer `404`.

## Tailwind CSS v4 setup

The starter app already includes a Tailwind CSS v4 setup:

- `resources/css/app.css` is the source:

```css
@import "tailwindcss";

@custom-variant dark (&:where(.dark, .dark *));

@source "../views/**/*.blood";
@source "../../app/Http/Controllers/**/*.blood";
```

- `resources/css/app.compiled.css` is the minified CLI output.
- `resources/css/compiled.blood` embeds that CSS in `laravel.compiled_app_css()` so `blood run` serves `/assets/app.css` without Node at runtime.
- `app/Http/Controllers/HomeController.blood` exposes `asset_css()` and `routes/web.blood` maps it to `/assets/app.css`.
- `render_shell` versions the URL with `Asset.versioned(Asset.url("/assets", "app.css"), "0.1.0")`.
- The layout script toggles `document.documentElement.classList` and stores the choice in `localStorage` under `theme`; Tailwind's `dark:` utilities key off the `.dark` class.

### Rebuilding the compiled CSS

After adding or changing Tailwind classes in `resources/views/**/*.blood` or editing `resources/css/app.css`:

```sh
TMP=$(mktemp -d)
(cd "$TMP" && npm install --silent --no-audit --no-fund tailwindcss@4 @tailwindcss/cli@4)
mkdir -p "$TMP/resources/css"
ln -sfn "$PWD/resources/views" "$TMP/resources/views"
cp resources/css/app.css "$TMP/resources/css/app.css"
"$TMP/node_modules/.bin/tailwindcss" -i "$TMP/resources/css/app.css" -o resources/css/app.compiled.css --minify
rm -rf "$TMP"
```

Then re-embed `resources/css/app.compiled.css` into `resources/css/compiled.blood`:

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

Restart `blood run` after re-embedding. Keep `app.compiled.css` and `compiled.blood` in sync whenever classes change. The compiled file is checked in; end users do not need Node to run the app.

Tailwind v4 scans source text for class names, so dynamic class strings built only at runtime may not be emitted. Prefer complete class names in templates or Blood helpers (for example one `let class: str = if done { "bg-emerald-50" } else { "bg-slate-100" }` per state).

## Include local assets

```blood
let css_url: str = laravel.Asset.url("/assets", "app.css")
let versioned: str = laravel.Asset.versioned(css_url, "0.1.0") // /assets/app.css?v=0.1.0
let manifest_url: Option<str> = laravel.Asset.manifest([("app.css", "/assets/app.abc123.css")], "app.css")
```

`Asset.url` joins with one slash and leaves absolute URLs unchanged; `Asset.versioned` chooses `?` or `&` based on existing query parameters and form-encodes the version.

Next: [Chapter 6 — Validation, forms, and CSRF](06-validation-forms-csrf.md).
