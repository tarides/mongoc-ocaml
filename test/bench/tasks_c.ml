(* The C baseline: the tasks of Tasks_ocaml written with libbson and libmongoc
   in bench_stubs.c, with the same calls, JSON strings and opts. Each "do task"
   phase is one call to C, timed by the same loop. Inputs are copied into C
   memory during set-up. *)

open Loop

let task = Loop.task C
let release = Stubs.release

let bson (env : Env.t) =
  let n = env.sizes.n in
  List.concat_map
    (fun (name, json, size) ->
      let task = task ~group:"bson" ~scoring:(size * n) ~ops:n in
      let actual = String.length json * n in
      let decode canonical () =
        let d = Stubs.doc_of_json json in
        (timed (fun () -> Stubs.decode d canonical n), fun () -> release d)
      in
      [
        task ~composite:"BSONBench" ~name:("encode_" ^ name) ~actual (fun () ->
            let s = Stubs.cstr json in
            (timed (fun () -> Stubs.encode s n), fun () -> release s));
        task ~composite:"BSONBench"
          ~name:("decode_canonical_" ^ name)
          ~actual (decode true);
        task ~name:("decode_relaxed_" ^ name) ~actual (decode false);
      ])
    (Env.bson_datasets env)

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
  let coll = Stubs.collection s.c_client s.db "find_one" in
  let opts = Stubs.doc_of_json Env.find_one_opts in
  let found = ref 0 in
  let run =
    if handle_per_op then fun () ->
      found := Stubs.find_one_handle_per_op s.c_client s.db "find_one" opts n
    else fun () -> found := Stubs.find_one coll opts n
  in
  ( {
      before = (fun () -> found := 0);
      run;
      after = (fun () -> Env.expect "documents found" ~expected:n !found);
    },
    fun () ->
      release opts;
      release coll )

(* Variants of bench_find_many: 0 borrows each document, 1 copies it with
   bson_copy, 2 copies its bytes with memcpy. *)
let find_many_task ~name ~group variant (env : Env.t) =
  let n = env.sizes.n in
  task ~group ~name
    ~scoring:(Env.tweet_scoring_size * n)
    ~actual:(String.length env.data.tweet * n)
    ~ops:n ~server:true
  @@ fun () ->
  let s = Env.server env in
  Lazy.force env.find_many;
  let coll = Stubs.collection s.c_client s.db "find_many" in
  let filter = Stubs.doc_of_json "{}" in
  let count = ref 0 in
  ( {
      before = nothing;
      run = (fun () -> count := Stubs.find_many coll filter variant);
      after = (fun () -> Env.expect "documents read" ~expected:n !count);
    },
    fun () ->
      release filter;
      release coll )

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
  let coll = Stubs.collection s.c_client s.db Env.corpus in
  let doc = Stubs.doc_of_json json in
  let opts = Stubs.doc_of_json Env.insert_opts in
  let docs = if many then Some (Stubs.doc_array doc k) else None in
  let run =
    match docs with
    | Some docs -> fun () -> Stubs.insert_many coll docs k opts
    | None -> fun () -> Stubs.insert_one coll doc opts k
  in
  ( insert_phases env ~expected:k run,
    fun () ->
      Option.iter release docs;
      release opts;
      release doc;
      release coll )

let ldjson_import (env : Env.t) =
  let { Env.files; lines; _ } = env.sizes in
  task ~group:"parallel" ~name:"ldjson_import_sequential"
    ~scoring:(Env.ldjson_scoring_size * files * lines)
    ~actual:((String.length env.data.ldjson_line + 1) * files * lines)
    ~ops:(files * lines) ~server:true
  @@ fun () ->
  let s = Env.server env in
  let dir = Lazy.force env.ldjson in
  let coll = Stubs.collection s.c_client s.db Env.corpus in
  let opts = Stubs.doc_of_json Env.unordered_insert_opts in
  let imported = ref 0 in
  let phases =
    insert_phases env ~expected:(files * lines) (fun () ->
        imported := Stubs.ldjson_import coll dir files opts)
  in
  ( {
      phases with
      after =
        (fun () ->
          Env.expect "documents read" ~expected:(files * lines) !imported;
          phases.after ());
    },
    fun () ->
      release opts;
      release coll )

let ldjson_export (env : Env.t) =
  let { Env.files; lines; _ } = env.sizes in
  task ~group:"parallel" ~name:"ldjson_export_sequential"
    ~scoring:(Env.ldjson_scoring_size * files * lines)
    ~actual:((String.length env.data.ldjson_line + 1) * files * lines)
    ~ops:(files * lines) ~server:true
  @@ fun () ->
  let s = Env.server env in
  Lazy.force env.export;
  let coll = Stubs.collection s.c_client s.db "ldjson_export" in
  let filter = Stubs.doc_of_json "{}" in
  let out = Filename.concat env.workdir "export-c" in
  let written = ref 0 in
  ( {
      before =
        (fun () ->
          written := 0;
          Env.clean_dir out);
      run =
        (fun () -> written := Stubs.ldjson_export coll filter out files lines);
      after =
        (fun () ->
          Env.expect "lines written" ~expected:(files * lines) !written;
          Env.expect "lines in the files" ~expected:(files * lines)
            (Env.count_lines out));
    },
    fun () ->
      Env.remove out;
      release filter;
      release coll )

let micros (env : Env.t) =
  let m = env.sizes.micro in
  let small = env.data.small in
  let task = task ~group:"micro" ~ops:m in
  [
    task ~name:"get_major_version" ~actual:0 (fun () ->
        let sum = ref 0 in
        ( {
            before = nothing;
            run = (fun () -> sum := Stubs.get_major_version m);
            after =
              (fun () ->
                Env.expect "sum of major versions"
                  ~expected:(m * Mongoc.get_major_version ())
                  !sum);
          },
          nothing ));
    task ~name:"new_from_json_small" ~actual:(String.length small) (fun () ->
        let s = Stubs.cstr small in
        (timed (fun () -> Stubs.encode s m), fun () -> release s));
    task ~name:"as_json_small" ~actual:(String.length small) (fun () ->
        let d = Stubs.doc_of_json small in
        (timed (fun () -> Stubs.decode d false m), fun () -> release d));
  ]

let all env =
  bson env
  @ [
      find_one_task ~group:"single" ~name:"find_one" ~handle_per_op:false env;
      insert_task ~many:false ~size:`Small env;
      insert_task ~many:false ~size:`Large env;
      find_many_task ~name:"find_many" ~group:"multi" 0 env;
      insert_task ~many:true ~size:`Small env;
      insert_task ~many:true ~size:`Large env;
      ldjson_import env;
      ldjson_export env;
      find_many_task ~name:"find_many_copy" ~group:"ownership" 1 env;
      find_many_task ~name:"find_many_memcpy" ~group:"ownership" 2 env;
      find_one_task ~group:"ownership" ~name:"find_one_handle_per_op"
        ~handle_per_op:true env;
    ]
  @ micros env
