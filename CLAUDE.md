# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Build and test commands

```sh
opam exec -- dune build @all         # Build everything
opam exec -- dune runtest            # Server-free tests in test/ (bson_error_t layout, linked versions)
opam exec -- dune build @test-mongo  # Run cram tests (requires a running MongoDB on localhost:27017; not part of runtest)
opam exec -- dune exec bin/omong.exe # Run the CLI tool
opam exec -- dune fmt                # Auto-format (ocamlformat 0.27.0)
```

Cram tests are in `bin/omong.t` and exercise the `omong` CLI against a live MongoDB instance.
Server-free tests are in `test/` and run under `dune runtest`.

The build needs libmongoc and libbson 2.x, found through the pkg-config modules `mongoc2` and `bson2`; 1.x is not supported.

ocamlformat 0.27.0 requires OCaml < 5.4. When the default switch has a newer compiler, run formatting from a switch that has ocamlformat 0.27.0, with its own build directory: `opam exec --switch=<switch> -- dune fmt --build-dir=<dir>`.

## Architecture

This is an OCaml binding for [libmongoc](https://mongoc.org/) (the MongoDB C client library), using **dune ctypes** to generate FFI stubs at build time.

### Libraries

- **`bson`** (`lib/bson/`) — Binding of libbson. Exposed publicly as `Mongoc.Bson`.
- **`mongoc`** (`lib/`) — Binding of libmongoc. Depends on `bson`. The public API is `Mongoc` (`lib/mongoc.mli`).
- **`omong`** (`omong/`) — Library implementing CLI commands (list, find, drop, import) on top of `Mongoc`.
- **`bin/omong.exe`** (`bin/`) — CLI entry point using Cmdliner.
- **`test/`** — Server-free tests: `bson_error.exe` checks the `bson_error_t` declaration against the libbson headers used at build time, and `versions.exe` prints the linked libmongoc and libbson versions.

### ctypes binding pattern (applies to both `lib/` and `lib/bson/`)

Each library follows the same dune-ctypes structure:

1. **`type_description.ml`** — `Types` functor: declares C struct types via `Ctypes.TYPE`.
2. **`function_description.ml`** — `Functions` functor: declares C foreign functions via `Ctypes.FOREIGN`, referencing types from `Types_generated`.
3. Dune generates `Types_generated`, `C` (entry point), and stub C code automatically.

The high-level OCaml API in `mongoc.ml`/`bson.ml` wraps the generated `C.Functions.*` calls with idiomatic OCaml types (options, results, etc.). C functions with `_with_opts` suffixes become OCaml functions with optional parameters.

### C flags

- `lib/bson/dune` gets libbson's flags from dune's `pkg_config` resolver (`bson2`).
- `lib/dune` uses `vendored` flags written by `lib/config/discover.ml` (dune-configurator). It queries `mongoc2` and leaves out the `-l` flags that `bson2` already gives, so that executables do not link libbson twice (the macOS linker warns about duplicate libraries).

### Mutually recursive modules

`mongoc.ml` uses `module rec` for `Cursor`, `Collection`, `Database`, and `Client` because they reference each other's types (e.g., `Collection.find` returns a `Cursor.t`, `Database.get_collection` returns a `Collection.t`).

## Naming convention

C function prefixes map to OCaml modules: `mongoc_client_*` → `Mongoc.Client.*`, `bson_*` → `Mongoc.Bson.*`.
