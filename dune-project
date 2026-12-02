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
  ; dune's ctypes rules link their generators natively, so a bytecode-only
  ; compiler cannot build the binding: ocaml-option-bytecode-only (see
  ; conflicts) and, for ocaml-system, OCaml 5 on an architecture without a
  ; native backend (the same list as ocaml-base-compiler's)
  (ocaml
   (and
    (>= 4.14.0)
    (or
     (< 5.0.0)
     (= :arch x86_64)
     (= :arch arm64)
     (and
      (>= 5.1.0)
      (or
       (= :arch s390x)
       (= :arch riscv64)))
     (and
      (>= 5.2.0)
      (= :arch ppc64)))))
  (ocamlformat :with-dev-setup)
  (cmdliner
   (and
    (>= 1.3.0)
    :with-test))
  (ctypes
   (>= 0.23.0))
  integers
  dune-configurator
  conf-libmongoc
  (conf-pkg-config :build))
 (conflicts ocaml-option-bytecode-only))
