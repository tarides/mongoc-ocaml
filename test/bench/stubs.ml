(* The C functions of bench_stubs.c. A handle holds a C pointer and frees it on
   [release] (or, failing that, when collected); [release] twice is safe. *)

type 'a handle
type cstr
type doc
type docs
type client
type collection

external clock_init : unit -> unit = "bench_clock_init"

(* Monotonic nanoseconds since [clock_init]. *)
external now : unit -> (float[@unboxed]) = "bench_now_byte" "bench_now"
[@@noalloc]

(* Whether malloc_count.so is loaded. Called once, before any measurement. *)
external malloc_init : unit -> bool = "bench_malloc_init"

(* Writes allocation calls, bytes requested, blocks freed and live bytes into an
   array of length 4 (zeros without the shim). *)
external malloc_read : Float.Array.t -> unit = "bench_malloc_read" [@@noalloc]
external release : _ handle -> unit = "bench_release"
external cstr : string -> cstr handle = "bench_cstr"
external doc_of_json : string -> doc handle = "bench_doc_of_json"
external doc_array : doc handle -> int -> docs handle = "bench_doc_array"
external encode : cstr handle -> int -> unit = "bench_encode"
external decode : doc handle -> bool -> int -> unit = "bench_decode"
external round_trip : string -> bool -> bool = "bench_round_trip"
external get_major_version : int -> int = "bench_get_major_version"
external client : string -> client handle = "bench_client"

external collection : client handle -> string -> string -> collection handle
  = "bench_collection"

external recreate : client handle -> string -> string -> unit = "bench_recreate"
external server_info : client handle -> string = "bench_server_info"
external build_options : unit -> string = "bench_build_options"

external find_one : collection handle -> doc handle -> int -> int
  = "bench_find_one"

external find_one_handle_per_op :
  client handle -> string -> string -> doc handle -> int -> int
  = "bench_find_one_handle_per_op"

external find_many : collection handle -> doc handle -> int -> int
  = "bench_find_many"

external insert_one :
  collection handle -> doc handle -> doc handle -> int -> unit
  = "bench_insert_one"

external insert_many :
  collection handle -> docs handle -> int -> doc handle -> unit
  = "bench_insert_many"

external ldjson_import : collection handle -> string -> int -> doc handle -> int
  = "bench_ldjson_import"

external ldjson_export :
  collection handle -> doc handle -> string -> int -> int -> int
  = "bench_ldjson_export"

let with_handle h f = Fun.protect ~finally:(fun () -> release h) (fun () -> f h)
