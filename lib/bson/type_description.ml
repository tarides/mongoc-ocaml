module Types (F : Ctypes.TYPE) = struct
  open F

  module Error = struct
    type t

    let t : t Ctypes_static.structure typ =
      typedef (structure "bson_error_t") "bson_error_t"

    let domain = field t "domain" uint32_t
    let code = field t "code" uint32_t

    (* libbson 2.x declares [char message[BSON_ERROR_BUFFER_SIZE]] (503) and a
       [reserved] byte after it; test/bson_error.ml checks this length. *)
    let message = field t "message" (array 503 char)
    let () = seal t
    let buffer_size = constant "BSON_ERROR_BUFFER_SIZE" int
  end

  type t

  let t : t Ctypes_static.structure typ = typedef (structure "bson_t") "bson_t"
  let () = seal t
end
