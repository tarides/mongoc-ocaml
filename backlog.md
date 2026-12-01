# Backlog

Roadmap from proof of concept to a usable libmongoc binding, tracked in
[issue #3](https://github.com/tarides/mongoc-ocaml/issues/3). One item per
session, current task first. Items are ordered so that what others depend on
comes first: the build, then the test and benchmark harnesses, then the API
shape (errors, AddressSanitizer, ownership), then BSON, then API coverage,
then release. Each of the first eight items has an issue holding its full
context, options and open questions.

## Build against libmongoc 2.x

Issue: [#4](https://github.com/tarides/mongoc-ocaml/issues/4)

`lib/dune` and `lib/bson/dune` ask pkg-config for `libmongoc-1.0` and
`libbson-1.0`; libmongoc 2.x installs `mongoc2.pc` and `bson2.pc`. The package
does not build on Ubuntu 26.04 (`libmongoc-dev` 2.2.2) nor against Homebrew's
default `mongo-c-driver` (2.5.10). Every C function bound today still exists in
the 2.2.2 headers, but `bson_error_t` changed: `message` is now 503 bytes
followed by a `reserved` byte, while `lib/bson/type_description.ml` declares
504. `ubuntu-latest` (26.04) and `macos-latest` now install 2.x (from apt and
Homebrew), so the build and documentation workflows on `main` fail; the test
workflow fails earlier, because `apt-key` no longer exists on 26.04.

Decided (2026-12-01): 2.x only. Set `external_library_name` to `mongoc2`
and `bson2`, fix the `bson_error_t` declaration, and repair the CI jobs
(including the mongosh installation). Platforms that ship only 1.x fail
cleanly through the `conf-libmongoc` package of the next item.

Done when `dune build @all` and `dune build @test-mongo` pass locally against
2.2.2, CI is green on Linux and macOS, and ocaml-ci is green on the platforms
that ship 2.x, with the 1.x-only platforms either still green or explicitly
excluded.

## Fix the opam build commands

Issue: [#5](https://github.com/tarides/mongoc-ocaml/issues/5)

`mongoc.opam.template` starts `build:` with `[ "pkgconfig" "libmongoc" ]`.
There is no `pkgconfig` executable and `libmongoc` is not a pkg-config module,
so `opam install mongoc` fails on it. `conf-pkg-config` and dune's pkg-config
resolver already cover the need: remove the step. CI only runs
`opam install --deps-only` then `dune build`, so add a job running
`opam install .` to exercise the real build commands. opam-repo-ci's lint
reports an error (`InvalidConfPackage`) for `depexts` outside a `conf-*`
package. Decided (2026-12-01): submit a separate `conf-libmongoc` package to
opam-repository, checking `pkg-config --print-errors --exists mongoc2` and
carrying the depexts; `mongoc` depends on it and drops its own. The
`available:` arch clause is broken: `"ocaml" < "5.0.0"` compares two string
literals and is always false, so every 32-bit platform is excluded.

Done when `opam install .` succeeds locally and in CI, and `opam-ci-check lint`
reports no error other than an accepted `InvalidConfPackage`.

## Unit test harness against MongoDB

Issue: [#7](https://github.com/tarides/mongoc-ocaml/issues/7)

Only the `omong` cram test exercises the binding. Add per-module tests: those
that need no server (URI parsing against the connection-string spec tests,
invalid JSON, BSON corpus round trips) under `dune runtest`, those that need a
server (client, database and collection names, find/cursor,
`count_documents`, `insert_one`, `insert_many`, drop) under the server alias,
which CI backs with a MongoDB 8.0 service. Later items add their tests here.
`mongoc_init`/`mongoc_cleanup` run once per process: `init` after `cleanup`
aborts the next operation. Decided (2026-12-01): spec test files come from a
pinned git submodule of `mongodb/specifications`, kept out of the release
tarball and run in a dedicated alias, while MongoDB is asked whether
third-party drivers may use them like its own drivers do
([mongodb/specifications#2017](https://github.com/mongodb/specifications/issues/2017)).

Pending upstream: check #2017 for an answer; if there is none by 2026-12-29,
open a DRIVERS ticket on jira.mongodb.org linking to it. Once MongoDB answers,
either vendor the spec files and run their tests under `dune runtest`, or
record in the README that they stay in the submodule. This follow-up does not
block the rest of the item.

Done when the server tests run in CI against a server, and the server-free
tests run in `dune runtest`.

## Benchmark harness

Issue: [#8](https://github.com/tarides/mongoc-ocaml/issues/8)

A baseline before the error, ownership and BSON work changes performance. The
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

Reuse the server provisioning of the unit test harness. Timings on shared CI
runners are unreliable: CI only builds the benchmarks and runs each briefly so
they do not rot; real numbers are run and recorded locally. The `as_*_json`
leak makes full-length decode runs exhaust memory until it is fixed.

Done when the suite runs locally, CI builds and smoke-runs it, and the first
numbers are recorded.

## Error representation and failure signalling

Issue: [#6](https://github.com/tarides/mongoc-ocaml/issues/6)

`Client.new_` and `Client.new_from_uri` return `option`, while the rest of the
API returns `result` with a `Bson.Error.t`. `Client.new_from_uri_with_error`
already returns a `result`: drop `new_` and `new_from_uri`, keep
`Uri.new_with_error` followed by `Client.new_from_uri_with_error` (possibly
under a shorter name). `Bson.Error.t` itself needs fixing: `message` returns
the whole buffer, padding and libbson's `reserved` byte included, and errors
are raw pointers compared by address, with no printer. `Cursor.next` and the
`as_*_json` functions also signal failure without a `result` (the latter
crash on libbson's NULL return).

Done when no function of `Mongoc` signals failure with `option` or an
unchecked NULL (`Cursor.next` excepted if its C shape is kept and documented),
and the tests pass.

## AddressSanitizer run

Issue: [#9](https://github.com/tarides/mongoc-ocaml/issues/9)

Add a CI job (or a dune profile) that runs the tests with AddressSanitizer
enabled for the C stubs, to catch leaks and memory errors at the C boundary
before the ownership work. With the distribution's libbson/libmongoc, ASan
only sees what goes through intercepted libc calls: use-after-free and double
destroy inside those libraries need Valgrind or a sanitized source build.

Done when the job runs, and each finding is either fixed or listed as a
backlog item placed before "Ownership: finalisers or scoped functions".

## Ownership: finalisers or scoped functions

Issue: [#10](https://github.com/tarides/mongoc-ocaml/issues/10)

Clients, collections, cursors, URIs and documents need explicit `destroy`
calls today, and nothing prevents a double free. Attach finalisers (or provide
`with_*` scoped functions) with these constraints:

- Collections, databases and cursors keep a pointer to their client. A parent
  must be released only after its children: keeping it reachable is not
  enough, because finalisers of values that die together are not ordered
  across domains.
- `Cursor.next` returns a document owned by the cursor and valid only until
  the next call, yet typed as an ordinary `Bson.t`; every document from one
  cursor is the same pointer, so collecting them into a list yields N copies
  of the last one, or dangling pointers once a later batch has been fetched.
  Give borrowed documents their own type, or copy them. This item also decides
  what `Bson.t` represents (C handle or OCaml bytes).
- `insert_one`/`insert_many` replies are OCaml-allocated `bson_t` structs
  (`Ctypes.make`). Like documents from `bson_new_from_json`, they are released
  with `bson_destroy`, but the struct itself belongs to the GC and must not be
  freed.
- `omong` calls `init`/`cleanup` around every command and exits from library
  code on error.

Decided (2026-12-01): an explicit, idempotent `close` on every handle (use
after close raises); finalisers only enqueue handles on their client's queue,
drained children first on the client's next use, on close and before
`cleanup`; `with_*` helpers on top. `Bson.t` becomes OCaml bytes, with a C
`bson_t` only at call sites, provisionally until the benchmarks confirm it.

Done when no sequence of public calls causes undefined behaviour, the tests
and the ASan job pass, and the README describes the ownership model.

## Native BSON construction and iteration

Issue: [#11](https://github.com/tarides/mongoc-ocaml/issues/11)

`Bson` only converts to and from JSON strings, so every document is parsed and
printed at the boundary and loses type information. Build and read documents
natively. With `Bson.t` as OCaml bytes (ownership item), this is an OCaml
codec over the BSON bytes, using libbson where it helps (validation,
Decimal128 text, ObjectId generation).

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
Prerequisite for the client pool. Constraints from the ownership item: if
`Bson.t` has finalisers, every owning value passed to an unlocked call must
stay reachable until it returns (ctypes#476; `insert_many`'s C array is one
case), and a finaliser must not destroy a client another thread is using.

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
