(* The tasks run through the public Mongoc API. Each frees what it allocates:
   documents, insert replies, cursors, collections and copies. Tasks_c holds
   their C counterparts, call for call. *)

open Loop

let task = Loop.task OCaml

let encode json n () =
  for _ = 1 to n do
    Mongoc.Bson.destroy (Env.parse json)
  done

let decode f json n () =
  let d = Env.parse json in
  ( timed (fun () ->
        for _ = 1 to n do
          ignore (Sys.opaque_identity (f d))
        done),
    fun () -> Mongoc.Bson.destroy d )

let bson (env : Env.t) =
  let n = env.sizes.n in
  List.concat_map
    (fun (name, json, size) ->
      let task = task ~group:"bson" ~scoring:(size * n) ~ops:n in
      let actual = String.length json * n in
      [
        task ~composite:"BSONBench" ~name:("encode_" ^ name) ~actual (fun () ->
            (timed (encode json n), nothing));
        task ~composite:"BSONBench"
          ~name:("decode_canonical_" ^ name)
          ~actual
          (decode Mongoc.Bson.as_canonical_extended_json json n);
        task ~name:("decode_relaxed_" ^ name) ~actual
          (decode Mongoc.Bson.as_relaxed_extended_json json n);
      ])
    (Env.bson_datasets env)

(* One find by _id with the opts {"limit": 1}: 1 if it returns a document. *)
let find_one coll opts i =
  let filter = Env.parse (Printf.sprintf {|{"_id": %d}|} i) in
  let cursor = Mongoc.Collection.find ~opts coll filter in
  let found =
    match Mongoc.Cursor.next cursor with
    | Some _ -> 1
    | None ->
        Env.ok "Cursor.error" (Mongoc.Cursor.error cursor);
        0
  in
  Mongoc.Cursor.destroy cursor;
  Mongoc.Bson.destroy filter;
  found

let find_one_task ~group ~name ~handle_per_op (env : Env.t) =
  let n = env.sizes.n in
  task ~group ~name
    ?composite:(if handle_per_op then None else Some "SingleBench")
    ~scoring:(Env.tweet_scoring_size * n)
    ~actual:(String.length env.data.tweet * n)
    ~ops:n ~server:true
  @@ fun () ->
  let s = Env.server env in
  Lazy.force env.find_one;
  let coll = Mongoc.Client.get_collection s.client s.db "find_one" in
  let opts = Env.parse Env.find_one_opts in
  let found = ref 0 in
  let run =
    if handle_per_op then fun () ->
      for i = 1 to n do
        let coll = Mongoc.Client.get_collection s.client s.db "find_one" in
        found := !found + find_one coll opts i;
        Mongoc.Collection.destroy coll
      done
    else fun () ->
      for i = 1 to n do
        found := !found + find_one coll opts i
      done
  in
  ( {
      before = (fun () -> found := 0);
      run;
      after = (fun () -> Env.expect "documents found" ~expected:n !found);
    },
    fun () ->
      Mongoc.Bson.destroy opts;
      Mongoc.Collection.destroy coll )

(* Drains a find over the whole collection, calling [each] on each document. *)
let drain ~each coll filter =
  let cursor = Mongoc.Collection.find coll filter in
  let rec loop k =
    match Mongoc.Cursor.next cursor with
    | Some d ->
        each d;
        loop (k + 1)
    | None -> k
  in
  let k = loop 0 in
  Env.ok "Cursor.error" (Mongoc.Cursor.error cursor);
  Mongoc.Cursor.destroy cursor;
  k

let finalised = ref 0

let finaliser d =
  incr finalised;
  Mongoc.Bson.destroy d

(* The spec's find_many reads each document where the cursor holds it. The
   variants for #10 copy it, or copy it and leave its destruction to a
   finaliser; they and the matching borrow variant end with Gc.full_major, so
   that finalisers run inside the timed phase. *)
type find_many = Borrow | Borrow_gc | Copy | Finalise

let find_many_task variant (env : Env.t) =
  let n = env.sizes.n in
  let name, group, composite =
    match variant with
    | Borrow -> ("find_many", "multi", None)
    | Borrow_gc -> ("find_many_borrow_gc", "ownership", None)
    | Copy -> ("find_many_copy", "ownership", None)
    | Finalise -> ("find_many_finalise", "ownership", None)
  in
  task ~group ~name ?composite
    ~scoring:(Env.tweet_scoring_size * n)
    ~actual:(String.length env.data.tweet * n)
    ~ops:n ~server:true
  @@ fun () ->
  let s = Env.server env in
  Lazy.force env.find_many;
  let coll = Mongoc.Client.get_collection s.client s.db "find_many" in
  let filter = Env.parse "{}" in
  let count = ref 0 in
  let run =
    match variant with
    | Borrow -> fun () -> count := drain ~each:ignore coll filter
    | Borrow_gc ->
        fun () ->
          count := drain ~each:ignore coll filter;
          Gc.full_major ()
    | Copy ->
        fun () ->
          count :=
            drain
              ~each:(fun d -> Mongoc.Bson.destroy (Mongoc.Bson.copy d))
              coll filter;
          Gc.full_major ()
    | Finalise ->
        fun () ->
          count :=
            drain
              ~each:(fun d -> Gc.finalise finaliser (Mongoc.Bson.copy d))
              coll filter;
          Gc.full_major ()
  in
  ( {
      before = (fun () -> finalised := 0);
      run;
      after =
        (fun () ->
          Env.expect "documents read" ~expected:n !count;
          if variant = Finalise then
            Env.expect "documents finalised" ~expected:n !finalised);
    },
    fun () ->
      Mongoc.Bson.destroy filter;
      Mongoc.Collection.destroy coll )

(* Drops and creates "corpus" before each iteration, then checks its count. *)
let insert_phases (env : Env.t) ~expected run =
  let s = Env.server env in
  {
    before = (fun () -> Stubs.recreate s.helper s.db Env.corpus);
    run;
    after =
      (fun () ->
        Env.expect "documents inserted" ~expected (Env.count s Env.corpus));
  }

let insert_task ~many ~size (env : Env.t) =
  let json, k, scoring_size, suffix = Env.insert_dataset env size in
  let name, group, composite =
    if many then ("insert_many_" ^ suffix, "multi", None)
    else ("insert_one_" ^ suffix, "single", Some "SingleBench")
  in
  task ~group ~name ?composite ~scoring:(scoring_size * k)
    ~actual:(String.length json * k)
    ~ops:k ~server:true
  @@ fun () ->
  let s = Env.server env in
  let coll = Mongoc.Client.get_collection s.client s.db Env.corpus in
  let doc = Env.parse json in
  let opts = Env.parse Env.insert_opts in
  let run =
    if many then
      let docs = List.init k (fun _ -> doc) in
      fun () ->
        Mongoc.Bson.destroy
          (Env.ok "Collection.insert_many"
             (Mongoc.Collection.insert_many ~opts coll docs))
    else fun () ->
      for _ = 1 to k do
        Mongoc.Bson.destroy
          (Env.ok "Collection.insert_one"
             (Mongoc.Collection.insert_one ~opts coll doc))
      done
  in
  ( insert_phases env ~expected:k run,
    fun () ->
      Mongoc.Bson.destroy opts;
      Mongoc.Bson.destroy doc;
      Mongoc.Collection.destroy coll )

let read_documents path =
  let ic = open_in_bin path in
  Fun.protect ~finally:(fun () -> close_in ic) @@ fun () ->
  let rec loop acc =
    match input_line ic with
    | line -> loop (Env.parse line :: acc)
    | exception End_of_file -> List.rev acc
  in
  loop []

let ldjson_import (env : Env.t) =
  let { Env.files; lines; _ } = env.sizes in
  task ~group:"parallel" ~name:"ldjson_import_sequential"
    ~scoring:(Env.ldjson_scoring_size * files * lines)
    ~actual:((String.length env.data.ldjson_line + 1) * files * lines)
    ~ops:(files * lines) ~server:true
  @@ fun () ->
  let s = Env.server env in
  let dir = Lazy.force env.ldjson in
  let coll = Mongoc.Client.get_collection s.client s.db Env.corpus in
  let opts = Env.parse Env.unordered_insert_opts in
  let run () =
    for f = 0 to files - 1 do
      let docs = read_documents (Env.ldjson_file dir f) in
      Mongoc.Bson.destroy
        (Env.ok "Collection.insert_many"
           (Mongoc.Collection.insert_many ~opts coll docs));
      List.iter Mongoc.Bson.destroy docs
    done
  in
  ( insert_phases env ~expected:(files * lines) run,
    fun () ->
      Mongoc.Bson.destroy opts;
      Mongoc.Collection.destroy coll )

let ldjson_export (env : Env.t) =
  let { Env.files; lines; _ } = env.sizes in
  task ~group:"parallel" ~name:"ldjson_export_sequential"
    ~scoring:(Env.ldjson_scoring_size * files * lines)
    ~actual:((String.length env.data.ldjson_line + 1) * files * lines)
    ~ops:(files * lines) ~server:true
  @@ fun () ->
  let s = Env.server env in
  Lazy.force env.export;
  let coll = Mongoc.Client.get_collection s.client s.db "ldjson_export" in
  let filter = Env.parse "{}" in
  let out = Filename.concat env.workdir "export-ocaml" in
  let written = ref 0 in
  let run () =
    let cursor = Mongoc.Collection.find coll filter in
    for f = 0 to files - 1 do
      let oc = open_out_bin (Env.ldjson_file out f) in
      let rec loop l =
        if l < lines then
          match Mongoc.Cursor.next cursor with
          | Some d ->
              output_string oc (Mongoc.Bson.as_json d);
              output_char oc '\n';
              incr written;
              loop (l + 1)
          | None -> ()
      in
      loop 0;
      close_out oc
    done;
    Env.ok "Cursor.error" (Mongoc.Cursor.error cursor);
    Mongoc.Cursor.destroy cursor
  in
  ( {
      before =
        (fun () ->
          written := 0;
          Env.clean_dir out);
      run;
      after =
        (fun () ->
          Env.expect "lines written" ~expected:(files * lines) !written;
          Env.expect "lines in the files" ~expected:(files * lines)
            (Env.count_lines out));
    },
    fun () ->
      Env.remove out;
      Mongoc.Bson.destroy filter;
      Mongoc.Collection.destroy coll )

let micro ~name ~actual (env : Env.t) run =
  task ~group:"micro" ~name ~actual ~ops:env.sizes.micro (fun () ->
      (timed (run env.sizes.micro), nothing))

let micros (env : Env.t) =
  let small = env.data.small in
  [
    micro ~name:"get_major_version" ~actual:0 env (fun m () ->
        for _ = 1 to m do
          ignore (Sys.opaque_identity (Mongoc.get_major_version ()))
        done);
    (* The error buffer every fallible call allocates (#6), through the internal
       bson library, which exposes its type. *)
    micro ~name:"error_buffer" ~actual:0 env (fun m () ->
        for _ = 1 to m do
          ignore (Sys.opaque_identity Ctypes.(addr (make Bson.Error.t)))
        done);
    micro ~name:"new_from_json_small" ~actual:(String.length small) env
      (encode small);
    task ~group:"micro" ~name:"as_json_small" ~actual:(String.length small)
      ~ops:env.sizes.micro
      (decode Mongoc.Bson.as_json small env.sizes.micro);
  ]

let all env =
  bson env
  @ [
      find_one_task ~group:"single" ~name:"find_one" ~handle_per_op:false env;
      insert_task ~many:false ~size:`Small env;
      insert_task ~many:false ~size:`Large env;
      find_many_task Borrow env;
      insert_task ~many:true ~size:`Small env;
      insert_task ~many:true ~size:`Large env;
      ldjson_import env;
      ldjson_export env;
      find_many_task Borrow_gc env;
      find_many_task Copy env;
      find_many_task Finalise env;
      find_one_task ~group:"ownership" ~name:"find_one_handle_per_op"
        ~handle_per_op:true env;
    ]
  @ micros env
