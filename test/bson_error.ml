(* Checks the ctypes declaration of [bson_error_t] against the linked libbson.
   In libbson 2.x the struct is [domain], [code], [char message[503]] and a
   [uint8_t reserved] byte holding an internal error category. The declared
   [message] field must not cover [reserved]. *)

let failures = ref 0

let check name ok details =
  if ok then Printf.printf "ok %s\n" name
  else (
    incr failures;
    Printf.printf "FAILED %s: %s\n" name details)

let declared_length = Ctypes.(sizeof (field_type Bson.Error.message_field))
let message_offset = Ctypes.offsetof Bson.Error.message_field
let struct_size = Ctypes.sizeof Bson.Error.t

let () =
  check "declared message length = BSON_ERROR_BUFFER_SIZE"
    (declared_length = Bson.Error.buffer_size)
    (Printf.sprintf "declared length %d <> BSON_ERROR_BUFFER_SIZE %d"
       declared_length Bson.Error.buffer_size);
  check "declared message field ends before the last byte of bson_error_t"
    (message_offset + declared_length <= struct_size - 1)
    (Printf.sprintf
       "offsetof(message) %d + declared length %d > sizeof(bson_error_t) %d - 1"
       message_offset declared_length struct_size)

(* The last byte of the struct, outside the declared field. *)
let last_byte (e : Bson.Error.t) =
  let c =
    Ctypes.(!@(from_voidp char (to_voidp e) +@ (sizeof Bson.Error.t - 1)))
  in
  (* [e] owns the memory read above: keep it alive until the read is done. *)
  ignore (Sys.opaque_identity e);
  c

let () =
  match Bson.new_from_json "{" with
  | Ok _ -> check "parsing \"{\" fails" false "Bson.new_from_json \"{\" is Ok"
  | Error e ->
      (* libbson 2.x stores its private error category (1) in the last byte.
         Print it as evidence only: its value is not part of libbson's API. *)
      Printf.printf "info: last byte of bson_error_t is %C\n" (last_byte e);
      let message = Bson.Error.message e in
      check "message holds no NUL and no category byte"
        (message <> ""
        && (not (String.contains message '\000'))
        && not (String.contains message '\001'))
        (Printf.sprintf "message is %S" message)

let () = if !failures > 0 then exit 1
