OCaml binding of the [libmongoc](https://mongoc.org/) MongoDB client library for C.

The binding is currently very limited, this is a work in progress.

Requirements: libmongoc and libbson 2.x, found through the pkg-config modules
`mongoc2` and `bson2`. libmongoc 1.x is not supported. The opam package
`conf-libmongoc` checks for them and installs the system packages where the
distribution ships 2.x: Debian 14 and later, Ubuntu 26.04 and later, Fedora 45
and later, openSUSE Tumbleweed, Arch Linux and its derivatives (Manjaro,
EndeavourOS), FreeBSD, Homebrew, and CentOS Stream, Rocky Linux, AlmaLinux and
RHEL 10 through EPEL 10 (CentOS Stream and Rocky Linux also need the CRB
repository enabled, RHEL needs EPEL and CRB enabled beforehand).

`mongoc` is not available on the releases whose repositories ship only
libmongoc 1.x or no package at all: Debian 13 and earlier, Ubuntu 25.10 and
earlier, Fedora 44 and earlier, Alpine, openSUSE Leap, the RHEL family 9 and
earlier, and OpenBSD (whose ports ship libbson only). It is not available on
Windows either: MSYS2 ships libmongoc 2.x, but the binding has not been built
there yet. Debian and Ubuntu derivatives (Linux Mint, Pop!_OS, elementary OS)
are not excluded: they get their base release's libmongoc, so on one based on
Debian 13, Ubuntu 25.10 or earlier, `conf-libmongoc` fails and libmongoc 2.x
must be installed from source. Elsewhere (Oracle Linux 10, whose EPEL mirror
still ships 1.x, MacPorts, NixOS), install libmongoc 2.x
[from source](https://www.mongodb.com/docs/languages/c/c-driver/current/install-from-source/).
That page installs into a `$PREFIX` that pkg-config and the dynamic linker do
not search: unless it is `/usr`, add `$PREFIX/lib/pkgconfig` to
`PKG_CONFIG_PATH` (`lib64` instead of `lib` on 64-bit Linux other than the
Debian family, Arch and Alpine) and the same library directory to
`LD_LIBRARY_PATH`, before `opam install` and to run the programs linked
against it. On macOS, use Homebrew's `mongo-c-driver`: a from-source libmongoc
is untested there.

Installation from a clone: until `conf-libmongoc` is published in
opam-repository, pin it first.

```sh
opam pin add -n conf-libmongoc.dev ./conf-libmongoc && opam install .
```

Without a clone, pin both packages from the repository (opam 2.2 or later):

```sh
opam pin add --recursive git+https://github.com/tarides/mongoc-ocaml.git
```

(without `--recursive`, opam pins only `mongoc` and cannot find
`conf-libmongoc`).

The library is made available as module `Mongoc`.

C functions name prefixes are turned into modules. C functions name with suffix `_with_opts` are turned into functions with optional parameters. For instance:

* `mongoc_client_get_database` is exposed as `Mongoc.Client.get_database`
* `mongoc_database_get_collection_names_with_opts` is exposed as `Mongoc.Database.get_collection_names`

The library `libbson` is exposed as a submodule `Mongoc.Bson`.

Online documentation: https://tarides.github.io/mongoc-ocaml/mongoc/

## Specification tests

`test/specifications` is a git submodule of
[mongodb/specifications](https://github.com/mongodb/specifications). Its
content is upstream's, licensed CC BY-NC-SA 3.0 US (see its
[README](https://github.com/mongodb/specifications#licensing)), and is not part
of this project's releases. To run `dune build @test-spec` or `dune build
@test-mongo`, clone with `--recursive` or run `git submodule update --init`.

## Benchmarks

`test/bench` measures the binding against the same operations written in C,
with the tasks and method of MongoDB's driver benchmarking specification, and
records allocations on both sides; see its
[README](test/bench/README.md). `dune build @bench-smoke` runs each task once
and, on Linux, three more times under a malloc shim, failing a task that leaks
C memory (CI does); full runs are recorded in `lab/`. Both need the
`test/specifications` submodule, and a server for the server tasks
(`MONGOC_TEST_URI`, as for `@test-mongo`).
