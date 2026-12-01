# Backlog

Roadmap from proof of concept to a usable libmongoc binding, tracked in
[issue #3](https://github.com/tarides/mongoc-ocaml/issues/3). One item per
session, current task first. Items are ordered so that what others depend on
comes first: the build, then the API shape (errors, ownership) with the test
and benchmark harnesses, then BSON, then API coverage, then release.

## Build against libmongoc 2.x

Issue: [#4](https://github.com/tarides/mongoc-ocaml/issues/4)

`lib/dune` and `lib/bson/dune` ask pkg-config for `libmongoc-1.0` and
`libbson-1.0`; libmongoc 2.x installs `mongoc2.pc` and `bson2.pc`. The package
does not build on Ubuntu 26.04 (`libmongoc-dev` 2.2.2) nor against Homebrew's
default `mongo-c-driver` (2.5.10). Every C function bound today still exists in
the 2.2.2 headers, but `bson_error_t` changed: `message` is now 503 bytes
followed by a `reserved` byte, while `lib/bson/type_description.ml` declares
504. `ubuntu-latest` (26.04) and `macos-latest` now ship 2.x, so every CI
workflow on `main` fails; the mongosh step also fails on 26.04 (no `apt-key`).

First decision: 2.x only (proposed) or 1.x and 2.x through a
dune-configurator probe. Then update both dune stanzas, the `bson_error_t`
declaration, the opam depexts in `mongoc.opam.template`, and the CI jobs.

Done when `dune build @all` and `dune build @test-mongo` pass locally against
2.2.2 and CI is green on Linux and macOS.

## Fix the opam build commands

Issue: [#5](https://github.com/tarides/mongoc-ocaml/issues/5)

`mongoc.opam.template` starts `build:` with `[ "pkgconfig" "libmongoc" ]`.
There is no `pkgconfig` executable and `libmongoc` is not a pkg-config module,
so `opam install mongoc` fails on it. `conf-pkg-config` and dune's pkg-config
resolver already cover the need: remove the step. CI only runs
`opam install --deps-only` then `dune build`, so add a job running
`opam install .` to exercise the real build commands. opam-repository's CI
also rejects `depexts` outside a `conf-*` package, so publishing needs a
`conf-libmongoc` package (removed in d2be269).

Done when `opam install .` succeeds locally and in CI.

## Uniform error handling for client creation

Issue: [#6](https://github.com/tarides/mongoc-ocaml/issues/6)

`Client.new_` and `Client.new_from_uri` return `option`, while the rest of the
API returns `result` with a `Bson.Error.t`. `Client.new_from_uri_with_error`
already returns a `result`: drop `new_` and `new_from_uri`, keep
`Uri.new_with_error` followed by `Client.new_from_uri_with_error` (possibly
under a shorter name). Nothing outside `lib/` calls the `option` variants.
`Bson.Error.t` itself needs fixing too: `message` returns the 504-byte buffer
with its NUL padding, and errors are raw pointers compared by address, with no
printer.

Done when no function of `Mongoc` signals failure with `option`, and the cram
test passes.

## Unit test harness against MongoDB

Issue: [#7](https://github.com/tarides/mongoc-ocaml/issues/7)

Only the `omong` cram test exercises the binding. Add a per-module test
executable (alcotest or plain asserts) run by the `test-mongo` alias, which CI
already backs with a MongoDB 8.0 service. Cover what is bound today: URI
parsing, client, database and collection names, find/cursor,
`count_documents`, `insert_one`, `insert_many`, drop. Later items add their
tests here.

Done when `dune build @test-mongo` runs the new tests in CI.

## Benchmark harness

Issue: [#8](https://github.com/tarides/mongoc-ocaml/issues/8)

A baseline before the ownership and BSON work changes performance. The
ownership item must choose between a borrowed-document type and copying
cursor documents, and finalisers add GC cost; item "Native BSON construction"
exists because every document goes through JSON at the boundary. Both need
numbers from the current code to compare against.

Measure:

- BSON from and to JSON (no server needed).
- `find` with cursor iteration over N documents.
- `insert_one` called N times against `insert_many`.
- The same operations written directly in C against libmongoc, so the
  difference is the binding's own cost.

Reuse the `test-mongo` alias and CI's MongoDB service. Timings on shared CI
runners are unreliable: CI only builds the benchmarks and runs each briefly so
they do not rot; real numbers are run and recorded locally.

Done when the suite runs locally, CI builds and smoke-runs it, and the first
numbers are recorded.

## AddressSanitizer run

Issue: [#9](https://github.com/tarides/mongoc-ocaml/issues/9)

Add a CI job (or a dune alias) that runs the tests with AddressSanitizer
enabled for the C stubs (e.g. `-fsanitize=address` in the ctypes build flags,
or `LD_PRELOAD` of libasan), to catch leaks and use-after-free at the C
boundary. Needed before the ownership work below, which is where such bugs
appear.

Done when the job runs and is clean on the current code, or the leaks it
finds are listed as backlog items.

## Ownership: finalisers or scoped functions

Issue: [#10](https://github.com/tarides/mongoc-ocaml/issues/10)

Clients, collections, cursors, URIs and documents need explicit `destroy`
calls today, and nothing prevents a double free. Attach finalisers (or provide
`with_*` scoped functions) with these constraints:

- Collections and databases keep a pointer to their client. A child value must
  hold a reference to its parent, otherwise a finaliser can free a client
  whose collection is still reachable.
- `Cursor.next` returns a document owned by the cursor and valid only until
  the next call, yet typed as an ordinary `Bson.t`; every document from one
  cursor is the same pointer, so collecting them into a list yields N copies
  of the last one. Give borrowed documents their own type, or copy them.
- `insert_one`/`insert_many` replies are OCaml-allocated `bson_t` structs
  (`Ctypes.make`). Like documents from `bson_new_from_json`, they are released
  with `bson_destroy`, but the struct itself belongs to the GC and must not be
  freed.

Done when no public `destroy` is needed for correctness, the tests and the
ASan job pass, and the README describes the ownership model.

## Native BSON construction and iteration

Issue: [#11](https://github.com/tarides/mongoc-ocaml/issues/11)

`Bson` only converts to and from JSON strings, so every document is parsed and
printed at the boundary and loses type information. Bind `bson_new`,
`bson_append_*` and `bson_iter_*`.

Done when a document can be built and read without JSON, with tests, and the
benchmarks show the gain over the JSON path.

## OCaml view of BSON values

On top of the native binding, an OCaml type for BSON values with exact types:
`int32`/`int64`, `double`, `Decimal128`, `date_time`, `ObjectId`, binary,
nested documents and arrays. Two visible consequences:

- Doubles print with the shortest representation that reads back to the same
  value. libbson formats them with `"%.20g"`, which is why the cram test shows
  `28902.48` as `28902.479999999999563`.
- Values can be stored as `Decimal128`; let `omong import` use it for decimal
  columns.

Done when `omong` uses the OCaml view, the cram test output shows
`28902.48`, and the benchmarks measure the cost of converting to and from the
OCaml type, so the view does not undo the gain of native construction.

## BSON round-trip and property tests

OCaml value → BSON → OCaml value is the identity, checked with qcheck
generators over the value type, including edge cases (NaN, infinities,
`-0.0`, int64 limits, deep nesting, non-ASCII keys).

Done when the qcheck suite runs in `dune runtest` (no server needed).

## Read preferences, read concerns, write concerns

`Read_prefs.t` exists but has no constructor (`mongoc_read_prefs_new` is not
bound), so the `?read_prefs` arguments of `find` and `count_documents` cannot
be used. Bind read preferences, `mongoc_read_concern_t` and
`mongoc_write_concern_t`, and expose them on client, database and collection.

## Update and delete

Bind `update_one`, `update_many`, `replace_one`, `delete_one`, `delete_many`.

## find_and_modify, aggregate, estimated_document_count

Bind `mongoc_collection_find_and_modify_with_opts`,
`mongoc_collection_aggregate` and `mongoc_collection_estimated_document_count`.

## Commands

Bind `mongoc_client_command_simple` and `mongoc_database_command_simple`.

## Indexes

Bind `mongoc_collection_create_indexes_with_opts`.

## Bulk operations

Bind `mongoc_bulk_operation_t`, and add a benchmark comparing bulk writes
with `insert_many`.

## Release the runtime lock during network calls

No `concurrency` is set on the ctypes stanzas, so dune's default
(`sequential`) holds the OCaml runtime lock during every blocking call, and
other threads of the domain stall. Generate the network-touching stubs with
`(concurrency unlocked)`; this may require splitting `Function_description`
into blocking and non-blocking groups. Releasing and retaking the lock costs
something on every call: benchmark it on cheap calls (that cost is what
justifies the split), and benchmark throughput with several threads.
Prerequisite for the client pool.

## Client pool

`mongoc_client_t` is not thread-safe; programs using several domains or
threads need `mongoc_client_pool_t`. Bind it, with a test using several
domains and a benchmark of throughput as the number of domains grows.

## Sessions and transactions

Bind `mongoc_client_session_t` and the transaction functions.

## Change streams

Bind `watch` on client, database and collection.

## Publish on opam

Update the README (it still says "very limited"), tag a release and submit to
opam-repository. Requires "Fix the opam build commands".
