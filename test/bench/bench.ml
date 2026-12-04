(* The benchmark harness of issue #8. See README.md. *)

let smoke = ref false
let alloc = ref false
let tasks = ref ""
let output = ref ""
let workdir = ref (Filename.get_temp_dir_name ())
let print_synthetic = ref false
let list = ref false

let usage =
  "bench.exe [--smoke] [--alloc] [--tasks REGEX] [--output FILE] [--workdir \
   DIR] [--print-synthetic] [--list]"

let spec =
  Arg.align
    [
      ("--smoke", Arg.Set smoke, " One iteration of each task with N = 10");
      ( "--alloc",
        Arg.Set alloc,
        " Allocation pass: 3 iterations under malloc_count.so; a task fails if \
         the C heap grows in every iteration after the first" );
      ( "--tasks",
        Arg.Set_string tasks,
        "REGEX Run the tasks whose side/name (e.g. ocaml/encode_flat) matches \
         REGEX, in OCaml Str syntax: \\| is alternation, \\( \\) groups" );
      ("--output", Arg.Set_string output, "FILE Write the results as JSON");
      ( "--workdir",
        Arg.Set_string workdir,
        "DIR Where LDJSON files go (1.13 GB in a full run; default: the \
         temporary directory)" );
      ( "--print-synthetic",
        Arg.Set print_synthetic,
        " Print the synthetic TWEET and LDJSON line, and exit" );
      ("--list", Arg.Set list, " List the tasks, and exit");
    ]

let say fmt =
  Printf.ksprintf
    (fun s ->
      print_endline s;
      flush stdout)
    fmt

(* Both sides: as_X (new_from_json (as_X (new_from_json json))) equals as_X
   (new_from_json json), for FLAT, DEEP and FULL, canonical and relaxed. *)
let sanity (env : Env.t) =
  let ocaml json f =
    Env.with_doc json @@ fun d1 ->
    let j1 = f d1 in
    Env.with_doc j1 @@ fun d2 -> f d2 = j1
  in
  let failures =
    List.concat_map
      (fun (name, json, _) ->
        List.filter_map
          (fun (side, mode, ok) ->
            if ok then None else Some (Printf.sprintf "%s %s %s" side name mode))
          [
            ( "ocaml",
              "canonical",
              ocaml json Mongoc.Bson.as_canonical_extended_json );
            ("ocaml", "relaxed", ocaml json Mongoc.Bson.as_relaxed_extended_json);
            ("c", "canonical", Stubs.round_trip json true);
            ("c", "relaxed", Stubs.round_trip json false);
          ])
      (Env.bson_datasets env)
  in
  match failures with
  | [] -> say "sanity: the JSON round trip holds for FLAT, DEEP and FULL"
  | l -> failwith ("sanity: the JSON round trip fails: " ^ String.concat ", " l)

let ok what = Env.ok what

let with_server f =
  let uri = Mongoc_test.Server.uri () in
  let u = ok "Uri.new_with_error" (Mongoc.Uri.new_with_error uri) in
  Fun.protect ~finally:(fun () -> Mongoc.Uri.destroy u) @@ fun () ->
  let client =
    ok "Client.new_from_uri_with_error"
      (Mongoc.Client.new_from_uri_with_error u)
  in
  Fun.protect ~finally:(fun () -> Mongoc.Client.destroy client) @@ fun () ->
  Stubs.with_handle (Stubs.client uri) @@ fun c_client ->
  Stubs.with_handle (Stubs.client uri) @@ fun helper ->
  let db = Mongoc_test.Names.database () in
  let server = { Env.uri; db; client; c_client; helper } in
  Fun.protect
    ~finally:(fun () ->
      let d = Mongoc.Client.get_database client db in
      Fun.protect ~finally:(fun () -> Mongoc.Database.destroy d) @@ fun () ->
      match Mongoc.Database.drop d with
      | Ok () -> ()
      | Error e ->
          prerr_endline
            ("cannot drop " ^ db ^ ": " ^ Mongoc.Bson.Error.message e))
    (fun () -> f (Some server))

let with_workdir f =
  let state = Random.State.make_self_init () in
  let dir =
    Filename.concat !workdir
      (Printf.sprintf "mongoc-bench-%d-%06x" (Unix.getpid ())
         (Random.State.bits state land 0xffffff))
  in
  Sys.mkdir dir 0o700;
  Fun.protect ~finally:(fun () -> Env.remove dir) (fun () -> f dir)

(* Under --alloc, whether the C heap grew in every iteration after the first: a
   leak. The first iteration may grow it once (a connection, a cache). *)
let grows (samples : Loop.sample list) =
  match samples with
  | _ :: (_ :: _ as rest) ->
      List.for_all
        (fun (s : Loop.sample) ->
          match s.malloc with Some m -> m.live_bytes > 0. | None -> false)
        rest
  | _ -> false

(* Ctrl-C raises Sys.Break. When it comes during a [~finally] (a teardown, the
   database drop), Fun.protect wraps it in Fun.Finally_raised, once per
   enclosing [~finally]. *)
let rec is_break = function
  | Sys.Break -> true
  | Fun.Finally_raised e -> is_break e
  | _ -> false

let run_task (task : Loop.task) policy =
  say "%s ..." (Loop.id task);
  let load_before = Provenance.load_average () in
  let phases, teardown = task.prepare () in
  let samples =
    Fun.protect ~finally:teardown (fun () ->
        Loop.measure ~full_gc:!alloc policy phases)
  in
  if !alloc && grows samples then
    failwith
      (Printf.sprintf
         "the C heap grows in every iteration after the first (live bytes: %s)"
         (String.concat ", "
            (List.map
               (fun (s : Loop.sample) ->
                 match s.malloc with
                 | Some m -> Printf.sprintf "%.0f" m.live_bytes
                 | None -> "-")
               samples)));
  let load = (load_before, Provenance.load_average ()) in
  let r = { Results.task; samples; load } in
  say "%s: %d iterations, median %.3f s%s%s" (Loop.id task)
    (List.length samples) (Results.median_s r)
    (match Results.mb_s r with
    | Some x -> Printf.sprintf ", %.2f MB/s" x
    | None -> Printf.sprintf ", %.1f ns/op" (Results.ns_per_op r))
    (match load with
    | Some b, Some a -> Printf.sprintf ", load %.2f -> %.2f" b a
    | _ -> "");
  r

(* Each C task right after the OCaml task of the same name, so that a drift of
   the machine over a run (frequency, temperature, other load) affects both
   sides of a comparison alike. A C task with no OCaml counterpart follows the C
   task it follows in [c]. *)
let interleave (ocaml : Loop.task list) (c : Loop.task list) =
  let paired (t : Loop.task) =
    List.exists (fun (o : Loop.task) -> o.name = t.name) ocaml
  in
  let rec unpaired = function
    | t :: rest when not (paired t) -> t :: unpaired rest
    | _ -> []
  in
  let rec after t = function
    | [] -> []
    | x :: rest -> if x == t then unpaired rest else after t rest
  in
  List.concat_map
    (fun (o : Loop.task) ->
      match List.find_opt (fun (t : Loop.task) -> t.name = o.name) c with
      | Some t -> o :: t :: after t c
      | None -> [ o ])
    ocaml
  @ unpaired c

let kind () =
  match (!smoke, !alloc) with
  | false, false -> "full"
  | true, false -> "smoke"
  | false, true -> "alloc"
  | true, true -> "smoke-alloc"

let main () =
  let sizes = if !smoke then Env.smoke else Env.full in
  let selected (t : Loop.task) =
    !tasks = ""
    ||
    match Str.search_forward (Str.regexp !tasks) (Loop.id t) 0 with
    | _ -> true
    | exception Not_found -> false
  in
  let tasks env =
    List.filter selected (interleave (Tasks_ocaml.all env) (Tasks_c.all env))
  in
  if !list then (
    (* Before loading anything: listing needs neither the datasets nor a server,
       since building a task runs none of it. *)
    let env = Env.make ~sizes ~data:Datasets.empty ~server:None ~workdir:"" in
    List.iter (fun t -> print_endline (Loop.id t)) (tasks env);
    0)
  else
    let data = Datasets.load () in
    let policy =
      if !alloc then Loop.Fixed 3
      else if !smoke then Loop.Fixed 1
      else Loop.Spec
    in
    let shim = Lazy.force Loop.shim in
    if !alloc && not shim then
      failwith "--alloc: malloc_count.so is not loaded (LD_PRELOAD)";
    let availability = Lazy.force Mongoc_test.Server.availability in
    (match availability with
    | Error e when Mongoc_test.Server.required () ->
        failwith
          (Printf.sprintf "no MongoDB at %s (%s is set): %s"
             (Mongoc_test.Server.uri ())
             Mongoc_test.Server.variable e)
    | _ -> ());
    let with_server f =
      if Result.is_ok availability then with_server f else f None
    in
    (* Fails now, not after an hour of tasks, if the results cannot be written;
       without truncating it: an interrupted run keeps the previous results. *)
    if !output <> "" then
      Out_channel.with_open_gen
        [ Open_wronly; Open_creat; Open_append; Open_binary ]
        0o644 !output ignore;
    with_workdir @@ fun dir ->
    with_server @@ fun server ->
    let env = Env.make ~sizes ~data ~server ~workdir:dir in
    let all = tasks env in
    sanity env;
    let runnable, skipped =
      List.partition
        (fun (t : Loop.task) -> (not t.server) || server <> None)
        all
    in
    let skipped = List.map Loop.id skipped in
    if skipped <> [] then
      say "no MongoDB at %s: %d server tasks skipped: %s; set %s to require one"
        (Mongoc_test.Server.uri ())
        (List.length skipped)
        (String.concat ", " skipped)
        Mongoc_test.Server.variable;
    let provenance = Provenance.collect ~data ~server ~shim in
    let results, failed =
      List.fold_left
        (fun (results, failed) task ->
          match run_task task policy with
          | r -> (r :: results, failed)
          | exception e when is_break e -> raise Sys.Break
          | exception e ->
              let m =
                match e with
                | Failure m | Invalid_argument m | Sys_error m -> m
                | e -> Printexc.to_string e
              in
              say "%s FAILED: %s" (Loop.id task) m;
              (results, Loop.id task :: failed))
        ([], []) runnable
    in
    let results = List.rev results and failed = List.rev failed in
    Results.summary results;
    if !output <> "" then (
      Results.write !output
        (Results.json ~kind:(kind ()) ~provenance ~skipped ~failed results);
      say "results written to %s" !output);
    if failed = [] then 0
    else (
      say "%d tasks failed: %s" (List.length failed) (String.concat ", " failed);
      1)

let () =
  Arg.parse spec (fun a -> raise (Arg.Bad ("unexpected argument " ^ a))) usage;
  if !print_synthetic then (
    print_string (Datasets.synthetic_tweet ());
    print_endline (Datasets.synthetic_ldjson_line ());
    exit 0);
  (* Ctrl-C raises Sys.Break, so that the finalisers remove the work directory
     and drop the database. The handler is outside Fun.protect, so that it also
     catches a Ctrl-C during Mongoc.init or Mongoc.cleanup. *)
  Sys.catch_break true;
  let code =
    try
      Stubs.clock_init ();
      Mongoc.init ();
      Fun.protect ~finally:Mongoc.cleanup main
    with
    | Failure m | Sys_error m ->
        prerr_endline m;
        1
    | e when is_break e ->
        prerr_endline "interrupted";
        130
  in
  exit code
