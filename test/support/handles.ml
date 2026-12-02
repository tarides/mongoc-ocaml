(* Scoped handles: each [with_*] function destroys what it creates, even when
   the test fails, so that a sanitizer run (#9) reports only the binding's own
   leaks. Documents returned by [Cursor.next] belong to the cursor and are not
   destroyed here. *)

open Mongoc

let ok what = function
  | Ok x -> x
  | Error e -> Alcotest.failf "%s: %s" what (Bson.Error.message e)

let protect destroy x f =
  Fun.protect ~finally:(fun () -> destroy x) (fun () -> f x)

let with_uri s f =
  protect Uri.destroy (ok ("Uri.new_with_error " ^ s) (Uri.new_with_error s)) f

let with_client f =
  with_uri (Server.uri ()) @@ fun uri ->
  protect Client.destroy
    (ok "Client.new_from_uri_with_error" (Client.new_from_uri_with_error uri))
    f

(* A database with a unique name, dropped at the end. *)
let with_database client f =
  let name = Names.database () in
  protect Database.destroy (Client.get_database client name) @@ fun db ->
  let dropped = ref false in
  let drop () =
    dropped := true;
    Database.drop db
  in
  Fun.protect
    ~finally:(fun () -> if not !dropped then ignore (drop ()))
    (fun () ->
      let r = f name db in
      ok ("Database.drop " ^ name) (drop ());
      r)

let with_collection db name f =
  protect Collection.destroy (Database.get_collection db name) f

let with_document json f =
  protect Bson.destroy
    (ok ("Bson.new_from_json " ^ json) (Bson.new_from_json json))
    f

let with_documents jsons f =
  let rec loop acc = function
    | [] -> f (List.rev acc)
    | json :: jsons -> with_document json (fun d -> loop (d :: acc) jsons)
  in
  loop [] jsons

let with_opts opts f =
  match opts with
  | None -> f None
  | Some json -> with_document json (fun d -> f (Some d))

let with_cursor ?opts coll filter f =
  with_document filter @@ fun filter ->
  with_opts opts @@ fun opts ->
  protect Cursor.destroy (Collection.find ?opts coll filter) f

(* The documents of a cursor as relaxed extended JSON. Each is converted before
   the next call to [Cursor.next], which reuses it (#10). *)
let to_list cursor =
  let rec loop acc =
    match Cursor.next cursor with
    | Some d -> loop (Bson.as_relaxed_extended_json d :: acc)
    | None -> List.rev acc
  in
  let documents = loop [] in
  ok "Cursor.error" (Cursor.error cursor);
  documents

(* Insert replies are [bson_t] structs initialised by libmongoc: [Bson.destroy]
   frees their buffer, not the struct. *)
let reply what result =
  let r = ok what result in
  let json = Bson.as_relaxed_extended_json r in
  Bson.destroy r;
  json

let insert_one ?opts coll json =
  with_document json @@ fun d ->
  with_opts opts @@ fun opts ->
  reply "Collection.insert_one" (Collection.insert_one ?opts coll d)

let insert_many ?opts coll jsons =
  with_documents jsons @@ fun ds ->
  with_opts opts @@ fun opts ->
  reply "Collection.insert_many" (Collection.insert_many ?opts coll ds)
