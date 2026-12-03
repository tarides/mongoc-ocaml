(* MongoDB specification tests that need no server, from the test/specifications
   submodule.

   Connection strings and URI options: [valid] through [Uri.new_with_error], and
   [auth.db] through [Uri.get_database]. [warning], [hosts], [options] and the
   user name and password are not checked: libmongoc reports warnings through
   its log handler, and the getters these fields need are not bound.

   Credential disclosure: an error message from [Uri.new_with_error] never holds
   the sentinel credential. The messages libmongoc logs while parsing, which the
   spec also covers, are not checked: no log handler is bound.

   BSON corpus: the relaxed and canonical extended JSON round trips of the valid
   cases, compared as JSON. The degenerate extended JSON forms and the parse
   errors are not checked. The checks on BSON bytes wait for native BSON
   (#11). *)

open Mongoc_test

let message = Mongoc.Bson.Error.message

let uri_case ~file test =
  let description = Json.string "description" test in
  let uri = Json.string "uri" test in
  let valid = Json.member "valid" test = Some (`Bool true) in
  let db =
    match Option.map (Json.member "db") (Json.member "auth" test) with
    | Some (Some (`String db)) -> Some db
    | _ -> None
  in
  Spec.excepted Spec.uri_exceptions ~file ~description @@ fun () ->
  match Mongoc.Uri.new_with_error uri with
  | Ok u ->
      Fun.protect ~finally:(fun () -> Mongoc.Uri.destroy u) @@ fun () ->
      if not valid then Alcotest.failf "%s parses, the spec says invalid" uri;
      Option.iter
        (fun db ->
          Alcotest.(check (option string))
            "auth.db" (Some db)
            (Mongoc.Uri.get_database u))
        db
  | Error e ->
      if valid then
        Alcotest.failf "%s does not parse, the spec says valid: %s" uri
          (message e)

let uri_groups directory ~except =
  Spec.json_files directory
  |> List.filter (fun (file, _) -> not (List.mem file except))
  |> List.map (fun (file, json) ->
         (file, List.map (uri_case ~file) (Json.list "tests" json)))

(* The sentinel in both of its forms, compared case-insensitively. *)
let sentinels =
  List.map String.lowercase_ascii
    [
      "SENTINELpassword1234";
      "%53%45%4E%54%49%4E%45%4C%70%61%73%73%77%6F%72%64%31%32%33%34";
    ]

let contains ~sub s =
  let n = String.length sub in
  let rec loop i =
    i + n <= String.length s && (String.sub s i n = sub || loop (i + 1))
  in
  loop 0

let credential_case ~file test =
  let description = Json.string "description" test in
  let uri = Json.string "uri" test in
  Spec.excepted Spec.credential_exceptions ~file ~description @@ fun () ->
  match Mongoc.Uri.new_with_error uri with
  | Ok u -> Mongoc.Uri.destroy u
  | Error e ->
      let m = String.lowercase_ascii (message e) in
      if List.exists (fun sub -> contains ~sub m) sentinels then
        Alcotest.failf "the error message discloses the credential: %s"
          (message e)

let credential_group =
  let file = "credential-disclosure.json" in
  let json = Spec.json_file "connection-string/tests" file in
  (file, List.map (credential_case ~file) (Json.list "tests" json))

let with_bson json f =
  match Mongoc.Bson.new_from_json json with
  | Error e -> Alcotest.failf "new_from_json %s: %s" json (message e)
  | Ok b ->
      Fun.protect ~finally:(fun () -> Mongoc.Bson.destroy b) (fun () -> f b)

let round_trip name convert expected =
  with_bson expected @@ fun b ->
  Alcotest.check (Json.testable Json.Exact) name (Json.parse expected)
    (Json.parse (convert b))

let corpus_case ~file test =
  let description = Json.string "description" test in
  Spec.excepted Spec.corpus_exceptions ~file ~description @@ fun () ->
  (match Json.member "relaxed_extjson" test with
  | Some (`String rej) ->
      round_trip "relaxed" Mongoc.Bson.as_relaxed_extended_json rej
  | _ -> ());
  round_trip "canonical" Mongoc.Bson.as_canonical_extended_json
    (Json.string "canonical_extjson" test)

let corpus_groups =
  Spec.json_files "bson-corpus/tests"
  |> List.map (fun (file, json) ->
         (file, List.map (corpus_case ~file) (Json.list "valid" json)))

let tables groups =
  let case name table =
    Alcotest.test_case name `Quick (fun () ->
        match Spec.unused table with
        | [] -> ()
        | l ->
            Alcotest.failf "no such case: %s"
              (String.concat "; "
                 (List.map
                    (fun (e : Spec.exception_) -> e.file ^ ": " ^ e.description)
                    l)))
  in
  groups
  @ [
      ( "exception_tables",
        [
          case "uri_exceptions" Spec.uri_exceptions;
          case "corpus_exceptions" Spec.corpus_exceptions;
          case "credential_exceptions" Spec.credential_exceptions;
        ] );
    ]

let () =
  run "spec"
    (tables
       (uri_groups "connection-string/tests"
          ~except:[ "credential-disclosure.json" ]
       @ uri_groups "uri-options/tests" ~except:[]
       @ [ credential_group ] @ corpus_groups))
