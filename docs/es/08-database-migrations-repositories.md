# 08 — SQL, migraciones y repositorios

Laravel Bloodline se comunica con SQL a través del servicio `sql.Db` del paquete `sql`. El mismo código de repositorio, constructor de consultas, relaciones y migraciones funciona en SQLite, PostgreSQL y MySQL cambiando la capa proporcionada en `public/index.blood` o en las pruebas.

## Capas de base de datos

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

El adaptador MySQL incluido (`laravel.Mysql`) habla TCP en texto plano con `mysql_native_password` (y `caching_sha2_password` solo para cuentas con contraseña vacía, que envían una respuesta de autenticación vacía; sin TLS). `MysqlConfig.host` acepta literales IPv4/IPv6, `localhost` o nombres de host resueltos mediante `std.sys.Dns` (por ejemplo un sitio de Laravel Herd como `testing.test`). Mantén el listener de MySQL privado o termina TLS en un proxy de confianza; no lo expongas directamente a redes no confiables.

El `public/index.blood` del starter selecciona la capa según `DB_CONNECTION` (`sqlite`, `mysql`, `pgsql`/`postgres`). `.env.example` documenta todas las claves. `DB_DATABASE` usa `database/database.db` por defecto para SQLite y `laravel_bloodline` para MySQL/PostgreSQL. Para SQLite, `main` llama a `harden_sqlite_database(db_path)` antes de `sql.sqlite.Open`: si falta el archivo de base de datos se crea previamente con `0600`, la base de datos existente y los archivos `-wal`/`-shm`/`-journal` reciben `chmod` a `0600`, y SQLite deriva del archivo principal el mismo modo restringido para los nuevos archivos auxiliares.

Transacciones: envuelve el trabajo en `sql.tx_write(|mut tx: sql.Tx| -> () { provide { sql.InTx(tx.id()) } { ... } })?`. Los fallos revierten y las violaciones de unicidad/claves foráneas se manifiestan como valores `sql.Error` tipados.

## Migraciones

Las migraciones son valores puros construidos con `laravel.Migration` y aplicados mediante `laravel.Migrator`. Viven en `database/migrations/` y se devuelven desde `migrations()` en `app/Services/AppService.blood`. `laravel-blood make:migration NOMBRE [VERSION]` escribe el archivo y registra automáticamente su función `<NOMBRE>_migrations()` en `AppService.blood`; las migraciones escritas a mano se añaden a la lista `all`.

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

- Cada migración tiene una `version` positiva, un `name` corto y operaciones hacia adelante en `Migration.new(...)`.
- Helpers de columnas: `id`, `string(name, max: N, nullable:, unique:, default:)`, `text`, `integer`, `big_integer`, `boolean`, `float`, `decimal(precision:, scale:)`, `timestamp`, `date`, `json`, `binary`, `uuid`, `foreign_id(name, table, nullable:, on_delete:)`, `timestamps()`.
- **Importante:** `default:` es una expresión SQL sin procesar. Entrecomilla los valores predeterminados de tipo cadena (`default: "'draft'"`, `default: "'#4f46e5'"`); las expresiones numéricas/booleanas usan `"0"`, `"false"`, `"CURRENT_TIMESTAMP"`.
- Helpers de tabla: `drop_column`, `index(columns, name: "...")`, `unique(columns)`.
- Operaciones de migración: `create_table`, `table` (alterar), `drop_table`, `rename_table`, `index`, `drop_index`, `drop_index_on(table, name)` (seguro en MySQL), `raw`, `raw_for(dialect, sql)`, además de los constructores de reversión `down_table`, `down_create_table`, `down_drop_index`, `down_sql`.
- `TableBuilder.rename_column(from, to)` genera `ALTER TABLE ... RENAME COLUMN`; la reversión automática rechaza los renombrados, así que añade un `down_table` explícito que renombre de vuelta.
- Dialectos: SQLite usa `INTEGER PRIMARY KEY AUTOINCREMENT`; PostgreSQL usa `BIGINT GENERATED BY DEFAULT AS IDENTITY` y `VARCHAR(n)`; MySQL usa comillas invertidas, `AUTO_INCREMENT`, claves foráneas a nivel de tabla y `ENGINE=InnoDB DEFAULT CHARSET=utf8mb4`. `DROP INDEX` en MySQL requiere `ON table` (`drop_index_on` / `down_drop_index`).
- `ALTER TABLE ... ADD COLUMN` de SQLite no puede añadir un valor predeterminado no constante como `CURRENT_TIMESTAMP`; al alterar usa una columna anulable o un valor predeterminado constante.

### Aplicar, inspeccionar y revertir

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

- El seguimiento vive en `schema_migrations(version, name, checksum, batch)`. Las tablas heredadas existentes se actualizan automáticamente (`batch` con valor predeterminado 1).
- Las sumas de verificación son SHA-256 del SQL compilado hacia adelante. Editar una migración ya aplicada cambia su suma de verificación y hace que `up`/`rollback` fallen con `sql.Error.MigrationMismatch { version }`. Nunca edites una migración publicada; añade una nueva.
- Reversión automática: `create_table` → `drop_table`; `rename_table` → inversa; `index`/`unique` → eliminar índice; `table` que añade columnas/índices → eliminarlos en orden inverso. `drop_column`, `drop_table`, `drop_index` y `raw` no son invertibles automáticamente; proporciona una reversión explícita con `down_table` / `down_create_table` / `down_drop_index` / `down_sql`. Si existe cualquier operación down explícita, no se usa la inversión automática.
- `rollback` valida cada objetivo antes de ejecutar nada. `steps > 0` revierte hasta N migraciones aplicadas, de la más reciente a la más antigua; `steps == 0` revierte el lote más reciente.
- SQLite/PostgreSQL ejecutan las sentencias de cada migración junto con la actualización de seguimiento dentro de una transacción (`sql.tx_write` + `sql.InTx`). El DDL de MySQL confirma implícitamente, así que las sentencias se ejecutan directamente; un fallo a mitad de migración puede dejar DDL parcial.

Mantén las migraciones publicadas compatibles byte a byte (SQL compilado) para las bases de datos existentes; añade nuevas versiones en su lugar.

## Modelos y repositorios SQL

Define una estructura de fila que derive `sql.Row` y dos funciones pequeñas: una que codifique las columnas como `Vec<sql.Val>` (excluyendo el id) y otra que lea el id numérico.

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

Operaciones CRUD:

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

- Los valores siempre se enlazan (`?`, reescrito por `sql.pg`); los identificadores provienen de la configuración de confianza del repositorio y se entrecomillan según el dialecto (`"` en SQLite/PostgreSQL, comillas invertidas en MySQL). En SQLite con Blood 0.0.30, los objetos de esquema inexistentes (tablas, columnas, índices, vistas, triggers) fallan con `sql.Error.Usage`; `sql.Error.NotFound` está reservado para filas inexistentes.
- SQLite/PostgreSQL usan `INSERT/UPDATE ... RETURNING` para ids generados y filas almacenadas en un solo viaje de ida y vuelta. MySQL (sin `RETURNING`) usa `LAST_INSERT_ID()` + reselección para inserciones y reselección después de actualizaciones.
- `save(model)` actualiza por id cuando la fila existe; en caso contrario inserta con ese id explícito; un id cero inserta con un id generado. `insert_with_id` siempre usa el id explícito (y no avanza las secuencias de identidad de PostgreSQL).
- Una mala configuración (número incorrecto de valores, tabla/columna vacía, `IN` vacío) falla con `sql.Error.Usage`; los errores de base de datos se propagan como valores `sql.Error` tipados.
- `id: u64` es idiomático en los modelos; usa `.to_i64()` al llamar a helpers de repositorio/relaciones que aceptan `i64`.

## Introspección de esquema

```blood
let has_notes: bool = laravel.Schema.has_table("notes")?
let tables: Vec<str> = laravel.Schema.tables()?
let columns: Vec<laravel.ColumnInfo> = laravel.Schema.columns("notes")?
let names: Vec<str> = laravel.Schema.column_names("notes")?
let has_title: bool = laravel.Schema.has_column("notes", "title")?
```

`ColumnInfo { name, data_type, nullable, primary_key }` deriva `std.Json`, por lo que los metadatos del esquema pueden devolverse desde endpoints JSON. SQLite usa `PRAGMA table_info`; PostgreSQL/MySQL usan `information_schema`.

## Paso a paso: conectar la migración y el repositorio de Notes

1. Añade `database/migrations/0001_create_notes.blood` con la función `notes_migrations()` de arriba (o ejecuta `laravel-blood make:migration create_notes 1`, que también la registra).
2. Si creaste el archivo a mano, añade la llamada `laravel.notes_migrations()` en `app/Services/AppService.blood:migrations()`. `make:migration` se ahorra ese paso insertando la llamada en el bloque `// laravel-blood:register-migrations` automáticamente.
3. Ejecuta `blood run` (el arranque aplica la migración v1) o `blood test` (el arranque la aplica a la BD en memoria). Comprueba la tabla con `curl` si añades más adelante una ruta `/api/schema`.
4. Añade `app/Models/Note.blood` (o pon el modelo y las funciones de repositorio en `app/Services/AppService.blood` mientras aprendes) y crea acciones/controladores para listar/crear/eliminar usando `note_repository()`.
5. Añade pruebas con `provide { std.sys.Clock.Fixed, std.sys.Random.Fixed, sql.sqlite.Memory, ... AppActions }`; inserta/encuentra/elimina a través del repositorio o de los endpoints HTTP.
6. Restablece los datos locales en cualquier momento con `rm -f database/database.db*`.

Siguiente: [Capítulo 9 — Constructor de consultas y relaciones](09-query-builder-relationships.md).
