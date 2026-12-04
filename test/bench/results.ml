(* A run's results: a JSON file (see README.md for its schema) and a summary
   table. MB/s is the spec's score: the scoring size in MB (10^6 bytes) divided
   by the median time. ns/op is the median divided by the operations per
   iteration. *)

open Loop

(* [load] is the 1-minute load average of the machine before and after the task,
   where Linux provides it: other load on the machine shows there. *)
type result = {
  task : task;
  samples : sample list;
  load : float option * float option;
}

let median_s r = median r.samples /. 1e9
let ns_per_op r = median r.samples /. float_of_int r.task.ops

let mb_s r =
  Option.map
    (fun bytes -> float_of_int bytes /. 1e6 /. median_s r)
    r.task.scoring_bytes

(* Composites whose member tasks all ran, per side: the average of their MB/s,
   as the spec defines BSONBench and SingleBench. *)
let composite_members = [ ("BSONBench", 6); ("SingleBench", 3) ]

let composites results =
  List.concat_map
    (fun side ->
      List.filter_map
        (fun (name, members) ->
          let scores =
            List.filter_map
              (fun r ->
                if r.task.side = side && r.task.composite = Some name then
                  mb_s r
                else None)
              results
          in
          if List.length scores = members then
            Some
              ( name,
                side,
                List.fold_left ( +. ) 0. scores /. float_of_int members )
          else None)
        composite_members)
    [ OCaml; C ]

let integer f = `Intlit (Printf.sprintf "%.0f" f)

let sample_json s =
  let malloc =
    match s.malloc with
    | Some m ->
        [
          ("malloc_calls", integer m.calls);
          ("malloc_bytes", integer m.bytes);
          ("free_calls", integer m.frees);
          ("live_bytes", integer m.live_bytes);
        ]
    | None -> []
  in
  `Assoc
    ([
       ("ns", integer s.ns);
       ("minor_words", integer s.minor_words);
       ("promoted_words", integer s.promoted_words);
       ("major_words", integer s.major_words);
       ("minor_collections", `Int s.minor_collections);
       ("major_collections", `Int s.major_collections);
     ]
    @ malloc)

let option f = function Some x -> f x | None -> `Null

let result_json r =
  let sorted = sorted_ns r.samples in
  `Assoc
    [
      ("name", `String r.task.name);
      ("side", `String (side_name r.task.side));
      ("group", `String r.task.group);
      ("composite", option (fun c -> `String c) r.task.composite);
      ("scoring_bytes", option (fun b -> `Int b) r.task.scoring_bytes);
      ("actual_bytes", `Int r.task.actual_bytes);
      ("ops_per_iteration", `Int r.task.ops);
      ("iterations", `List (List.map sample_json r.samples));
      ( "percentiles_ns",
        `Assoc
          (List.map
             (fun p -> (string_of_int p, integer (percentile sorted p)))
             percentiles) );
      ("median_mb_s", option (fun x -> `Float x) (mb_s r));
      ("ns_per_op", `Float (ns_per_op r));
      ( "load_average_1min",
        let before, after = r.load in
        `List
          [
            option (fun x -> `Float x) before; option (fun x -> `Float x) after;
          ] );
    ]

let json ~kind ~provenance ~skipped ~failed results =
  `Assoc
    [
      ("schema", `Int 1);
      ("kind", `String kind);
      ("provenance", provenance);
      ("skipped", `List (List.map (fun s -> `String s) skipped));
      ("failed", `List (List.map (fun s -> `String s) failed));
      ( "composites",
        `List
          (List.map
             (fun (name, side, score) ->
               `Assoc
                 [
                   ("name", `String name);
                   ("side", `String (side_name side));
                   ("mb_s", `Float score);
                 ])
             (composites results)) );
      ("tasks", `List (List.map result_json results));
    ]

let write path j =
  Out_channel.with_open_bin path (fun oc ->
      Yojson.Safe.pretty_to_channel oc j;
      output_char oc '\n')

(* A counter per operation: its mean over all iterations, divided by the
   operations per iteration. *)
let per_op r f =
  let total = List.fold_left (fun acc s -> acc +. f s) 0. r.samples in
  total /. float_of_int (List.length r.samples) /. float_of_int r.task.ops

let summary results =
  Printf.printf "\n%-34s %5s %10s %12s %10s %13s %10s %10s %11s %10s\n" "task"
    "iter" "MB/s" "ns/op" "minor w/op" "promoted w/op" "major w/op" "malloc/op"
    "malloc B/op" "live B/op";
  List.iter
    (fun r ->
      let malloc f =
        match (List.hd r.samples).malloc with
        | None -> "-"
        | Some _ ->
            Printf.sprintf "%.2f"
              (per_op r (fun s ->
                   match s.malloc with Some m -> f m | None -> 0.))
      in
      Printf.printf
        "%-34s %5d %10s %12.1f %10.2f %13.2f %10.2f %10s %11s %10s\n"
        (id r.task) (List.length r.samples)
        (match mb_s r with Some x -> Printf.sprintf "%.2f" x | None -> "-")
        (ns_per_op r)
        (per_op r (fun s -> s.minor_words))
        (per_op r (fun s -> s.promoted_words))
        (per_op r (fun s -> s.major_words))
        (malloc (fun m -> m.calls))
        (malloc (fun m -> m.bytes))
        (malloc (fun m -> m.live_bytes)))
    results;
  List.iter
    (fun (name, side, score) ->
      Printf.printf "%-34s %5s %10.2f\n" (side_name side ^ "/" ^ name) "" score)
    (composites results);
  flush stdout
