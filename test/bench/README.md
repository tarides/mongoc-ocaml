# Benchmarks

`bench.exe` runs the tasks of MongoDB's driver benchmarking specification,
[DriverBench](https://github.com/mongodb/specifications/blob/master/source/benchmarking/benchmarking.md),
that the binding can express today, plus micro-benchmarks and the
measurements that later work needs
([issue #8](https://github.com/tarides/mongoc-ocaml/issues/8)).
Each task runs twice: through the public `Mongoc` API (`ocaml/…`), and in C
against libbson and libmongoc (`c/…`, `bench_stubs.c`), with the same calls,
JSON strings and options, so that the difference is the binding's own cost.

## Running

The tasks read their data from the `test/specifications` submodule (`git
submodule update --init`). The server tasks follow `MONGOC_TEST_URI` as the
server tests do: set, the server is required and an unreachable one fails the
run; unset, they use `mongodb://localhost:27017` and are skipped, and listed,
when nothing answers there. Each run uses a database of its own, dropped at its
end.

The server needs MongoDB's recommended limit of 64,000 open files
(`ulimit -n`). Each insert iteration drops and creates a collection, up to
thousands of times a minute, and WiredTiger keeps the files of dropped
collections open for a while: with the soft limit of 1,024 that containers
get by default, `mongod` 8.0 failed with "Too many open files", a WiredTiger
panic, after 550 to 750 drop-and-create cycles, about a minute into the
insert tasks. With Docker:

```sh
docker run -d --rm --name mongo --ulimit nofile=64000:64000 \
  --cpuset-cpus 4-7 -p 127.0.0.1:27017:27017 mongo:8.0
```

`--cpuset-cpus` keeps the server off the core the harness is pinned to below,
and off its SMT sibling (here, on a 12th Gen Intel Core i7-1260P, CPUs 0-7
are four performance cores with two threads each, and the harness uses CPU 2).

Without Docker, start `mongod` from MongoDB's release tarball, pinned with
`taskset`, in a shell whose open-file limit is raised first (the hard limit
must allow it):

```sh
ulimit -n 64000
taskset -c 8-15 <mongodb>/bin/mongod --dbpath <dir>
```

The recorded baseline ran this way on a 32-core AMD EPYC 7502P: `mongod` on
CPUs 8-15, the harness on CPU 4 (replace `taskset -c 2` with `taskset -c 4`
in the commands below), so that the two share no core and no L3 cache: there,
CPUs 8-15 are two L3 groups of four cores, and CPU 4 is in a third
(`lscpu -e` lists each CPU's L3 group).

The smoke run, with one iteration per task, does not need the raised limit.

Smoke run, one iteration of each task with N = 10, checking every count (CI
runs it):

```sh
MONGOC_TEST_URI=mongodb://localhost:27017 opam exec -- dune build @bench-smoke
```

On Linux, the alias runs a second pass under the malloc shim, with `--alloc`:
three iterations of each task, where a task whose C heap grows in every
iteration after the first fails. Neither `@bench-smoke` nor `@bench` is part
of `runtest`.

Full run, which takes over an hour. Build in the release profile, pin the
harness to one performance core (on a hybrid CPU, not an efficiency core), and
write the results outside `lab/results/` (see [Results](#results)). Both
directories must exist:

```sh
opam exec -- dune build --profile release test/bench/bench.exe test/bench/malloc_count.so
mkdir -p _build/bench-work _build/bench-results
MONGOC_TEST_URI=mongodb://localhost:27017 taskset -c 2 \
  ./_build/default/test/bench/bench.exe --workdir _build/bench-work \
  --output _build/bench-results/full.json
```

Then the allocation pass, three iterations of each task under the shim (Linux
and glibc only). `LD_PRELOAD` needs an absolute path: the harness's child
processes inherit it, and those that start in another directory (`git -C`)
cannot load a relative one:

```sh
MONGOC_TEST_URI=mongodb://localhost:27017 taskset -c 2 \
  env LD_PRELOAD=$PWD/_build/default/test/bench/malloc_count.so \
  ./_build/default/test/bench/bench.exe --alloc --workdir _build/bench-work \
  --output _build/bench-results/alloc.json
```

`dune clean` removes `_build/`, these results included: record a run, or copy
it elsewhere, first.

`opam exec -- dune exec test/bench/bench.exe -- <flags>` also works.
`opam exec -- dune build @bench` runs the full suite as well, but prints
nothing until it ends; it depends on `(universe)`, so it reruns on every
build.

Flags:

- `--smoke`: one iteration of each task with N = 10 (LARGE_DOC tasks keep 10
  documents, LDJSON uses 2 files of 10 lines).
- `--alloc`: an allocation pass, 3 iterations of each task (with `--smoke`
  too); it fails unless `malloc_count.so` is preloaded. Each timed phase is
  preceded and ended by `Gc.full_major`, so that live bytes count only what
  survives a full collection, such as a leak. A task whose live bytes grow in
  every iteration after the first fails: the first may grow the heap once (a
  connection, a cache), a leak grows it every time. The OCaml words are read
  before the closing `Gc.full_major`, which would otherwise count the
  harness's own values as promoted and major words. The pass's timings are
  not meaningful.
- `--tasks REGEX`: the tasks whose `side/name` matches, as an OCaml `Str`
  regular expression, where `\|` is alternation and `\(` `\)` group: for
  instance `--tasks 'ocaml/\(en\|de\)code'`.
- `--output FILE`: write the results as JSON. The file is checked for
  writing before the first task, without truncating it, and written at the
  end of the run.
- `--workdir DIR`: where the LDJSON files go. A full run needs 1.13 GB there
  (565 MB of input, 565 MB of export), which may not fit a `/tmp` on tmpfs.
  The default is the temporary directory. The run removes its directory there
  and drops its database when it ends, also on Ctrl-C (exit code 130).
- `--print-synthetic`: print the synthetic TWEET and LDJSON line, and exit.
- `--list`: list the tasks, and exit; it needs neither the datasets nor a
  server.

## Method

The spec's: each task has an untimed set-up, and each iteration an untimed
"before task" phase, a "do task" phase timed with
`clock_gettime(CLOCK_MONOTONIC)` and an untimed "after task" phase, which
checks the counts (documents found, read, inserted or written). A task loops
for at least one minute of timed phases, then stops at 100 iterations or five
minutes, whichever comes first. Percentiles 10, 25, 50, 75, 90, 95, 98 and 99
are taken by nearest rank (`i = int(N * p / 100) - 1`, 0 when negative). MB/s
is the spec's dataset size in MB (10⁶ bytes) divided by the median time; ns/op
is the median divided by the operations per iteration. A C task is one call
from the OCaml loop, which performs the whole "do task" phase. Each C task
runs right after the OCaml task of the same name, so that a drift of the
machine during a run (frequency, temperature, other load) affects both sides
of a comparison alike; a C task with no OCaml counterpart (`find_many_borrow`,
`find_many_memcpy`) runs right after the C task it follows in the list.

Each iteration also records the OCaml words allocated (minor, promoted and
major, from `Gc.counters`: on OCaml 5, `Gc.quick_stat` only adds a domain's
words at its next collection or major slice), the minor and major collections,
and, under the shim, the C heap: allocation calls, bytes requested, blocks freed
and live bytes (allocated minus freed, by `malloc_usable_size`). Before the
tasks, every run checks on both sides that, for FLAT, DEEP and FULL, canonical
and relaxed, `as_X (new_from_json (as_X (new_from_json input)))` equals
`as_X (new_from_json input)`.

The executable links `threads.posix`, so that a later change to the ctypes
concurrency setting (releasing the runtime lock) is measured against this
baseline under the same conditions.

## Tasks

| Task | Group | Operations | Scoring size (spec) |
| --- | --- | --- | --- |
| `encode_{flat,deep,full}` | bson | 10,000 `new_from_json` + `destroy` | 7,531, 2,284, 5,734 B |
| `decode_canonical_{flat,deep,full}` | bson | 10,000 `as_canonical_extended_json` | as encode |
| `decode_relaxed_{flat,deep,full}` | bson | 10,000 `as_relaxed_extended_json` | as encode |
| `find_one` | single | 10,000 `find` by `_id` with `{"limit": 1}`, one `next` | 1,622 B (TWEET) |
| `insert_one_small`, `insert_one_large` | single | 10,000 and 10 `insert_one` | 275 B, 2,731,089 B |
| `find_many` | multi | drain 10,000 TWEETs | 1,622 B |
| `insert_many_small`, `insert_many_large` | multi | one `insert_many` of 10,000 and 10 | 275 B, 2,731,089 B |
| `ldjson_import_sequential` | parallel | 100 files × 5,000 lines, one unordered `insert_many` per file | 565,000,000 B in all |
| `ldjson_export_sequential` | parallel | `find`, `as_json`, 100 files × 5,000 lines | 565,000,000 B in all |
| `find_many_borrow_gc`, `find_many_copy`, `find_many_finalise` (OCaml) | ownership | `find_many`, reading each document in place, with `Bson.copy` + `destroy`, or with `Bson.copy` and a `Gc.finalise` that destroys it; each ends with `Gc.full_major` | 1,622 B |
| `find_many_borrow`, `find_many_copy`, `find_many_memcpy` (C) | ownership | `find_many`, reading each document in place, with `bson_copy` + `bson_destroy`, or with `malloc` + `memcpy` of `bson_get_data` + `free` | 1,622 B |
| `find_one_handle_per_op` | ownership | `find_one` through a collection handle made and destroyed per operation | 1,622 B |
| `get_major_version` | micro | 10⁶ calls: the call overhead alone | none |
| `error_buffer` (OCaml) | micro | 10⁶ `Ctypes.make` of the 512-byte `bson_error_t` each fallible call allocates | none |
| `new_from_json_small`, `as_json_small` | micro | 10⁶ calls on SMALL_DOC | none |

The scoring sizes are the spec's, from its task definitions, scaled to the
operations of an iteration. `Cursor.next` costs per document are the ns/op of
`find_many`. Every insert passes `{"validate": false, "writeConcern": {"w":
1}}` (LDJSON import adds `"ordered": false`). Before each insert iteration, a
client of the harness drops `corpus` and creates it with the `create` command,
untimed. `find_one` builds its filter from JSON in each operation, on both
sides, since JSON is the binding's only way to build a document. Each task frees
what it allocates: documents, insert replies, cursors, collections and copies.

The ownership tasks are inputs for
[#10](https://github.com/tarides/mongoc-ocaml/issues/10). The OCaml
`find_many` ones end their timed phase with `Gc.full_major`, so that
finalisers run inside it. `find_many_borrow_gc` is the borrowing variant that
ends with the same `Gc.full_major`: compare `find_many_copy` and
`find_many_finalise` with it, not with `find_many`. On the C side,
`find_many_borrow` runs the code of `find_many` between `find_many_copy` and
`find_many_memcpy`, so that they are compared with a control from the same
point of the run.

Not measured, because the binding cannot express them yet: run command
(`{hello: true}`, backlog item "Commands"), Collection and Client BulkWrite
("Bulk operations"), the concurrent parallel tasks ("Release the runtime lock
during network calls", "Client pool"), and GridFS, which is not on the
roadmap. The LDJSON tasks run sequentially, with one client and one thread.

### Composites

Only the composites whose tasks can all run are reported, per side:

- **BSONBench**: the average MB/s of encode and canonical decode of FLAT,
  DEEP and FULL. Relaxed decode is reported apart: it is the path of `as_json`,
  LDJSON export and `omong`.
- **SingleBench**: `find_one`, `insert_one_small` and `insert_one_large` (the
  spec's Single-doc group without run command).

MultiBench, ParallelBench, ReadBench, WriteBench and DriverBench are not
reported: some of their tasks are missing.

## Data

The datasets come from the tarballs of `source/benchmarking/data` in the
`test/specifications` submodule, read with `tar -xzO` when the harness runs:
nothing is extracted to disk or copied into this repository, and building
needs no submodule. The BSON tasks use the current `extended_bson.tgz`
(canonical Extended JSON v2, files of 8,100, 2,284 and 6,722 B), not the
legacy set of the C driver's harness, scored with the spec's sizes on both
sides. The actual sizes are recorded with each task.

`single_and_multi_document/tweet.json` is a real 2010 tweet, and every line of
`parallel/ldjson_multi` is a shorter copy of the same tweet: its first 14 of
17 top-level fields, with the first 18 of the 32 fields of its `user` object,
1,129 B plus a newline, the same line 500,000 times. This is
personal data that MongoDB cannot license, so it is neither copied nor used
as is: `synthetic.ml` reads both from the tarballs and replaces every string
with ASCII of the same length and every number with digits of the same count
and BSON type, keeping keys, structure, booleans and nulls. It checks that the
result has the source's length (TWEET 1,621 B, LDJSON line 1,130 B with its
newline) and JSON shape, that no non-empty string value is kept, and that no
string value of 4 bytes or more occurs in a replacement value (shorter ones,
such as `"en"`, may occur by chance).
`--print-synthetic` prints both. The results compare with other drivers' in
size and shape, not byte for byte.

## Results

At the end of a run, the harness prints a summary: for each task, its
iterations, MB/s and ns/op, then per operation, averaged over the iterations,
the minor, promoted and major words and, under the shim, the `malloc` calls,
the bytes requested and the live bytes (`-` without the shim); then the
composites.

`--output` writes a JSON object:

- `kind`: `full`, `alloc`, `smoke` or `smoke-alloc`;
- `provenance`: the date; the machine (CPU model, allowed CPUs, scaling
  governors, turbo, SMT, kernel); OCaml (version, flambda, architecture,
  frame pointers, C flags, dune profile, `OCAMLRUNPARAM`, ctypes version); the
  libraries (libmongoc and libbson versions, `pkg-config --modversion`, the
  `MONGOC_ENABLE_*` build options); the server (version, topology, storage
  engine, write concern); the data (tarball SHA-256s, submodule commit); the
  binding (commit, dirty flag, tree of `lib/`, which survives a reworded
  commit); whether the shim was loaded. Never a host name, a user name or an
  absolute path;
- `skipped` and `failed`: task names;
- `composites`: `{name, side, mb_s}`;
- `tasks`: `{name, side, group, composite, scoring_bytes, actual_bytes,
  ops_per_iteration, iterations, percentiles_ns, median_mb_s, ns_per_op,
  load_average_1min}`, the last being the machine's load before and after the
  task (Linux only), which shows other load during a run,
  where each iteration is `{ns, minor_words, promoted_words, major_words,
  minor_collections, major_collections}`, plus `malloc_calls`,
  `malloc_bytes`, `free_calls` and `live_bytes` under the shim.

The harness never writes into `lab/results/`. A run worth keeping is
recorded deliberately, once read, as three things:

- `lab/results/<date>-<commit>-<name>.md`: what was run and why, its
  provenance (machine, pinning, toolchain, libraries, server, data, the
  commands), the data (composites and per-task tables) and its analysis;
- the run's JSON files, gzipped beside it (`<date>-<commit>-full.json.gz`,
  `<date>-<commit>-alloc.json.gz`);
- one line in `lab/notebook.md` linking to the `.md` file.

Results files are never overwritten: a new finding gets a new file, which
links to the one it supersedes.

## Caveats

- On OCaml 5, major-heap blocks over 128 words are allocated with `malloc`,
  so large strings returned to OCaml (the decode results, for instance) appear
  in the C-heap counts. On OCaml 4.14 the major heap grows by large chunks
  instead.
- ctypes buffers (`Ctypes.make`, the `char *` copies of strings) are
  `malloc`ed and freed when the GC finalises them: without `--alloc`'s full
  collections, they look live at the end of a timed phase.
- The shim counts the allocations of every thread of the process.
- Earlier versions of the harness read the OCaml words after the closing
  `Gc.full_major` of `--alloc`, so their allocation passes, including
  `lab/results/2026-12-04-7753021-alloc.json.gz`, count in `promoted_words`
  and `major_words` what that collection promoted: 35 words of the harness
  per iteration, plus the task's minor-heap values still live at its end.
  Every C task there shows exactly 35, though C allocates nothing on the
  OCaml heap. Read the words from the full run, where the harness runs no
  collection. (The OCaml ownership `find_many` tasks run `Gc.full_major`
  themselves, so their words include such promotions in every pass; compare
  them with each other.)
- When `mongod` runs on the same machine without `--cpuset-cpus` or
  `taskset`, it is not pinned and may share the harness's core. For less
  noise, see
  [pyperf's system tuning](https://pyperf.readthedocs.io/en/latest/system.html)
  and current-bench's
  [hardware tuning](https://github.com/ocurrent/current-bench/blob/main/doc/hardware_tuning.md)
  (isolated CPUs, fixed frequency, no turbo, ASLR off).
