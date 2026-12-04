# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Build and test commands

```sh
opam exec -- dune build @all         # Build everything
opam exec -- dune runtest            # Server-free tests
opam exec -- dune build @test-spec   # Spec tests without a server
MONGOC_TEST_URI=mongodb://localhost:27017 opam exec -- dune build @test-mongo  # Server tests and the cram test
MONGOC_TEST_URI=mongodb://localhost:27017 opam exec -- dune build @bench-smoke # Each task once (N = 10), then on Linux 3 times under the malloc shim, failing on a C leak
opam exec -- dune exec test/bench/bench.exe -- --help                          # Full benchmark runs: see test/bench/README.md
opam exec -- dune exec bin/omong.exe # Run the CLI tool
opam exec -- dune fmt                # Auto-format (ocamlformat 0.27.0)
```

`@test-spec`, `@test-mongo` and the benchmarks need the `test/specifications` submodule.

Without `MONGOC_TEST_URI`, `@test-mongo` skips the server tests when no server answers at `localhost:27017`, and does not run the cram test `bin/omong.t`, which exercises the `omong` CLI.

The build needs libmongoc and libbson 2.x, found through the pkg-config modules `mongoc2` and `bson2`; 1.x is not supported.

ocamlformat 0.27.0 requires OCaml < 5.4. When the default switch has a newer compiler, run formatting from a switch that has ocamlformat 0.27.0, with its own build directory: `opam exec --switch=<switch> -- dune fmt --build-dir=<dir>`.

## Architecture

This is an OCaml binding for [libmongoc](https://mongoc.org/) (the MongoDB C client library), using **dune ctypes** to generate FFI stubs at build time.

### Libraries

- **`bson`** (`lib/bson/`) — Binding of libbson. Exposed publicly as `Mongoc.Bson`.
- **`mongoc`** (`lib/`) — Binding of libmongoc. Depends on `bson`. The public API is `Mongoc` (`lib/mongoc.mli`).
- **`omong`** (`omong/`) — Library implementing CLI commands (list, find, drop, import) on top of `Mongoc`.
- **`bin/omong.exe`** (`bin/`) — CLI entry point using Cmdliner.
- **`test/`** — Tests, with alcotest:
  - `unit.ml` (runtest): server-free tests, such as the `bson_error_t` declaration and the linked version; `versions.exe` prints the linked library versions. A test that needs its own `init` state gets its own `test` stanza, and server-free cram tests go in `test/` (they join runtest).
  - `spec/` (`@test-spec`): connection-string, URI-options, credential-disclosure and BSON corpus tests from the `test/specifications` submodule, with tables of libmongoc's known deviations in `support/spec.ml`.
  - `server/` (`@test-mongo`): tests against a server, each in a database of its own, and CRUD spec cases.
  - `support/`: the `mongoc_test` library, which finds the server (`MONGOC_TEST_URI`), names databases, scopes handles, compares JSON, and runs a suite between one `Mongoc.init` and `Mongoc.cleanup`.
  - `bench/` (`@bench-smoke`, `@bench`): the benchmark harness. DriverBench tasks and micro-benchmarks through `Mongoc` (`tasks_ocaml.ml`) and, call for call, in C (`tasks_c.ml`, `bench_stubs.c`), timed by the spec's loop (`loop.ml`), with GC counters and, under the `LD_PRELOAD` shim `malloc_count.c`, C-heap counters. Datasets are read from the submodule's tarballs at run time; TWEET and the LDJSON line are replaced by synthetic documents (`synthetic.ml`). Runs write their JSON outside `lab/results/`; a recorded run is a `lab/results/<date>-<commit>-<name>.md` with the run's JSON gzipped beside it and one line in `lab/notebook.md`, never overwritten.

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
