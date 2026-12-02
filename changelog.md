# Changelog

Completed backlog items, most recent first.

## 2026-12-01 — Build against libmongoc 2.x

Built against libmongoc/libbson 2.x only, through the pkg-config modules
`mongoc2` and `bson2`
([issue #4](https://github.com/tarides/mongoc-ocaml/issues/4),
[PR #12](https://github.com/tarides/mongoc-ocaml/pull/12)).
`bson_error_t.message` is declared with 503 bytes and checked against
`BSON_ERROR_BUFFER_SIZE`, so the binding no longer reads the `reserved` byte,
and `Bson.Error.message` stops at the first NUL; the dead `Types.Error` is
removed. The `mongoc` stanza takes its C flags from a dune-configurator script
that leaves out the `-l` flags `bson2` already gives, so executables no longer
link libbson twice (the macOS linker warned about it). CI is pinned to
`ubuntu-26.04` and `macos-26`, installs mongosh from MongoDB's 8.0 repository
with a `signed-by` key, prints the linked library versions, and builds the
documentation on pull requests. `available:` excludes the releases that ship
only 1.x (Debian < 14, Ubuntu < 26.04, Fedora < 45, Alpine). As a consequence,
ocaml-ci's experimental `(lint-opam)` job is red, which is accepted: on those
releases ocaml-ci keeps a solver selection without `mongoc` and the job fails
with `No package named deps_for_opam_dune_lint found`.

## 2026-12-01 — Roadmap

Reviewed the state of `main` at 042080a against libmongoc 1.30.0 and 2.2.2,
updated [issue #3](https://github.com/tarides/mongoc-ocaml/issues/3), and
turned it into `backlog.md`.
