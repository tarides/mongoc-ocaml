(* What the tasks of a run share: the sizes, the datasets, the server
   connections and the fixtures, built once, on first use, and shared by the
   OCaml and C tasks. *)

type sizes = {
  n : int;  (** Operations of the 10,000-operation tasks. *)
  large : int;  (** Operations of the LARGE_DOC tasks. *)
  micro : int;  (** Operations of a micro-benchmark iteration. *)
  files : int;  (** LDJSON files. *)
  lines : int;  (** Lines per LDJSON file. *)
}

let full =
  { n = 10_000; large = 10; micro = 1_000_000; files = 100; lines = 5_000 }

let smoke = { n = 10; large = 10; micro = 10; files = 2; lines = 10 }

type server = {
  uri : string;
  db : string;  (** A database of this run only, dropped at its end. *)
  client : Mongoc.Client.t;  (** The OCaml side's client. *)
  c_client : Stubs.client Stubs.handle;  (** The C side's client. *)
  helper : Stubs.client Stubs.handle;
      (** The harness's own client: drops and creates collections, reads the
          server's configuration. Never timed. *)
}

type t = {
  sizes : sizes;
  data : Datasets.t;
  server : server option;
  workdir : string;  (** A directory of this run only, removed at its end. *)
  find_one : unit Lazy.t;
  find_many : unit Lazy.t;
  ldjson : string Lazy.t;
  export : unit Lazy.t;
}

(* Collections: "find_one" holds n TWEETs with _id 1..n, "find_many" n TWEETs
   with generated _id, "ldjson_export" the LDJSON dataset, and "corpus" is
   dropped and created before each insert iteration. *)
let corpus = "corpus"

let ok what = function
  | Ok x -> x
  | Error e -> failwith (what ^ ": " ^ Mongoc.Bson.Error.message e)

let parse json = ok "Bson.new_from_json" (Mongoc.Bson.new_from_json json)

let with_doc json f =
  let d = parse json in
  Fun.protect ~finally:(fun () -> Mongoc.Bson.destroy d) (fun () -> f d)

let with_collection server name f =
  let c = Mongoc.Client.get_collection server.client server.db name in
  Fun.protect ~finally:(fun () -> Mongoc.Collection.destroy c) (fun () -> f c)

let insert_opts = {|{"validate": false, "writeConcern": {"w": 1}}|}

let unordered_insert_opts =
  {|{"validate": false, "writeConcern": {"w": 1}, "ordered": false}|}

let insert_many server name jsons =
  with_collection server name @@ fun coll ->
  with_doc unordered_insert_opts @@ fun opts ->
  let docs = List.map parse jsons in
  Fun.protect ~finally:(fun () -> List.iter Mongoc.Bson.destroy docs)
  @@ fun () ->
  Mongoc.Bson.destroy
    (ok "Collection.insert_many"
       (Mongoc.Collection.insert_many ~opts coll docs))

let count server name =
  with_collection server name @@ fun coll ->
  with_doc "{}" @@ fun filter ->
  Int64.to_int
    (ok "Collection.count_documents"
       (Mongoc.Collection.count_documents coll filter))

let expect what ~expected actual =
  if actual <> expected then
    failwith (Printf.sprintf "%s: %d instead of %d" what actual expected)

(* The synthetic TWEET with an _id field first. *)
let with_id json i =
  let i0 = String.index json '{' in
  Printf.sprintf {|{"_id": %d, %s|} i
    (String.sub json (i0 + 1) (String.length json - i0 - 1))

let ldjson_file dir i = Filename.concat dir (Printf.sprintf "ldjson%03d.txt" i)

(* The LDJSON input: [files] files of [lines] copies of the synthetic line. *)
let write_ldjson sizes data dir =
  Sys.mkdir dir 0o755;
  for i = 0 to sizes.files - 1 do
    Out_channel.with_open_bin (ldjson_file dir i) @@ fun oc ->
    for _ = 1 to sizes.lines do
      output_string oc data.Datasets.ldjson_line;
      output_char oc '\n'
    done
  done;
  dir

let rec remove path =
  if Sys.is_directory path then (
    Array.iter (fun f -> remove (Filename.concat path f)) (Sys.readdir path);
    Sys.rmdir path)
  else Sys.remove path

let make ~sizes ~data ~server ~workdir =
  let need () = Option.get server in
  let ldjson =
    lazy (write_ldjson sizes data (Filename.concat workdir "ldjson"))
  in
  {
    sizes;
    data;
    server;
    workdir;
    ldjson;
    find_one =
      lazy
        (let s = need () in
         insert_many s "find_one"
           (List.init sizes.n (fun i -> with_id data.Datasets.tweet (i + 1)));
         expect "find_one fixture" ~expected:sizes.n (count s "find_one"));
    find_many =
      lazy
        (let s = need () in
         insert_many s "find_many" (List.init sizes.n (fun _ -> data.tweet));
         expect "find_many fixture" ~expected:sizes.n (count s "find_many"));
    export =
      lazy
        (let s = need () in
         for _ = 1 to sizes.files do
           insert_many s "ldjson_export"
             (List.init sizes.lines (fun _ -> data.ldjson_line))
         done;
         expect "ldjson_export fixture"
           ~expected:(sizes.files * sizes.lines)
           (count s "ldjson_export"));
  }

let server env =
  match env.server with Some s -> s | None -> invalid_arg "Env.server"

(* The spec's dataset sizes, per operation. *)
let tweet_scoring_size = 1_622
let small_scoring_size = 275
let large_scoring_size = 2_731_089
let ldjson_scoring_size = 1_130

(* FLAT, DEEP and FULL of the current extended_bson.tgz, with the spec's sizes:
   the files are 8,100, 2,284 and 6,722 bytes. *)
let bson_datasets env =
  [
    ("flat", env.data.Datasets.flat, 7_531);
    ("deep", env.data.deep, 2_284);
    ("full", env.data.full, 5_734);
  ]

(* The document, operation count, spec size and name suffix of an insert
   task. *)
let insert_dataset env = function
  | `Small -> (env.data.small, env.sizes.n, small_scoring_size, "small")
  | `Large -> (env.data.large, env.sizes.large, large_scoring_size, "large")

(* The phases of an insert task, OCaml and C alike: drops and creates "corpus"
   before each iteration, untimed, with the harness's own client, then checks
   its count. *)
let insert_phases env ~expected run =
  let s = server env in
  Loop.
    {
      before = (fun () -> Stubs.recreate s.helper s.db corpus);
      run;
      after = (fun () -> expect "documents inserted" ~expected (count s corpus));
    }

let find_one_opts = {|{"limit": 1}|}

(* A fresh output directory for an export iteration. *)
let clean_dir dir =
  if Sys.file_exists dir then remove dir;
  Sys.mkdir dir 0o755

(* Counts the lines of the files of [dir]. *)
let count_lines dir =
  Array.fold_left
    (fun acc f ->
      In_channel.with_open_bin (Filename.concat dir f) @@ fun ic ->
      let rec loop acc =
        match input_line ic with
        | _ -> loop (acc + 1)
        | exception End_of_file -> acc
      in
      loop acc)
    0 (Sys.readdir dir)
