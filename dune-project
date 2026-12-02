(lang dune 3.16)

(using ctypes 0.3)

(name mongoc)

(generate_opam_files true)

(package
 (name mongoc)
 (synopsis "OCaml binding of the libmongoc library")
 (description "OCaml binding of the MongoDB client library for C, libmongoc")
 (maintainers "Cuihtlauac ALVARADO")
 (authors "Cuihtlauac ALVARADO")
 (source
  (github tarides/mongoc-ocaml))
 (license ISC)
 (depends
  ; dune's ctypes rules link their generators natively (ocaml/dune#13650),
  ; so a bytecode-only compiler cannot build the binding. conflicts: rules
  ; out ocaml-option-bytecode-only, which the OCaml 5 compiler packages
  ; depend on without a native backend; this constraint also covers
  ; ocaml-system and OCaml 4.14, from OCaml's own native-architecture
  ; lists. opam drops a dependency whose filter is false, so the last
  ; branch, never true with the lower bound, keeps it and excludes unlisted
  ; architectures. opam reports aarch64_be as arm64 and big-endian ppc64 as
  ; ppc64: those (for big-endian ppc64, OCaml 5 with glibc) still solve and
  ; fail in the build. Drop this and conflicts: once dune fixes #13650.
  (ocaml
   (and
    (>= 4.14.0)
    (or
     (= :arch x86_64)
     (= :arch arm64)
     (and
      (< 5.0.0)
      (or
       (= :arch x86_32)
       (= :arch arm32)
       (= :arch ppc32)
       (= :arch ppc64)
       (= :arch s390x)
       (= :arch riscv64)))
     (and
      (>= 5.1.0)
      (or
       (= :arch s390x)
       (= :arch riscv64)))
     (and
      (>= 5.2.0)
      (= :arch ppc64))
     (< 4.14.0))))
  (ocamlformat :with-dev-setup)
  (cmdliner
   (and
    (>= 1.3.0)
    :with-test))
  (alcotest
   (and
    (>= 1.7.0)
    :with-test))
  (yojson
   (and
    (>= 1.6.0)
    :with-test))
  (ctypes
   (>= 0.23.0))
  integers
  dune-configurator
  conf-libmongoc
  (conf-pkg-config :build))
 (conflicts ocaml-option-bytecode-only))
