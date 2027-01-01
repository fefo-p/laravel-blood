# 08 — SQL, migrations, and repositories

Laravel Bloodline talks to SQL through the `sql.Db` service from the `sql` package. The same repository, query builder, relationship, and migration code runs on SQLite, PostgreSQL, and MySQL by swapping the layer provided in `public/index.blood` or in tests.

## Database layers

```blood
// SQLite in-memory (tests/tools): provide a clock and Random explicitly.
provide { std.sys.Clock.Fixed, std.sys.Random.Fixed, sql.sqlite.Memory } { ... }

// SQLite file: std.sys.Host supplies Fs/Clock/Random.
provide { std.sys.Host, sql.sqlite.Open("database/database.db", .{}) } { ... }

// PostgreSQL (URL or explicit config): Host supplies Net/Dns/Random; sql.pg also needs
// crypto.Crypto and tls.Tls (crypto.Unaudited/tls.Unaudited here; tls.Disabled fails closed).
provide { std.sys.Host, crypto.Unaudited, tls.Unaudited } {
    let pool: sql.pg.Pool = sql.pg.Pool.open_url("postgres://user:pass@127.0.0.1:5432/app")?
    defer sql.pg.Pool.close(pool)
    provide { sql.pg.Pooled(pool) } { ... }
}

// MySQL via the bundled in-language adapter:
let mysql: laravel.MysqlConfig = laravel.MysqlConfig {
    host: "127.0.0.1", port: 3306, user: "root", password: "secret", database: "app",
}
provide { std.sys.Host, laravel.Mysql(mysql) } { ... }
```

The bundled MySQL adapter (`laravel.Mysql`) speaks plaintext TCP with `mysql_native_password` (and `caching_sha2_password` only for blank-password accounts, which send an empty auth response; no TLS). `MysqlConfig.host` accepts IPv4/IPv6 literals, `localhost`, or hostnames resolved through `std.sys.Dns` (for example a Laravel Herd site such as `testing.test`). Keep the MySQL listener private or terminate TLS at a trusted proxy; do not expose it directly to untrusted networks.

The starter `public/index.blood` selects the layer from `DB_CONNECTION` (`sqlite`, `mysql`, `pgsql`/`postgres`). `.env.example` documents all keys. `DB_DATABASE` defaults to `database/database.db` for SQLite and `laravel_bloodline` for MySQL/PostgreSQL. For SQLite, `main` calls `harden_sqlite_database(db_path)` before `sql.sqlite.Open`: a missing database file is pre-created with `0600`, existing database and `-wal`/`-shm`/`-journal` files are `chmod`ed to `0600`, and SQLite derives the same restricted mode for new sidecars from the main file.

Transactions: wrap work in `sql.tx_write(|mut tx: sql.Tx| -> () { provide { sql.InTx(tx.id()) } { ... } })?`. Failures roll back and unique/foreign-key violations surface as typed `sql.Error` values.

## Migrations

Migrations are pure values built with `laravel.Migration` and applied through `laravel.Migrator`. They live under `database/migrations/` and are returned from `migrations()` in `app/Services/AppService.blood`. `laravel-blood make:migration NAME [VERSION]` writes the file and registers its `<NAME>_migrations()` function in `AppService.blood` automatically; add hand-written migrations to the `all` list yourself.

```blood
// database/migrations/0001_create_notes.blood
namespace laravel

pub fn notes_migrations() -> Vec<laravel.Migration> {
    [
        laravel.Migration.new(1, "create_notes").create_table("notes", |mut t: laravel.TableBuilder| {
            t.id()
            t.string("title", max: 160)
            t.text("body")
            t.boolean("pinned", default: "false")
            t.integer("views", default: "0")
            t.timestamps()
        }),
    ]
}
```

```blood
// app/Services/AppService.blood
namespace app

pub fn migrations() -> Vec<laravel.Migration> {
    let all: Vec<laravel.Migration> = app.user_migrations()
    for migration in laravel.notes_migrations() {
        all.push(migration.clone())
    }
    all
}

pub fn boot_app(settings: laravel.AppSettings) -> () needs { sql.Db, laravel.Sessions, std.sys.Clock } fails { sql.Error, laravel.ConfigError } {
    laravel.validate_app_key(settings)?
    let _applied: u64 = laravel.Migrator.up(migrations())?
    laravel.Sessions.configure(settings.session_cookie, settings.session_lifetime_ms, settings.session_secure, "Lax")?
    laravel.Sessions.use_encryption(settings.app_key)
    let _expired: u64 = laravel.Sessions.gc(now_ms())?
}
```

- Each migration has a positive `version`, a short `name`, and forward operations on `Migration.new(...)`.
- Column helpers: `id`, `string(name, max: N, nullable:, unique:, default:)`, `text`, `integer`, `big_integer`, `boolean`, `float`, `decimal(precision:, scale:)`, `timestamp`, `date`, `json`, `binary`, `uuid`, `foreign_id(name, table, nullable:, on_delete:)`, `timestamps()`.
- **Important:** `default:` is a raw SQL expression. Quote string defaults (`default: "'draft'"`, `default: "'#4f46e5'"`); numeric/boolean expressions use `"0"`, `"false"`, `"CURRENT_TIMESTAMP"`.
- Table helpers: `drop_column`, `index(columns, name: "...")`, `unique(columns)`.
- Migration operations: `create_table`, `table` (alter), `drop_table`, `rename_table`, `index`, `drop_index`, `drop_index_on(table, name)` (MySQL-safe), `raw`, `raw_for(dialect, sql)`, plus rollback builders `down_table`, `down_create_table`, `down_drop_index`, `down_sql`.
- `TableBuilder.rename_column(from, to)` renders `ALTER TABLE ... RENAME COLUMN`; automatic rollback refuses renames, so add an explicit `down_table` renaming back.
- Dialects: SQLite uses `INTEGER PRIMARY KEY AUTOINCREMENT`; PostgreSQL uses `BIGINT GENERATED BY DEFAULT AS IDENTITY` and `VARCHAR(n)`; MySQL uses backticks, `AUTO_INCREMENT`, table-level foreign keys, and `ENGINE=InnoDB DEFAULT CHARSET=utf8mb4`. `DROP INDEX` on MySQL requires `ON table` (`drop_index_on` / `down_drop_index`).
- SQLite `ALTER TABLE ... ADD COLUMN` cannot add a non-constant default like `CURRENT_TIMESTAMP`; use a nullable column or a constant default when altering.

### Applying, inspecting, and rolling back

```blood
let applied: u64 = laravel.Migrator.up(migrations())?              // pending migrations in a new batch
let plan: Vec<laravel.MigrationSql> = laravel.Migrator.plan(migrations(), .Postgres) // pure SQL preview

let statuses: Vec<laravel.MigrationStatus> = laravel.Migrator.status(migrations())?
// .Pending, .Applied { batch }, or .Modified { batch }

let pending: Vec<laravel.MigrationSql> = laravel.Migrator.pending_sql(migrations())?
let diff: laravel.MigrationDiff = laravel.Migrator.diff(migrations())?
let history: Vec<laravel.AppliedMigration> = laravel.Migrator.applied()?

let reverted: u64 = laravel.Migrator.rollback(migrations(), 1)?    // newest one
let whole_batch: u64 = laravel.Migrator.rollback(migrations(), 0)? // entire newest batch
```

- Tracking lives in `schema_migrations(version, name, checksum, batch)`. Existing legacy tables are upgraded automatically (`batch` default 1).
- Checksums are SHA-256 of compiled forward SQL. Editing an applied migration changes its checksum and makes `up`/`rollback` fail with `sql.Error.MigrationMismatch { version }`. Never edit a released migration; add a new one.
- Automatic rollback: `create_table` → `drop_table`; `rename_table` → reverse; `index`/`unique` → drop index; `table` adding columns/indexes → drop them in reverse. `drop_column`, `drop_table`, `drop_index`, and `raw` are not auto-invertible; provide explicit rollback with `down_table` / `down_create_table` / `down_drop_index` / `down_sql`. If any explicit down op exists, automatic inversion is not used.
- `rollback` validates every target before executing anything. `steps > 0` reverts up to N applied migrations newest first; `steps == 0` reverts the newest batch.
- SQLite/PostgreSQL run each migration's statements plus tracking update inside a transaction (`sql.tx_write` + `sql.InTx`). MySQL DDL implicitly commits, so statements run directly; a mid-migration failure may leave partial DDL.

Keep released migrations byte-compatible (compiled SQL) for existing databases; append new versions instead.

## Models and SQL repositories

Define a row struct deriving `sql.Row` and two small functions: one encoding columns as `Vec<sql.Val>` (excluding id) and one reading the numeric id.

```blood
@derive(sql.Row, Eq, Show)
pub struct Note {
    pub id: u64,
    pub title: str,
    pub body: str,
    pub pinned: bool,
    pub views: i64,
}

pub fn note_values(note: Note) -> Vec<sql.Val> {
    [sql.text(note.title), sql.text(note.body), sql.bool(note.pinned), sql.int(note.views)]
}

pub fn note_sql_id(note: Note) -> i64 {
    note.id.to_i64()
}

pub fn note_repository() -> laravel.SqlRepository<Note> {
    laravel.SqlRepository.new<Note>(
        "notes",
        "id",
        ["title", "body", "pinned", "views"],
        note_values,
        note_sql_id,
    )
}
```

CRUD operations:

```blood
let created: Note = laravel.SqlRepository.insert(note_repository(), Note {
    id: 0, title: "First", body: "Hello notes", pinned: false, views: 0,
})?

let found: Option<Note> = laravel.SqlRepository.find(note_repository(), created.id.to_i64())?
let exists: bool = laravel.SqlRepository.exists(note_repository(), created.id.to_i64())?
let all: Vec<Note> = laravel.SqlRepository.all(note_repository())?
let total: u64 = laravel.SqlRepository.count(note_repository())?
let first: Option<Note> = laravel.SqlRepository.first(note_repository())?
let by_title: Option<Note> = laravel.SqlRepository.find_by(note_repository(), "title", sql.text("First"))?
let pinned: Vec<Note> = laravel.SqlRepository.where_eq(note_repository(), "pinned", sql.bool(true))?
let page: laravel.Page<Note> = laravel.SqlRepository.paginate(note_repository(), 1, 10)?

let updated: Option<Note> = laravel.SqlRepository.update(note_repository(), Note {
    id: created.id, title: "Edited", body: created.body.clone(), pinned: true, views: 1,
})?
let saved: Note = laravel.SqlRepository.save(note_repository(), note)?

let removed: bool = laravel.SqlRepository.delete(note_repository(), created.id.to_i64())?
let removed_count: u64 = laravel.SqlRepository.delete_where(note_repository(), "views", sql.int(0))?
```

- Values are always bound (`?`, rewritten by `sql.pg`); identifiers come from trusted repository configuration and are quoted per dialect (`"` on SQLite/PostgreSQL, backticks on MySQL). On SQLite in Blood 0.0.30, missing schema objects (tables, columns, indexes, views, triggers) fail with `sql.Error.Usage`; `sql.Error.NotFound` is reserved for missing rows.
- SQLite/PostgreSQL use `INSERT/UPDATE ... RETURNING` for one-round-trip generated ids and stored rows. MySQL (no `RETURNING`) uses `LAST_INSERT_ID()` + re-select for inserts and re-select after updates.
- `save(model)` updates by id when the row exists, otherwise inserts with that explicit id; a zero id inserts with a generated id. `insert_with_id` always uses the explicit id (and does not advance PostgreSQL identity sequences).
- Misconfiguration (wrong value count, empty table/column, empty `IN`) fails `sql.Error.Usage`; database errors propagate as typed `sql.Error` values.
- `id: u64` is idiomatic in models; use `.to_i64()` when calling repository/relationship helpers that take `i64`.

## Schema introspection

```blood
let has_notes: bool = laravel.Schema.has_table("notes")?
let tables: Vec<str> = laravel.Schema.tables()?
let columns: Vec<laravel.ColumnInfo> = laravel.Schema.columns("notes")?
let names: Vec<str> = laravel.Schema.column_names("notes")?
let has_title: bool = laravel.Schema.has_column("notes", "title")?
```

`ColumnInfo { name, data_type, nullable, primary_key }` derives `std.Json`, so schema metadata can be returned from JSON endpoints. SQLite uses `PRAGMA table_info`; PostgreSQL/MySQL use `information_schema`.

## Step-by-step: wire the Notes migration and repository

1. Add `database/migrations/0001_create_notes.blood` with the `notes_migrations()` function above (or run `laravel-blood make:migration create_notes 1`, which also registers it).
2. If you created the file manually, add its `laravel.notes_migrations()` call to `app/Services/AppService.blood:migrations()`. `make:migration` skips this step by inserting the call into the `// laravel-blood:register-migrations` block automatically.
3. Run `blood run` (boot applies migration v1) or `blood test` (boot applies it to the in-memory DB). Check the table with `curl` if you add a `/api/schema` route later.
4. Add `app/Models/Note.blood` (or put the model + repository functions in `app/Services/AppService.blood` while learning) and create actions/controllers for list/create/delete using `note_repository()`.
5. Add tests with `provide { std.sys.Clock.Fixed, std.sys.Random.Fixed, sql.sqlite.Memory, ... AppActions }`; insert/find/delete through the repository or through HTTP endpoints.
6. Reset local data anytime with `rm -f database/database.db*`.

Next: [Chapter 9 — Query builder and relationships](09-query-builder-relationships.md).
