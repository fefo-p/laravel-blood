# 02 — Conceptos básicos del lenguaje Blood

Este capítulo es un recorrido rápido y práctico por Blood 0.0.30 orientado a escribir aplicaciones de Laravel Bloodline. La guía completa del lenguaje está disponible con `blood guide language`, `blood guide ownership` y `blood guide effects`.

## Archivos, espacios de nombres y visibilidad

Cada archivo `.blood` pertenece a un paquete y declara un espacio de nombres:

```blood
namespace app

pub fn greeting(name: str) -> str {
    "Hello $name"
}
```

- **No hay imports**. Llama a los símbolos con su ruta completa de espacio de nombres (`laravel.Response`, `std.json.encode`, `app.greeting`), a menos que estén en el espacio de nombres actual o en el preludio (`Vec`, `Option`, `Result`, `Map`, `Eq`).
- Un espacio de nombres continúa hasta la siguiente línea `namespace` o el final del archivo.
- Usa `.`, nunca `::`.
- `pub` exporta una función, tipo o campo; `priv` lo mantiene privado al archivo/espacio de nombres. Marca los campos exportados como `pub`.
- Los métodos usan sintaxis de punto: `pub fn Point.distance(self: Point) -> i64` donde el primer parámetro tiene el tipo del receptor.
- Los constructores son funciones asociadas ordinarias: `Point.new(...)`, `Point.from_str(...)`.

En Laravel Bloodline, solo `app/**` usa `namespace app`. El código del framework vive en `vendor/laravel_bloodline/` con `namespace laravel`. Un nuevo paquete de vendor debe elegir su propio espacio de nombres (por ejemplo `namespace acme.billing`) para evitar colisiones.

## Vinculaciones, tipos y cadenas

```blood
let count: u64 = 3          // `let` is mutable by default; never write `let mut`
let ratio: f64 = 0.75
let ok: bool = true
let label: str = "hello"
let tags: Vec<str> = ["a".clone(), "b".clone()]
let pair: (str, u64) = ("a", count)   // .0 and .1
```

- Tipos numéricos: `u8 u16 u32 u64 i8 i16 i32 i64 f32 f64`. Anota cuando un literal no tiene contexto de tipo (`3u64`, `0.75`).
- No hay `as`; convierte con `.to_u64()`, `.to_i64()`, `.to_u8()`, `.to_f64()`.
- Las cadenas usan interpolación: `"Hello $name"`, `"${user.name}"` o `"${count} items"`. Usa `$$` para un signo de dólar literal.
- Las cadenas sin procesar evitan escapes: `r#"<p>{{ name }}</p>"#`. Si el contenido contiene `"#`, agrega más almohadillas: `r##"... "# ..."##`.
- Agrega con `s.push(part)` (no hay `+` en cadenas). `std.text.join(parts, ", ")` une una lista.
- `std.text.show(value)` renderiza un valor `Show` como una cadena propia; `std.text.push_u64(mut s, n)` / `push_i64` agregan números a una cadena.
- Usa `//` y `///` para comentarios; `/* */` no es compatible. Los punto y coma son opcionales y normalmente se omiten.

## Structs, enums y derives

```blood
@derive(Copy, Eq, Show)
pub struct Point {
    pub x: i64,
    pub y: i64,
}

@derive(Eq, Show)
pub enum Status {
    Todo,
    Doing,
    Done { at: u64 },
}

let p: Point = Point { x: 1, y: 2 }
let q: Point = Point { x: 5, ..p }   // remaining fields from p
let done: Status = Status.Done { at: 100 }
```

- Los campos de struct pueden tener valores predeterminados: `pub role: str = "member"`. Los constructores pueden omitir campos con valor predeterminado.
- `@derive(Copy)` hace que un struct de valor pequeño sea copiable; `@derive(Eq, Show, std.Json, sql.Row)` agregan igualdad/visualización, JSON y decodificación de filas SQL. Deriva `Copy` cuando todos los campos son copiables y la copia es intencional; de lo contrario, el valor es de solo movimiento/afín.
- Las enumeraciones se emparejan de forma exhaustiva. Un único campo con nombre se puede construir posicionalmente: `Option.Some(x)`, `.Some(x)` cuando el tipo es conocido, `.Ok(v)`, `.Err(e)`. Las unidades usan `.None` o el atajo de enum `.Done`.

## Coincidencia de patrones y flujo de control

```blood
let maybe: Option<u64> = .Some(7)
if maybe is .Some(value) {
    assert value == 7
}

let label: str = match maybe {
    .Some(v) if v > 5 => "big",
    .Some(_) => "small",
    .None => "missing",
}

let .Some(n) = maybe else {
    return
}
```

- `if` y `match` son expresiones; la última expresión de un bloque es el valor de retorno (retorno final). `return expr` sale antes.
- `x is .A | .B` prueba variantes sin vincular. `let .Some(v) = x else { ... }` requiere una salida temprana.
- Bucles: `for i in 0..n { }` (exclusivo), `1..=n` (inclusivo), `for item in items { }` toma prestado cada elemento, `for item in move items { }` consume el vector, `for item in mut items { }` edita en el lugar. `while cond { }` y el bucle con estado `loop (state...) { ... continue(next) }` están disponibles. Los bucles pueden llevar un bloque `else` cuando una búsqueda no encuentra nada.
- No hay `let mut`; las vinculaciones locales son mutables. Los parámetros son préstamos de solo lectura a menos que se declaren `mut` o `move`.

## Funciones, fallos y efectos

```blood
pub fn divide(total: i64, by: i64) -> f64 fails { std.Malformed } {
    if by == 0 {
        fail std.Malformed { at: 0 }
    }
    total.to_f64() / by.to_f64()
}

fn read_optional(value: Option<u64>) -> u64 {
    value ?? 0
}

fn use_it() -> u64 {
    let answer: u64 = try { divide(10, 2)? } catch { _ => 0 }.to_u64()
    answer
}
```

- Las firmas ponen primero el tipo de retorno, luego `needs { Services }` (servicios del host/framework usados por el cuerpo), luego `fails { Errors }` (tipos de fallo posibles).
- `?` propaga un fallo. En `Option<T>` solo tiene sentido en una función que devuelve `Option`; en pruebas/funciones con `fails`, lanza el error para fallos al estilo `Result`.
- `??` proporciona un valor de respaldo para un fallo o `.None`.
- `try { expr? } catch { Pattern => value, _ => ? }` convierte fallos en valores. El `_ => ?` general vuelve a lanzar cualquier cosa no manejada. Evita tragar errores silenciosamente en código de biblioteca a menos que el valor de respaldo sea intencional.
- Los tipos de error son structs/enums que derivan `Eq`/`Show` (o `std.Malformed`, `std.sys.IoError`, `sql.Error`, `std.json.Bad`).

Los efectos (`needs`/`fails`/`provide`) son la forma en que Laravel Bloodline accede a bases de datos, sesiones, caché, correo y registros sin globales. El capítulo 3 explica los servicios y las capas en profundidad.

## Closures y genéricos

```blood
let doubled: Vec<u64> = [1, 2, 3].map { n => n * 2 }
let evens: Vec<u64> = doubled.filter { n => n % 2 == 0 }
let total: u64 = evens.fold(0, { acc, n => acc + n })
```

- Las closures se pasan directamente a las llamadas (`xs.filter { x => ... }`). Un puntero a función almacenado (`fn(T) -> U`) no puede capturar variables locales.
- Las funciones genéricas declaran límites: `fn twice<T>(x: T, f: T -> T) -> T { f(f(x)) }`. En Blood 0.0.30, un simple `<T>` requiere `Discard`; usa `<T: ?Discard>` cuando se permiten valores lineales.
- Los callbacks almacenados que devuelven valores propios desde argumentos prestados usan parámetros `move` y a menudo necesitan `.clone()` en el límite del llamador; el framework muestra este patrón en `Application.handle_owned` y `Queue.work`.

## Propiedad en una página

Blood verifica la propiedad en tiempo de compilación. Las reglas prácticas para el código de aplicación son:

1. **Los parámetros se toman prestados por defecto.** Leer un `str`, `Vec<T>` o struct dentro de una función es gratis. Para mutar un parámetro, declara `mut x: T` y llama a `f(mut x)`. Para consumirlo, declara `move x: T` y llama a `f(move x)`.
2. **Los receptores de punto son automáticos.** `response.with_header("X-Id", "1")` consume y devuelve la respuesta; `session.put("key", "value")` muta la sesión mediante el parámetro `mut session` y la mutación automática en la llamada con punto.
3. **Las vistas son préstamos.** Una variable de bucle `for item in items` o una vinculación `let` de un campo prestado es una vista. Clona cuando necesites conservarla más allá del prestamista: `item.name.clone()`. Las llamadas a helpers de solo lectura normalmente toman prestado automáticamente; agregar `.clone()` en un argumento prestado se marca en `blood lint` como una copia innecesaria.
4. **`.clone()` es explícito para valores propios.** Las cadenas y los structs son afines; clona cuando dos propietarios necesiten los mismos datos, o al pasar un campo fuera de un struct prestado hacia un resultado propio.
5. **`Option<T>` y `Result<T, E>` se mueven.** `o ?? fallback` consume `o`; `match move o { ... }` consume explícitamente. Usa `.clone()` en una opción si aún la necesitas más adelante.
6. **`Shared<Mutex<T>>`** lo usan las capas de servicio `.Memory` para estado entre peticiones. Las closures pasadas a `std.sync.Shared.with_mutex` declaran `|mut data: T|` incluso cuando solo leen.

Errores comunes del compilador y correcciones:

| Diagnóstico | Corrección |
| --- | --- |
| `untyped_literal` | Agrega una anotación de tipo o un sufijo numérico. |
| `unbound_name` | Revisa la ortografía y el prefijo del espacio de nombres (`app.fn` desde `namespace laravel`, `laravel.fn` desde `namespace app`). |
| `dot_call` | Falta el método; revisa la firma en `blood guide std` o los nombres `.get_view`/`.to_str`. |
| `moved_read_param` | Declara el parámetro `move`/`mut` y anota el sitio de llamada, o aplica `.clone()` al valor en la firma/cuerpo. |
| `unhandled_failure` | Agrega `?`, maneja con `try`/`catch` o `??`, o agrega el error a `fails`. |
| `service_wiring` / `missing_provider` | Agrega `needs { Service }` o proporciona la capa en `provide { ... }`. |
| `syntax_error` alrededor de cadenas sin procesar | Agrega almohadillas al delimitador (`r##"..."##`) si el texto contiene `"#`. |

## Ejercicios

1. Escribe una función pura `slugify(text: str) -> str` que convierta a minúsculas, recorte y reemplace espacios con guiones. Agrega un bloque de prueba para ella (`blood test` también ejecuta bloques `test "..." { ... }` en línea dentro de archivos de paquete).
2. Agrega un struct `Summary { count: u64, label: str }` con `@derive(Show, Eq)` y una función `summary(items: Vec<str>) -> Summary`. Prueba casos límite como una lista vacía.
3. Provoca deliberadamente `moved_read_param` y corrígelo una vez con `move` y otra con `.clone()` para que puedas reconocer el patrón.

Siguiente: [Capítulo 3 — Estructura del proyecto y efectos](03-project-layout-and-effects.md).
