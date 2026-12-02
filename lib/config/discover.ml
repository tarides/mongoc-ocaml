(* Writes the C flags of the ctypes stanza in lib/dune: c_flags.sexp and
   c_library_flags.sexp.

   mongoc2.pc requires bson2, so pkg-config's flags for mongoc2 include those of
   bson2. Every executable that links mongoc also links bson, whose own stanza
   already passes bson2's flags. Taken as they are, both libraries pass -lbson2,
   and the macOS linker warns "ignoring duplicate libraries: '-lbson2'". So the
   linking flags of mongoc leave out each -l flag that bson2 already gives. The
   link line keeps the same libraries, bson's after mongoc's. *)

module C = Configurator.V1

let query pc package =
  match C.Pkg_config.query_expr_err pc ~package ~expr:package with
  | Ok flags -> flags
  | Error err -> C.die "pkg-config %s: %s" package err

let is_lib_flag flag =
  String.length flag > 2 && String.starts_with ~prefix:"-l" flag

let () =
  C.main ~name:"mongoc" (fun c ->
      let pc =
        match C.Pkg_config.get c with
        | Some pc -> pc
        | None -> C.die "pkg-config not found"
      in
      let mongoc = query pc "mongoc2" in
      let bson = query pc "bson2" in
      let libs =
        List.filter
          (fun flag -> not (is_lib_flag flag && List.mem flag bson.libs))
          mongoc.libs
      in
      C.Flags.write_sexp "c_flags.sexp" mongoc.cflags;
      C.Flags.write_sexp "c_library_flags.sexp" libs)
