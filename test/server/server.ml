(* Tests against a MongoDB server: see Mongoc_test.Server for how it is found.
   Each test uses its own database, dropped at the end. Name checks test only
   membership and the absence of duplicates, never the whole list: other
   databases come and go on a shared server.

   The CRUD cases come from the unified-format files of the test/specifications
   submodule. This runner implements the operations and matching rules those
   cases use, not the whole format: events (APM) are not bound. *)

open Mongoc_test
open Mongoc_test.Handles

let count x l = List.length (List.filter (( = ) x) l)

let no_duplicates what l =
  let sorted = List.sort compare l in
  let rec loop = function
    | x :: (y :: _ as rest) ->
        if x = y then Alcotest.failf "%s lists %s twice" what x else loop rest
    | _ -> ()
  in
  loop sorted

let once what x l =
  Alcotest.(check int) (Printf.sprintf "%s in %s" x what) 1 (count x l);
  no_duplicates what l

let absent what x l =
  Alcotest.(check int) (Printf.sprintf "%s in %s" x what) 0 (count x l)

let database_names client =
  ok "Client.get_database_names" (Mongoc.Client.get_database_names client)

let collection_names db =
  ok "Database.get_collection_names" (Mongoc.Database.get_collection_names db)

let with_coll f =
  with_client @@ fun client ->
  with_database client @@ fun name db ->
  with_collection db "coll" @@ fun coll -> f client name db coll

let names () =
  with_coll @@ fun client name db coll ->
  ignore (insert_one coll {|{"_id": 1}|});
  once "get_database_names" name (database_names client);
  once "get_collection_names" "coll" (collection_names db)

let count_documents () =
  with_coll @@ fun _ _ _ coll ->
  ignore (insert_one coll {|{"_id": 1}|});
  with_document "{}" @@ fun filter ->
  Alcotest.(check int64)
    "count" 1L
    (ok "Collection.count_documents"
       (Mongoc.Collection.count_documents coll filter))

let duplicate_id () =
  with_coll @@ fun _ _ _ coll ->
  ignore (insert_one coll {|{"_id": 1}|});
  with_document {|{"_id": 1}|} @@ fun d ->
  match Mongoc.Collection.insert_one coll d with
  | Ok reply ->
      Mongoc.Bson.destroy reply;
      Alcotest.fail "the second insert_one of _id 1 is Ok"
  | Error _ -> ()

let n = 10
let document i = Printf.sprintf {|{"_id": %d, "n": %d}|} i i

let find_all () =
  with_coll @@ fun _ _ _ coll ->
  ignore (insert_many coll (List.init n document));
  with_cursor coll "{}" ~opts:{|{"sort": {"_id": 1}}|} @@ fun cursor ->
  let documents = ref [] in
  for i = 0 to n - 1 do
    match Mongoc.Cursor.next cursor with
    | Some d ->
        documents := Mongoc.Bson.as_relaxed_extended_json d :: !documents
    | None -> Alcotest.failf "Cursor.next is None after %d documents" i
  done;
  (match Mongoc.Cursor.next cursor with
  | Some d ->
      Alcotest.failf "Cursor.next after %d documents: %s" n
        (Mongoc.Bson.as_relaxed_extended_json d)
  | None -> ());
  ok "Cursor.error" (Mongoc.Cursor.error cursor);
  Alcotest.(check (list (Json.testable Json.Exact)))
    "documents"
    (List.init n (fun i -> Json.parse (document i)))
    (List.rev_map Json.parse !documents)

let drop () =
  with_client @@ fun client ->
  with_database client @@ fun name db ->
  ignore
    (with_collection db "kept" @@ fun coll -> insert_one coll {|{"_id": 1}|});
  with_collection db "dropped" (fun coll ->
      ignore (insert_one coll {|{"_id": 1}|});
      once "get_collection_names" "dropped" (collection_names db);
      ok "Collection.drop" (Mongoc.Collection.drop coll));
  absent "get_collection_names" "dropped" (collection_names db);
  once "get_database_names" name (database_names client);
  ok "Database.drop" (Mongoc.Database.drop db);
  absent "get_database_names" name (database_names client)

let basics =
  ( "server",
    [
      Server.case "database and collection names round-trip" names;
      Server.case "insert_one then count_documents gives 1" count_documents;
      Server.case "insert_one of a duplicate _id is Error" duplicate_id;
      Server.case "insert_many then find yields every document" find_all;
      Server.case "drop removes the name" drop;
    ] )

(* CRUD spec tests *)

(* A unique database for each database name of the file, within one test. *)
let with_databases client names f =
  let rec loop acc = function
    | [] -> f (List.rev acc)
    | spec_name :: names ->
        with_database client (fun _ db -> loop ((spec_name, db) :: acc) names)
  in
  loop [] (List.sort_uniq compare names)

let find_documents ?opts coll filter =
  with_cursor coll filter ?opts to_list |> List.map Json.parse

let reply = function
  | Ok r ->
      let json = Mongoc.Bson.as_relaxed_extended_json r in
      Mongoc.Bson.destroy r;
      Ok (Json.parse json)
  | Error e -> Error (Mongoc.Bson.Error.message e)

(* An operation's result, as JSON, or its error message. *)
let run_operation coll op =
  let args = Option.value ~default:(`Assoc []) (Json.member "arguments" op) in
  let opts keys =
    match
      List.filter_map
        (fun k -> Option.map (fun v -> (k, v)) (Json.member k args))
        keys
    with
    | [] -> None
    | fields -> Some (Json.to_string (`Assoc fields))
  in
  match Json.string "name" op with
  | "find" ->
      let filter =
        Option.value ~default:(`Assoc []) (Json.member "filter" args)
      in
      Ok
        (`List
           (find_documents
              ?opts:(opts [ "sort"; "skip"; "limit"; "batchSize" ])
              coll (Json.to_string filter)))
  | "insertOne" ->
      with_document (Json.to_string (Option.get (Json.member "document" args)))
      @@ fun d -> reply (Mongoc.Collection.insert_one coll d)
  | "insertMany" ->
      with_documents (List.map Json.to_string (Json.list "documents" args))
      @@ fun ds ->
      with_opts (opts [ "ordered" ]) @@ fun opts ->
      reply (Mongoc.Collection.insert_many ?opts coll ds)
  | name -> Alcotest.failf "operation %s is not implemented" name

let check_operation coll op =
  let result = run_operation coll op in
  match (Json.member "expectError" op, result) with
  | Some _, Ok r ->
      Alcotest.failf "expected an error, got %s" (Json.to_string r)
  | Some _, Error _ -> ()
  | None, Error m -> Alcotest.failf "unexpected error: %s" m
  | None, Ok actual -> (
      match Json.member "expectResult" op with
      | None -> ()
      | Some expected ->
          let ok =
            match (expected, actual) with
            (* The documents of a cursor are root-level documents. *)
            | `List es, `List l when Json.string "name" op = "find" ->
                List.length es = List.length l
                && List.for_all2 (Json.matches ~root:true) es l
            | _ -> Json.matches ~root:true expected actual
          in
          if not ok then
            Alcotest.failf "expectResult %s does not match %s"
              (Json.to_string expected) (Json.to_string actual))

let crud_test json test =
  let entities = Json.list "createEntities" json in
  let entity kind id =
    List.find_map
      (fun e ->
        match Json.member kind e with
        | Some x when Json.string "id" x = id -> Some x
        | _ -> None)
      entities
    |> function
    | Some x -> x
    | None -> Alcotest.failf "no %s entity %s" kind id
  in
  let collection id =
    let c = entity "collection" id in
    let d = entity "database" (Json.string "database" c) in
    (Json.string "databaseName" d, Json.string "collectionName" c)
  in
  let initial = Json.list "initialData" json in
  let outcome = Json.list "outcome" test in
  let database_names =
    List.map (Json.string "databaseName") (initial @ outcome)
    @ List.filter_map
        (fun e ->
          Option.map (Json.string "databaseName") (Json.member "database" e))
        entities
  in
  with_client @@ fun client ->
  with_databases client database_names @@ fun dbs ->
  let with_spec_collection (db, coll) f =
    with_collection (List.assoc db dbs) coll f
  in
  List.iter
    (fun d ->
      let documents = List.map Json.to_string (Json.list "documents" d) in
      if documents <> [] then
        with_spec_collection
          (Json.string "databaseName" d, Json.string "collectionName" d)
          (fun coll -> ignore (insert_many coll documents)))
    initial;
  List.iter
    (fun op ->
      with_spec_collection
        (collection (Json.string "object" op))
        (fun coll -> check_operation coll op))
    (Json.list "operations" test);
  List.iter
    (fun d ->
      with_spec_collection
        (Json.string "databaseName" d, Json.string "collectionName" d)
      @@ fun coll ->
      Alcotest.(check (list (Json.testable Json.Exact)))
        (Printf.sprintf "outcome of %s" (Json.string "collectionName" d))
        (Json.list "documents" d)
        (find_documents coll "{}" ~opts:{|{"sort": {"_id": 1}}|}))
    outcome

let crud_cases ~file json =
  List.concat_map
    (fun test ->
      let description = Json.string "description" test in
      let skip =
        if Option.is_some (Json.member "expectEvents" test) then
          Some "expectEvents needs APM, which is not bound"
        else None
      in
      let main =
        match skip with
        | Some _ -> Spec.case ~file ?skip description ignore
        | None -> Server.case description (fun () -> crud_test json test)
      in
      (* insert_many drops the reply when it returns Error (#6). *)
      let error_results =
        List.filter_map
          (fun op ->
            match Json.member "expectError" op with
            | Some e when Option.is_some (Json.member "expectResult" e) ->
                Some
                  (Spec.case ~file
                     ~skip:"the binding drops the reply on Error (#6)"
                     (description ^ ": expectError.expectResult")
                     ignore)
            | _ -> None)
          (Json.list "operations" test)
      in
      main :: error_results)
    (Json.list "tests" json)

let crud =
  List.map
    (fun file ->
      (file, crud_cases ~file (Spec.json_file "crud/tests/unified" file)))
    [ "find.json"; "insertOne.json"; "insertMany.json" ]

(* The cram test of bin/ runs only when MONGOC_TEST_URI is set. *)
let cram =
  if Server.required () then []
  else
    [
      ( "cram",
        [
          Alcotest.test_case "bin/omong.t (set MONGOC_TEST_URI)" `Quick
            (fun () -> Alcotest.skip ());
        ] );
    ]

let () = run "server" ((basics :: crud) @ cram)
