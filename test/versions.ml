let () =
  Printf.printf "libmongoc %s\nlibbson %s\n" (Mongoc.get_version ())
    (Bson.get_version ())
