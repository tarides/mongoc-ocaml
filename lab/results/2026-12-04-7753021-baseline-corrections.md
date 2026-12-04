# 2026-12-04: corrections to the first benchmark baseline

## What

Corrections to three statements of
[`2026-12-04-7753021-baseline.md`](2026-12-04-7753021-baseline.md), found in
the review of PR #17. That file is left as recorded: results files are never
overwritten. Its data, provenance and composites stand; what changes is how
some of them were read. No task was run again: every figure below comes from
the run's own JSON,
[`2026-12-04-7753021-full.json.gz`](2026-12-04-7753021-full.json.gz) and
[`2026-12-04-7753021-alloc.json.gz`](2026-12-04-7753021-alloc.json.gz).

## Why

The ownership figures are inputs for #10, which decides between copying and
borrowing the documents of `Cursor.next`. As recorded, they overstate the
OCaml cost of copying by about half, give C a figure with no control from the
same point of the run, and book a per-document memory cost against
finalisers that the data does not show.

## Corrections

### The cost of copying and finalising (#10)

The baseline compares `find_many_copy` and `find_many_finalise` with
`find_many` (439.39 MB/s). The OCaml copy and finalise tasks end their timed
phase with `Gc.full_major`, which `find_many` does not; their control is
`find_many_borrow_gc` (420.56 MB/s), which reads each document in place and
ends with the same `Gc.full_major`. Against it:

| OCaml task | MB/s | Against `find_many_borrow_gc` |
|---|---:|---:|
| find_many_borrow_gc | 420.56 | - |
| find_many_copy | 389.66 | 7.3% slower (not 11%) |
| find_many_finalise | 352.56 | 16.2% slower (not 20%) |

On the C side, `bson_copy` + `bson_destroy` (430.87 MB/s) and `malloc` +
`memcpy` (434.13 MB/s) are within 0.8% of each other. The baseline's 6% for
C compares `c/find_many_copy` with `c/find_many` (460.36 MB/s), which ran
26 minutes of timed phases earlier (the `insert_many` and LDJSON tasks lie
between them), and the ownership group is where the replication found
15 to 48% differences between runs. The recorded run has no C borrowing task
at the same point, so it gives no C cost of copying. The harness now has one,
`c/find_many_borrow`, run right before `c/find_many_copy` (commit `034322f`).

All of these remain subject to the baseline's open question: why the
ownership tasks ran 15 to 48% faster in the earlier, unrecorded run.

### Live bytes in the allocation pass

The baseline says that `find_many_finalise` leaves 18.84 B/op live at the end
of the timed phase, and C's `find_one` 0.15 B/op. Both figures are a single
growth in the first of three iterations, divided over all of them, not memory
retained per operation:

- `find_many_finalise`: a one-time 565,256 B in the first iteration, none in
  the next two (live bytes per iteration: 565,256, 0, 0);
- C `find_one`: a one-time 4,432 B in the first iteration, none in the next
  two (4,432, 0, 0).

Live bytes are 0 in every iteration after the first, for every task on both
sides.

### Minor words

The baseline says the OCaml side allocates minor words on every task (9 to
233 per operation). It does so on every task but `get_major_version` (0).

## Provenance

- Source data: the two JSON files above, as recorded in commit `cb850f2`.
- Commands, from the repository root (`jq` 1.8.1):

  ```sh
  zcat lab/results/2026-12-04-7753021-alloc.json.gz | jq -c '.tasks[]
    | {name, side, live: [.iterations[].live_bytes]}'
  zcat lab/results/2026-12-04-7753021-full.json.gz | jq -r '.tasks[]
    | select(.side == "ocaml")
    | "\(.name) \(([.iterations[].minor_words] | sort | .[length / 2 | floor])
        / .ops_per_iteration)"'
  zcat lab/results/2026-12-04-7753021-full.json.gz | jq -r '.tasks[]
    | "\(.side)/\(.name) \(([.iterations[].ns] | add) / 1e9 | floor)"'
  ```

  The first gives each task's live bytes per iteration of the allocation
  pass, the second each OCaml task's median minor words per operation, and
  the last the timed seconds of each task of the full run, in run order:
  those between `c/find_many` and `c/find_many_copy` add up to 1,573 s.
