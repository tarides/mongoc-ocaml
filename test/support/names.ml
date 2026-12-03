(* Database names unique to a test, so that concurrent runs and the cram test
   never see each other's data. *)

let prefix = "mongoc_ocaml_test_"

let run =
  lazy
    (let state = Random.State.make_self_init () in
     Printf.sprintf "%d_%06x" (Unix.getpid ())
       (Random.State.bits state land 0xffffff))

let counter = ref 0

let database () =
  incr counter;
  Printf.sprintf "%s%s_%d" prefix (Lazy.force run) !counter
