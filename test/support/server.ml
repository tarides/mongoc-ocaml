(* The server under test. MONGOC_TEST_URI, libmongoc's own variable, names it
   and makes it required: an unreachable server then fails every server test.
   Unset, the tests use the default URI and skip when nothing answers there. *)

let variable = "MONGOC_TEST_URI"
let default_uri = "mongodb://localhost:27017"

let from_environment () =
  match Sys.getenv_opt variable with
  | Some "" | None -> None
  | Some uri -> Some uri

let required () = Option.is_some (from_environment ())
let uri () = Option.value ~default:default_uri (from_environment ())
let message = Mongoc.Bson.Error.message

(* Needs [Mongoc.init]. *)
let probe () =
  match Mongoc.Uri.new_with_error (uri ()) with
  | Error e -> Error (message e)
  | Ok u -> (
      Fun.protect ~finally:(fun () -> Mongoc.Uri.destroy u) @@ fun () ->
      match Mongoc.Client.new_from_uri_with_error u with
      | Error e -> Error (message e)
      | Ok client -> (
          Fun.protect ~finally:(fun () -> Mongoc.Client.destroy client)
          @@ fun () ->
          match Mongoc.Client.get_database_names client with
          | Ok _ -> Ok ()
          | Error e -> Error (message e)))

let availability = lazy (probe ())
let available () = Result.is_ok (Lazy.force availability)
let cases = ref 0

let case name f =
  incr cases;
  Alcotest.test_case name `Quick (fun () ->
      match Lazy.force availability with
      | Ok () -> f ()
      | Error e when required () ->
          Alcotest.failf "no MongoDB at %s (%s is set): %s" (uri ()) variable e
      | Error _ -> Alcotest.skip ())

let print_skips () =
  if !cases > 0 && (not (required ())) && not (available ()) then
    Printf.printf
      "no MongoDB at %s: %d server tests skipped; set %s to require one\n%!"
      (uri ()) !cases variable
