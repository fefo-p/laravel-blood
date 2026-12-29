# 09 — Constructor de consultas y relaciones

El constructor de consultas genera SQL portable para SELECT/UPDATE/DELETE/upsert. Las relaciones añaden accesores al estilo Eloquent y carga anticipada (eager loading) sobre valores de `SqlRepository`.

## Conceptos básicos del constructor de consultas

```blood
let query: laravel.QueryBuilder = laravel.QueryBuilder.table("notes")
    .select(["notes.id", "notes.title", "users.name"])
    .join("users", "users.id", "notes.user_id")
    .where_eq("notes.pinned", sql.bool(true))
    .where_gt("notes.views", sql.int(10))
    .where_in("notes.user_id", [sql.int(1), sql.int(2)])
    .where_like("notes.title", "%blood%")
    .where_not_null("notes.title")
    .order_by_desc("notes.id")
    .limit(20)
    .offset(0)

let rows: Vec<NoteWithAuthor> = query.clone().get<NoteWithAuthor>()?
let first: Option<NoteWithAuthor> = query.clone().first<NoteWithAuthor>()?
let total: i64 = query.clone().count()?          // ignores select/order/limit/offset
let any: bool = query.clone().exists()?
let page: laravel.Page<NoteWithAuthor> = query.clone().paginate<NoteWithAuthor>(1, 10)?
let total_views: i64 = query.clone().sum("notes.views")?
let average_views: f64 = query.clone().avg("notes.views")?
let min_id: Option<i64> = query.clone().min("notes.id")?
let max_id: Option<i64> = query.clone().max("notes.id")?
```

- Condiciones: `where_eq`, `where_ne`, `where_gt`, `where_gte`, `where_lt`, `where_lte`, `where_like` (incluye tus propios `%`/`_`), `where_in`, `where_not_in`, `where_null`, `where_not_null`, combinadas con AND.
- Formas: `select` (vacío restablece a `*`; las rutas con puntos se entrecomillan parte por parte), `distinct`, `join`, `left_join`, `order_by(column, .Asc|.Desc)`, `order_by_asc`, `order_by_desc`, `limit`, `offset`.
- `sum`/`avg` devuelven 0 para coincidencias vacías; `min`/`max` devuelven `Option<i64>`.
- `to_sql(dialect) -> (str, Vec<sql.Val>)` previsualiza el SQL sin tocar una base de datos.
- `update([(column, value), ...])` y `delete()` convierten las condiciones coincidentes en actualizaciones/eliminaciones masivas; se rechazan los joins/order para ellas, así como las listas de actualización vacías y las listas `IN` vacías (`sql.Error.Usage`).

### Grupos (`where_any` / `where_all`)

```blood
let grouped: laravel.QueryBuilder = laravel.QueryBuilder.table("notes")
    .where_eq("pinned", sql.bool(true))
    .where_any(|mut g: laravel.WhereBuilder| {
        g.where_eq("user_id", sql.int(1))
        g.where_eq("user_id", sql.int(2))
    })
```

`where_any`/`or_where_any` compilan grupos OR; `where_all`/`or_where_all` compilan grupos AND. Los grupos se anidan recursivamente dentro de `WhereBuilder` mediante sus métodos `where_*` y `where_any`/`where_all`. Los grupos vacíos fallan con `sql.Error.Usage`.

### Upsert

```blood
@derive(Eq, Show)
struct SeedNote {
    title: str,
    body: str,
}

fn seed_values(row: SeedNote) -> Vec<sql.Val> {
    [sql.text(row.title), sql.text(row.body)]
}

let changed: i64 = laravel.QueryBuilder.table("notes")
    .upsert(["title", "body"], ["title"], seed_rows, seed_values)?
```

SQLite/PostgreSQL generan `ON CONFLICT (...) DO UPDATE SET ... = excluded....`; MySQL genera `ON DUPLICATE KEY UPDATE col = VALUES(col)`. Las columnas de `unique_by` deben tener un índice o restricción única.

## Relaciones

Los descriptores de relación son valores construidos a partir de dos valores `SqlRepository` y punteros a funciones de clave. Las relaciones numéricas usan claves de 64 bits con signo (`i64`); las variantes de cadena usan slugs/UUIDs.

```blood
fn comment_note(c: Comment) -> i64 { c.note_id }
fn note_id_of(n: Note) -> i64 { n.id.to_i64() }
fn note_user(n: Note) -> i64 { n.user_id.to_i64() }
fn user_id_of(u: User) -> i64 { u.id.to_i64() }
fn tag_id_of(t: Tag) -> i64 { t.id.to_i64() }

let comments_rel: laravel.HasMany<Note, Comment> = laravel.HasMany.new(
    note_repository(), comment_repository(), "note_id", note_id_of, comment_note,
)
let author_rel: laravel.BelongsTo<Note, User> = laravel.BelongsTo.new(
    note_repository(), user_repository(), note_user, user_id_of, "id",
)
let tags_rel: laravel.BelongsToMany<Note, Tag> = laravel.BelongsToMany.new(
    note_repository(), tag_repository(), "note_tags", "note_id", "tag_id", note_id_of, tag_id_of,
)
```

Acceso perezoso y gestión de pivote:

```blood
let comments: Vec<Comment> = laravel.HasMany.get(comments_rel, note.clone())?
let author: Option<User> = laravel.BelongsTo.get(author_rel, note.clone())?
let tags: Vec<Tag> = laravel.BelongsToMany.get(tags_rel.clone(), note.clone())?

let linked: bool = laravel.BelongsToMany.attach(tags_rel.clone(), note.clone(), tag.clone())?   // false if already linked
let unlinked: bool = laravel.BelongsToMany.detach(tags_rel.clone(), note.clone(), tag.clone())?
let added: i64 = laravel.BelongsToMany.sync(tags_rel, note, [1, 4])? // exact pivot set
```

`HasOne` refleja a `HasMany` para una sola fila relacionada. ¿`HasMany.get_many`? Usa la carga anticipada para lotes.

### Carga anticipada (eager loading)

La carga anticipada agrupa hijos/propietarios en un número fijo de consultas (mapas `EagerMany<C>` / `EagerOne<O>` indexados por `i64`, o `EagerManyStr` / `EagerOneStr` indexados por `str`):

```blood
let comments_by_note: laravel.EagerMany<Comment> = laravel.HasMany.eager_load(comments_rel, notes.clone())?
let note_comments: Vec<Comment> = laravel.EagerMany.get(comments_by_note.clone(), note.id.to_i64())
let has_any: bool = laravel.EagerMany.contains(comments_by_note, 1)

let authors: laravel.EagerOne<User> = laravel.BelongsTo.eager_load(author_rel, notes.clone())?
let author_for_note: Option<User> = authors.get(note.id.to_i64())
```

Mapea padres + relaciones directamente a DTOs/vistas:

```blood
@derive(Eq, Show)
pub struct NoteView {
    pub id: u64,
    pub title: str,
    pub comments: Vec<Comment>,
}

let views: Vec<NoteView> = laravel.HasMany.eager_load_with(
    comments_rel,
    notes.clone(),
    |move note: Note, move comments: Vec<Comment>| -> NoteView {
        NoteView { id: note.id, title: note.title, comments }
    },
)? 
```

`BelongsTo.eager_load_with(rel, models, build)` pasa `(move Child, move Option<Owner>)`. `BelongsToMany.eager_load_with` pasa `(move Parent, move Vec<Related>)`. Los closures deben usar parámetros `move` propios y los sitios de llamada pasan valores `move` automáticamente para los closures.

Recuento de consultas: `HasMany`/`HasOne` cargan anticipadamente en una consulta (`WHERE foreign_key IN (...)`), `BelongsTo` en una, `BelongsToMany` en dos (filas de pivote + filas relacionadas) independientemente del número de padres, `MorphMany` en una y las cadenas anidadas en dos en total. Los bucles perezosos emiten una consulta por padre; prefiere la carga anticipada.

### Claves de cadena

`HasManyStr`, `BelongsToStr`, `EagerManyStr` y `EagerOneStr` son las variantes de slug/clave de cadena:

```blood
pub fn category_key(c: Category) -> str { c.slug.clone() }
pub fn project_category_key(p: Project) -> str {
    match p.category_slug {
        .Some(slug) => slug,
        .None => "",
    }
}

let projects_by_category: laravel.HasManyStr<Category, Project> = laravel.HasManyStr.new(
    category_repository(), project_repository(), "category_slug", category_key, project_category_key,
)
let category_of_project: laravel.BelongsToStr<Project, Category> = laravel.BelongsToStr.new(
    project_repository(), category_repository(), project_category_key, category_key, "slug",
)

let design_projects: Vec<Project> = laravel.HasManyStr.get(projects_by_category, category.clone())?
let grouped: laravel.EagerManyStr<Project> = laravel.HasManyStr.eager_load(projects_by_category, categories.clone())?
let in_design: Vec<Project> = laravel.EagerManyStr.get(grouped, "design")
```

Los callbacks de clave de cadena devuelven `fn(...) -> str`; clona las claves prestadas antes de usarlas en consultas/mapas. La demo Helix de ejemplo (`demo/app/Services/DemoService.blood`) usa descriptores numéricos y de clave de cadena juntos.

### Payloads del pivote

`BelongsToMany.with_pivot(["color"])` declara columnas de carga de tipo cadena en la tabla de pivote:

```blood
let colored: laravel.BelongsToMany<Project, Tag> = projects_tags_rel().with_pivot(["color"])
let attached: bool = laravel.BelongsToMany.attach_with(
    colored.clone(), project.clone(), tag.clone(), [("color", "#10b981")],
)?
let color: Option<str> = laravel.BelongsToMany.pivot_value(colored.clone(), project.clone(), tag.clone(), "color")?
let all_pairs: Vec<(str, str)> = laravel.BelongsToMany.pivot_values(colored.clone(), project.clone(), tag.clone())?

let hydrated: Vec<laravel.PivotAttachment<Tag>> = laravel.BelongsToMany.get_with_pivot(colored.clone(), project.clone())?
let eager: laravel.EagerPivot<Tag> = laravel.BelongsToMany.eager_load_with_pivot(colored, projects.clone())?
let for_project: Vec<laravel.PivotAttachment<Tag>> = laravel.EagerPivot.get(eager.clone(), 1)
```

`attach_with`/`pivot_value` validan las columnas frente a `with_pivot`; los valores de la carga se convierten a cadenas (incluidos enteros y booleanos). `get_with_pivot` y `eager_load_with_pivot` hidratan filas `PivotAttachment { related, payload }` en dos consultas.

### Relaciones polimórficas (`MorphMany` / `MorphTo`)

```blood
// comments table: commentable_type TEXT, commentable_id INTEGER
let task_comments: laravel.MorphMany<Task, Comment> = laravel.MorphMany.new(
    task_repository(), comment_repository(),
    "task", "commentable_type", "commentable_id",
    task_sql_id, comment_parent_id,
)
let project_comments: laravel.MorphMany<Project, Comment> = laravel.MorphMany.new(
    project_repository(), comment_repository(),
    "project", "commentable_type", "commentable_id",
    project_sql_id, comment_parent_id,
)
let active: Vec<Comment> = laravel.MorphMany.get(task_comments, task.clone())?
let grouped_comments: laravel.EagerMany<Comment> = laravel.MorphMany.eager_load(task_comments, tasks.clone())?
```

`MorphTo` resuelve referencias heterogéneas de tipo/id sin clases dinámicas:

```blood
pub fn comment_type(c: Comment) -> str { c.commentable_type.clone() }
pub fn comment_parent_id(c: Comment) -> i64 { c.commentable_id.to_i64() }

let target: laravel.MorphTo<Comment> = laravel.MorphTo.new(comment_type, comment_parent_id)
let ref: laravel.MorphRef = laravel.MorphTo.ref(target.clone(), comment.clone())
// ref.type_name == "task" and ref.id == 42

let groups: Map<str, Vec<i64>> = laravel.MorphTo.groups(target.clone(), comments.clone())
let owner: Option<Task> = laravel.MorphTo.get(
    target.clone(), comment.clone(), "task", task_repository(), task_sql_id, "id",
)?
let eager_tasks: laravel.EagerOne<Task> = laravel.MorphTo.eager_load(
    target.clone(), comments, "task", task_repository(), task_sql_id, "id",
)?
```

`MorphTo.get` devuelve `.None` cuando el tipo almacenado no coincide con `target_type`; llámalo una vez por repositorio destino para resolver cada tipo.

### Carga anticipada anidada

```blood
let nested: Vec<u64> = laravel.HasMany.eager_load_with_nested(
    user_projects_rel(),
    project_tasks_rel(),
    [admin.clone()],
    |move _user: User, move projects: Vec<Project>, move tasks: laravel.EagerMany<Task>| -> u64 {
        let total: u64 = 0
        for project in projects {
            total += laravel.EagerMany.get(tasks.clone(), project.id.to_i64()).len()
        }
        total
    },
)? 
```

`HasMany.eager_load_with_nested(parent_rel, child_rel, parents, build)` y `HasManyStr.eager_load_with_nested` cargan padres → hijos → nietos en dos consultas en total y pasan a `build` el padre, sus hijos y la búsqueda global de nietos.

### Paso a paso: notas con comentarios y etiquetas

1. Crea las tablas `comments` y `tags`/`note_tags` en una nueva migración (versión 2+); consulta el [Capítulo 8](08-database-migrations-repositories.md). Incluye una columna de carga `color` en `note_tags`.
2. Añade los modelos y repositorios `Comment`/`Tag`, además del pivote `note_tags` y las funciones de relación en `app/Services/AppService.blood`.
3. En una acción de detalle de nota, carga la nota, llama a `BelongsTo` para el autor, `HasMany` para los comentarios, `BelongsToMany.get_with_pivot` para las etiquetas y `MorphMany` para los comentarios de tarea/proyecto si corresponde.
4. Prefiere las versiones con carga anticipada en páginas de listado: `HasMany.eager_load` o `eager_load_with`, `BelongsTo.eager_load`, `MorphMany.eager_load`.
5. Prueba el acceso perezoso, los mapas eager, el orden, las filas relacionadas ausentes y los valores de carga del pivote. Consulta `demo/tests/Feature/demo_tests.blood` (la prueba de relaciones de Helix) para un ejemplo completo.

Siguiente: [Capítulo 10 — Servicios, caché, colas, correo, eventos y registro](10-services-cache-queue-mail-events-log.md).
