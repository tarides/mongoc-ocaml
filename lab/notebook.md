# Lab notebook

One line per recorded experiment; the data, provenance and analysis are in the
linked file under `results/`. Results files are never overwritten: a new
finding gets a new file, which links to the one it supersedes.

- 2026-12-04: first benchmark baseline, binding against C, on a 32-core EPYC
  (BSONBench 0.965 of C, SingleBench 0.998): [results/2026-12-04-7753021-baseline.md](results/2026-12-04-7753021-baseline.md)
  (its `mongod` CPUs, 8-15, are two L3 groups of four cores, not "a different
  L3 group"; neither is the harness's)
- 2026-12-04: corrections to the first baseline, read from its own data: for
  #10, copying costs OCaml 7.3% and finalisers 16.2% against
  `find_many_borrow_gc` (not 11% and 20% against `find_many`), and no C
  control was run at the same point; the finaliser's live bytes are a
  one-time growth: [results/2026-12-04-7753021-baseline-corrections.md](results/2026-12-04-7753021-baseline-corrections.md)
  (its commits `034322f` and `cb850f2` are `d2df622` and `308196c`, reworded
  before the merge; `c/find_many_borrow` runs between `c/find_many_copy` and
  `c/find_many_memcpy`, see `test/bench/README.md`)
