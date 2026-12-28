# 09 — Query builder and relationships

The query builder builds portable SQL for SELECT/UPDATE/DELETE/upsert. Relationships add Eloquent-style accessors and eager loading over `SqlRepository` values.

## Query builder basics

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

- Conditions: `where_eq`, `where_ne`, `where_gt`, `where_gte`, `where_lt`, `where_lte`, `where_like` (include your own `%`/`_`), `where_in`, `where_not_in`, `where_null`, `where_not_null`, combined with AND.
- Shapes: `select` (empty resets to `*`; dotted paths quoted part by part), `distinct`, `join`, `left_join`, `order_by(column, .Asc|.Desc)`, `order_by_asc`, `order_by_desc`, `limit`, `offset`.
- `sum`/`avg` return 0 for empty matches; `min`/`max` return `Option<i64>`.
- `to_sql(dialect) -> (str, Vec<sql.Val>)` previews SQL without touching a database.
- `update([(column, value), ...])` and `delete()` turn matching conditions into mass updates/deletes; joins/order are rejected for those, as are empty update lists and empty `IN` lists (`sql.Error.Usage`).

### Groups (`where_any` / `where_all`)

```blood
let grouped: laravel.QueryBuilder = laravel.QueryBuilder.table("notes")
    .where_eq("pinned", sql.bool(true))
    .where_any(|mut g: laravel.WhereBuilder| {
        g.where_eq("user_id", sql.int(1))
        g.where_eq("user_id", sql.int(2))
    })
```

`where_any`/`or_where_any` compile OR groups; `where_all`/`or_where_all` compile AND groups. Groups nest recursively inside `WhereBuilder` via its `where_*` and `where_any`/`where_all` methods. Empty groups fail `sql.Error.Usage`.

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

SQLite/PostgreSQL render `ON CONFLICT (...) DO UPDATE SET ... = excluded....`; MySQL renders `ON DUPLICATE KEY UPDATE col = VALUES(col)`. The `unique_by` columns must have a unique index/constraint.

## Relationships

Relationship descriptors are values built from two `SqlRepository` values and key-function pointers. Numeric relations use signed 64-bit keys (`i64`); string variants use slugs/UUIDs.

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

Lazy access and pivot management:

```blood
let comments: Vec<Comment> = laravel.HasMany.get(comments_rel, note.clone())?
let author: Option<User> = laravel.BelongsTo.get(author_rel, note.clone())?
let tags: Vec<Tag> = laravel.BelongsToMany.get(tags_rel.clone(), note.clone())?

let linked: bool = laravel.BelongsToMany.attach(tags_rel.clone(), note.clone(), tag.clone())?   // false if already linked
let unlinked: bool = laravel.BelongsToMany.detach(tags_rel.clone(), note.clone(), tag.clone())?
let added: i64 = laravel.BelongsToMany.sync(tags_rel, note, [1, 4])? // exact pivot set
```

`HasOne` mirrors `HasMany` for one related row. `HasMany.get_many`? Use eager loading for batches.

### Eager loading

Eager loading batches children/owners in fixed query counts (`EagerMany<C>` / `EagerOne<O>` maps keyed by `i64`, or `EagerManyStr` / `EagerOneStr` keyed by `str`):

```blood
let comments_by_note: laravel.EagerMany<Comment> = laravel.HasMany.eager_load(comments_rel, notes.clone())?
let note_comments: Vec<Comment> = laravel.EagerMany.get(comments_by_note.clone(), note.id.to_i64())
let has_any: bool = laravel.EagerMany.contains(comments_by_note, 1)

let authors: laravel.EagerOne<User> = laravel.BelongsTo.eager_load(author_rel, notes.clone())?
let author_for_note: Option<User> = authors.get(note.id.to_i64())
```

Map parents + relations directly into DTOs/views:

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

`BelongsTo.eager_load_with(rel, models, build)` passes `(move Child, move Option<Owner>)`. `BelongsToMany.eager_load_with` passes `(move Parent, move Vec<Related>)`. Closures must use owned `move` parameters and call sites pass `move` values automatically for closures.

Query counts: `HasMany`/`HasOne` eager load in one query (`WHERE foreign_key IN (...)`), `BelongsTo` in one, `BelongsToMany` in two (pivot rows + related rows) regardless of parent count, `MorphMany` one, nested chains two total. Lazy loops issue one query per parent; prefer eager loading.

### String keys

`HasManyStr`, `BelongsToStr`, `EagerManyStr`, and `EagerOneStr` are the slug/string-key variants:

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

String-key callbacks return `fn(...) -> str`; clone borrowed keys before using them in queries/maps. The warm-up Helix demo (`demo/app/Services/DemoService.blood`) uses both string-key and numeric descriptors together.

### Pivot payloads

`BelongsToMany.with_pivot(["color"])` declares string payload columns on the pivot table:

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

`attach_with`/`pivot_value` validate columns against `with_pivot`; payload values convert to strings (ints/bools included). `get_with_pivot` and `eager_load_with_pivot` hydrate `PivotAttachment { related, payload }` rows in two queries.

### Polymorphic relations (`MorphMany` / `MorphTo`)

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

`MorphTo` resolves heterogeneous type/id references without dynamic classes:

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

`MorphTo.get` returns `.None` when the stored type does not match `target_type`; call once per target repository to resolve each type.

### Nested eager loading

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

`HasMany.eager_load_with_nested(parent_rel, child_rel, parents, build)` and `HasManyStr.eager_load_with_nested` load parents → children → grandchildren in two queries total and pass the parent, its children, and the global grandchild lookup to `build`.

### Step-by-step: notes with comments and tags

1. Create `comments` and `tags`/`note_tags` tables in a new migration (version 2+); see [Chapter 8](08-database-migrations-repositories.md). Include a `color` payload column on `note_tags`.
2. Add `Comment`/`Tag` models and repositories, plus `note_tags` pivot and relationship functions in `app/Services/AppService.blood`.
3. In a note detail action, load the note, call `BelongsTo` for the author, `HasMany` for comments, `BelongsToMany.get_with_pivot` for tags, and `MorphMany` for task/project comments if applicable.
4. Prefer eager versions on list pages: `HasMany.eager_load` or `eager_load_with`, `BelongsTo.eager_load`, `MorphMany.eager_load`.
5. Test lazy access, eager maps, ordering, missing related rows, and pivot payload values. See `demo/tests/Feature/demo_tests.blood` (the Helix relationships test) for a complete example.

Next: [Chapter 10 — Services, cache, queue, mail, events, and logging](10-services-cache-queue-mail-events-log.md).
