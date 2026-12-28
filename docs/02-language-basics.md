# 02 — Blood language basics

This chapter is a fast, practical tour of Blood 0.0.25 aimed at writing Laravel Bloodline applications. The full language guide is available with `blood guide language`, `blood guide ownership`, and `blood guide effects`.

## Files, namespaces, and visibility

Every `.blood` file belongs to a package and declares a namespace:

```blood
namespace app

pub fn greeting(name: str) -> str {
    "Hello $name"
}
```

- There are **no imports**. Call symbols with their full namespace path (`laravel.Response`, `std.json.encode`, `app.greeting`), unless they are in the current namespace or a prelude (`Vec`, `Option`, `Result`, `Map`, `Eq`).
- A namespace runs until the next `namespace` line or the end of the file.
- Use `.`, never `::`.
- `pub` exports a function, type, or field; `priv` keeps it private to the file/namespace. Mark exported fields `pub`.
- Methods use dot syntax: `pub fn Point.distance(self: Point) -> i64` where the first parameter has the receiver type.
- Constructors are ordinary associated functions: `Point.new(...)`, `Point.from_str(...)`.

In Laravel Bloodline, only `app/**` uses `namespace app`. Framework code lives under `vendor/laravel_bloodline/` with `namespace laravel`. A new vendor package should choose its own namespace (for example `namespace acme.billing`) to avoid collisions.

## Bindings, types, and strings

```blood
let count: u64 = 3          // `let` is mutable by default; never write `let mut`
let ratio: f64 = 0.75
let ok: bool = true
let label: str = "hello"
let tags: Vec<str> = ["a".clone(), "b".clone()]
let pair: (str, u64) = ("a", count)   // .0 and .1
```

- Numeric types: `u8 u16 u32 u64 i8 i16 i32 i64 f32 f64`. Annotate when a literal has no type context (`3u64`, `0.75`).
- There is no `as`; convert with `.to_u64()`, `.to_i64()`, `.to_u8()`, `.to_f64()`.
- Strings use interpolation: `"Hello $name"`, `"${user.name}"`, or `"${count} items"`. Use `$$` for a literal dollar sign.
- Raw strings avoid escapes: `r#"<p>{{ name }}</p>"#`. If the contents contain `"#`, add more hashes: `r##"... "# ..."##`.
- Append with `s.push(part)` (there is no `+` on strings). `std.text.join(parts, ", ")` joins a list.
- `std.text.show(value)` renders a `Show` value as an owned string; `std.text.push_u64(mut s, n)` / `push_i64` append numbers to a string.
- Use `//` and `///` for comments; `/* */` is not supported. Semicolons are optional and normally omitted.

## Structs, enums, and derives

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

- Struct fields can have defaults: `pub role: str = "member"`. Constructors can omit defaulted fields.
- `@derive(Copy)` makes a small value struct copyable; `@derive(Eq, Show, std.Json, sql.Row)` add equality/display, JSON, and SQL row decoding. Derive `Copy` when all fields are copyable and copying is intended; otherwise the value is move-only/affine.
- Enumerations are exhaustively matched. A single named field can be constructed positionally: `Option.Some(x)`, `.Some(x)` when the type is known, `.Ok(v)`, `.Err(e)`. Units use `.None` or the enum shortcut `.Done`.

## Pattern matching and control flow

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

- `if` and `match` are expressions; the last expression in a block is the return value (tail return). `return expr` exits early.
- `x is .A | .B` tests variants without binding. `let .Some(v) = x else { ... }` requires an early exit.
- Loops: `for i in 0..n { }` (exclusive), `1..=n` (inclusive), `for item in items { }` borrows each element, `for item in move items { }` consumes the vector, `for item in mut items { }` edits in place. `while cond { }` and stateful `loop (state...) { ... continue(next) }` are available. Loops can take an `else` block when a search finds nothing.
- There is no `let mut`; local bindings are mutable. Parameters are read-only borrows unless declared `mut` or `move`.

## Functions, failures, and effects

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

- Signatures put the return type first, then `needs { Services }` (host/framework services used by the body), then `fails { Errors }` (possible failure types).
- `?` propagates a failure. On `Option<T>` it only makes sense in a function returning `Option`; in tests/functions with `fails` it raises the error for `Result`-style failures.
- `??` supplies a fallback for a failure or `.None`.
- `try { expr? } catch { Pattern => value, _ => ? }` converts failures into values. The catch-all `_ => ?` re-raises anything not handled. Avoid silently swallowing errors in library code unless a fallback is intentional.
- Error types are structs/enums deriving `Eq`/`Show` (or `std.Malformed`, `std.sys.IoError`, `sql.Error`, `std.json.Bad`).

Effects (`needs`/`fails`/`provide`) are how Laravel Bloodline reaches databases, sessions, cache, mail, and logs without globals. Chapter 3 explains services and layers in depth.

## Closures and generics

```blood
let doubled: Vec<u64> = [1, 2, 3].map { n => n * 2 }
let evens: Vec<u64> = doubled.filter { n => n % 2 == 0 }
let total: u64 = evens.fold(0, { acc, n => acc + n })
```

- Closures are passed directly to calls (`xs.filter { x => ... }`). A stored function pointer (`fn(T) -> U`) cannot capture local variables.
- Generic functions declare bounds: `fn twice<T>(x: T, f: T -> T) -> T { f(f(x)) }`. In Blood 0.0.25 plain `<T>` requires `Discard`; use `<T: ?Discard>` when linear values are allowed.
- Stored callbacks returning owning values from borrowed arguments use `move` parameters and often need `.clone()` at the caller boundary; the framework shows this pattern in `Application.handle_owned` and `Queue.work`.

## Ownership in one page

Blood checks ownership at compile time. The practical rules for application code are:

1. **Parameters borrow by default.** Reading a `str`, `Vec<T>`, or struct inside a function is free. To mutate a parameter, declare `mut x: T` and call `f(mut x)`. To consume it, declare `move x: T` and call `f(move x)`.
2. **Dot receivers are automatic.** `response.with_header("X-Id", "1")` consumes and returns the response; `session.put("key", "value")` mutates the session via `mut session` parameter and automatic mut at the dot call.
3. **Views are borrows.** A `for item in items` loop variable or a `let` binding from a borrowed field is a view. Clone when you need to keep it beyond the lender: `item.name.clone()`. Read-only helper calls usually borrow automatically; adding `.clone()` on a borrowed argument is flagged by `blood lint` as a needless copy.
4. **`.clone()` is explicit for owned values.** Strings and structs are affine; clone when two owners need the same data, or when passing a field out of a borrowed struct into an owned result.
5. **`Option<T>` and `Result<T, E>` move.** `o ?? fallback` consumes `o`; `match move o { ... }` explicitly consumes. Use `.clone()` on an option if you still need it later.
6. **`Shared<Mutex<T>>`** is used by `.Memory` service layers for cross-request state. Closures passed to `std.sync.Shared.with_mutex` declare `|mut data: T|` even when they only read.

Common compiler errors and fixes:

| Diagnostic | Fix |
| --- | --- |
| `untyped_literal` | Add a type annotation or numeric suffix. |
| `unbound_name` | Check spelling and namespace prefix (`app.fn` from `namespace laravel`, `laravel.fn` from `namespace app`). |
| `dot_call` | Method missing; check the `blood guide std` signature or `.get_view`/`.to_str` naming. |
| `moved_read_param` | Declare the parameter `move`/`mut` and annotate the call site, or `.clone()` the value in the signature/body. |
| `unhandled_failure` | Add `?`, handle with `try`/`catch` or `??`, or add the error to `fails`. |
| `service_wiring` / `missing_provider` | Add `needs { Service }` or provide the layer in `provide { ... }`. |
| `syntax_error` around raw strings | Add hashes to the delimiter (`r##"..."##`) if the text contains `"#`. |

## Exercises

1. Write a pure function `slugify(text: str) -> str` that lowercases, trims, and replaces spaces with hyphens. Add a test block for it (`blood test` runs inline `test "..." { ... }` blocks in package files too).
2. Add a struct `Summary { count: u64, label: str }` with `@derive(Show, Eq)` and a `summary(items: Vec<str>) -> Summary` function. Test edge cases such as an empty list.
3. Deliberately trigger `moved_read_param` and fix it once with `move` and once with `.clone()` so you can recognize the pattern.

Next: [Chapter 3 — Project layout and effects](03-project-layout-and-effects.md).
