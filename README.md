OCaml binding of the [libmongoc](https://mongoc.org/) MongoDB client library for C.

The binding is currently very limited, this is a work in progress.

Requirements: libmongoc and libbson 2.x, found through the pkg-config modules
`mongoc2` and `bson2`. libmongoc 1.x is not supported. The opam package
`conf-libmongoc` checks for them and installs the system packages where the
distribution ships 2.x: Debian 14 and later, Ubuntu 26.04 and later, Fedora 45
and later, openSUSE Tumbleweed, Arch Linux, FreeBSD, Homebrew, and CentOS
Stream, Rocky Linux, AlmaLinux and RHEL 10 through EPEL 10 (CentOS Stream and
Rocky Linux also need the CRB repository enabled, RHEL needs EPEL and CRB
enabled beforehand).

`mongoc` is not available on the releases whose repositories ship only
libmongoc 1.x or no package at all: Debian 13 and earlier, Ubuntu 25.10 and
earlier, Fedora 44 and earlier, Alpine, openSUSE Leap, the RHEL family 9 and
earlier, and OpenBSD (whose ports ship libbson only). It is not available on
Windows either: MSYS2 ships libmongoc 2.x, but the binding has not been built
there yet. Elsewhere (Oracle Linux 10, whose EPEL mirror still ships 1.x,
MacPorts, NixOS), install libmongoc 2.x
[from source](https://www.mongodb.com/docs/languages/c/c-driver/current/install-from-source/).

Installation from a clone: until `conf-libmongoc` is published in
opam-repository, pin it first.

```sh
opam pin add -n conf-libmongoc.dev ./conf-libmongoc && opam install .
```

The library is made available as module `Mongoc`.

C functions name prefixes are turned into modules. C functions name with suffix `_with_opts` are turned into functions with optional parameters. For instance:

* `mongoc_client_get_database` is exposed as `Mongoc.Client.get_database`
* `mongoc_database_get_collection_names_with_opts` is exposed as `Mongoc.Database.get_collection_names`

The library `libbson` is exposed as a submodule `Mongoc.Bson`.

Online documentation: https://tarides.github.io/mongoc-ocaml/mongoc/
