open Ctypes_static

let ( !@ ) = Ctypes.( !@ )

type t_struct = Types_generated.t structure
type t = t_struct ptr

let t : t_struct typ = Types_generated.t

module Error = struct
  type t_struct = Types_generated.Error.t Ctypes_static.structure
  type t = t_struct Ctypes_static.ptr

  let t : t_struct typ = Types_generated.Error.t

  let domain (error : t) =
    Ctypes.getf !@error Types_generated.Error.domain |> Unsigned.UInt32.to_int

  let code (error : t) =
    Ctypes.getf !@error Types_generated.Error.code |> Unsigned.UInt32.to_int

  (* The text stops at the first NUL: on libbson 2.x the bytes after it are not
     initialised. *)
  let message (error : t) =
    let a = Ctypes.getf !@error Types_generated.Error.message in
    let n = Ctypes.CArray.length a in
    let rec length i =
      if i < n && Ctypes.CArray.get a i <> '\000' then length (i + 1) else i
    in
    String.init (length 0) (Ctypes.CArray.get a)

  let buffer_size = Types_generated.Error.buffer_size
  let message_field = Types_generated.Error.message
end

module Const = struct
  let some = Ctypes.allocate (const t)
  let none = Ctypes.(from_voidp (const t) null)
end

let some = Ctypes.allocate t
let none = Ctypes.(from_voidp t null)

let get_version () =
  () |> C.Functions.get_version |> Ctypes_std_views.string_of_char_ptr

let get_major_version () =
  () |> C.Functions.get_major_version |> Signed.Int.to_int

let get_minor_version () =
  () |> C.Functions.get_minor_version |> Signed.Int.to_int

let get_micro_version () =
  () |> C.Functions.get_micro_version |> Signed.Int.to_int

let new_from_json ?length data : (t, Error.t) result =
  let length =
    PosixTypes.Ssize.(Option.fold ~none:minus_one ~some:of_int length)
  in
  let json = Ctypes_std_views.char_ptr_of_string data in
  let json = Ctypes.coerce (ptr char) (ptr (const uint8_t)) json in
  let error = Ctypes.(make Types_generated.Error.t |> addr) in
  let bson = C.Functions.new_from_json json length error in
  if Ctypes.is_null bson then Error error else Ok bson

let as_canonical_extended_json ?length (bson : t) =
  let length =
    let some u = u |> Unsigned.Size_t.of_int |> Ctypes.allocate size_t in
    Option.fold ~none:Ctypes.(from_voidp size_t null) ~some length
  in
  let str = C.Functions.as_canonical_extended_json bson length in
  let s = Ctypes_std_views.string_of_char_ptr str in
  C.Functions.free (Ctypes.to_voidp str);
  s

let as_relaxed_extended_json ?length (bson : t) =
  let length =
    let some u = u |> Unsigned.Size_t.of_int |> Ctypes.allocate size_t in
    Option.fold ~none:Ctypes.(from_voidp size_t null) ~some length
  in
  let str = C.Functions.as_relaxed_extended_json bson length in
  let s = Ctypes_std_views.string_of_char_ptr str in
  C.Functions.free (Ctypes.to_voidp str);
  s

let as_json = as_relaxed_extended_json
let copy (bson : t) : t = C.Functions.copy bson
let destroy (bson : t) = C.Functions.destroy bson |> ignore
