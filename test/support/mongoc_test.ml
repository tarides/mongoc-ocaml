module Names = Names
module Server = Server
module Handles = Handles
module Json = Json
module Spec = Spec

(* [Mongoc.init] and [Mongoc.cleanup] run exactly once per process: a second
   [init] aborts the next operation. *)
let run name groups =
  Mongoc.init ();
  let failed =
    try
      Fun.protect ~finally:Mongoc.cleanup (fun () ->
          Spec.print_skips ();
          Server.print_skips ();
          Alcotest.run ~and_exit:false name groups);
      false
    with Alcotest.Test_error -> true
  in
  if failed then exit 1
