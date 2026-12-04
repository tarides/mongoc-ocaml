(* The measurement method of the DriverBench spec
   (source/benchmarking/benchmarking.md): each iteration runs an untimed "before
   task" phase, a timed "do task" phase and an untimed "after task" phase. *)

type phases = {
  before : unit -> unit;  (** Untimed, before each iteration. *)
  run : unit -> unit;  (** Timed: the "do task" phase. *)
  after : unit -> unit;  (** Untimed, after each iteration: checks counts. *)
}

let nothing () = ()
let timed run = { before = nothing; run; after = nothing }

type side = OCaml | C

let side_name = function OCaml -> "ocaml" | C -> "c"

type task = {
  side : side;
  name : string;
  group : string;
      (** bson, single, multi, parallel (sequential variants), ownership, micro.
      *)
  composite : string option;  (** BSONBench or SingleBench. *)
  scoring_bytes : int option;
      (** The spec's dataset size for the task, scaled to [ops]: MB/s is
          computed from it. *)
  actual_bytes : int;  (** The size of the documents actually used. *)
  ops : int;  (** Operations per iteration: ns/op is computed from it. *)
  server : bool;
  prepare : unit -> phases * (unit -> unit);
      (** The set-up phase. It returns the iteration phases and the teardown. *)
}

let task side ~group ~name ?composite ?scoring ~actual ~ops ?(server = false)
    prepare =
  {
    side;
    name;
    group;
    composite;
    scoring_bytes = scoring;
    actual_bytes = actual;
    ops;
    server;
    prepare;
  }

let id t = side_name t.side ^ "/" ^ t.name

(* The counters of malloc_count.c over a timed phase. [live_bytes] is the change
   in allocated minus freed bytes: positive for a leak. *)
type malloc = {
  calls : float;
  bytes : float;
  frees : float;
  live_bytes : float;
}

(* One iteration. The GC counters are deltas over the timed phase. *)
type sample = {
  ns : float;
  minor_words : float;
  promoted_words : float;
  major_words : float;
  minor_collections : int;
  major_collections : int;
  malloc : malloc option;  (** [None] without the shim. *)
}

(* [Spec]: at least one minute of timed phases, then up to 100 iterations or 5
   minutes, whichever comes first. *)
type policy = Spec | Fixed of int

let minute = 60e9

let continue policy ~iterations ~elapsed =
  match policy with
  | Fixed n -> iterations < n
  | Spec -> elapsed < minute || (iterations < 100 && elapsed < 5. *. minute)

let shim = lazy (Stubs.malloc_init ())

(* Word counts come from Gc.counters: on OCaml 5, Gc.quick_stat only adds a
   domain's minor and major words at its next collection or major slice.
   Gc.counters reads the counters before it allocates its result: the first
   reading's result, [counters_overhead] words, falls inside the delta and is
   subtracted. Collections come from Gc.quick_stat, which counts them
   exactly. *)
let counters_overhead =
  lazy
    (let a, _, _ = Gc.counters () in
     let b, _, _ = Gc.counters () in
     b -. a)

(* The clock and malloc readings are stored in float arrays, so that they
   allocate nothing. *)
(* [full_gc], for the --alloc pass, runs Gc.full_major before the timed phase
   and at its end, inside it: live bytes then count only what survives a full
   collection, such as a leak. The words are read before that closing
   collection, which would otherwise promote the harness's own minor-heap
   values and count them as the task's promoted and major words. Without
   [full_gc], the clock is read first, as in the recorded runs, so that
   Gc.counters stays out of the timed phase. *)
let measure ?(full_gc = false) policy phases =
  let shim = Lazy.force shim and overhead = Lazy.force counters_overhead in
  let m0 = Float.Array.make 4 0. and m1 = Float.Array.make 4 0. in
  let t = Float.Array.make 2 0. in
  let samples = ref [] in
  let iterations = ref 0 and elapsed = ref 0. in
  while continue policy ~iterations:!iterations ~elapsed:!elapsed do
    phases.before ();
    if full_gc then Gc.full_major ();
    let q0 = Gc.quick_stat () in
    Stubs.malloc_read m0;
    let minor0, promoted0, major0 = Gc.counters () in
    Float.Array.unsafe_set t 0 (Stubs.now ());
    phases.run ();
    let minor1, promoted1, major1 =
      if full_gc then (
        let counters = Gc.counters () in
        Gc.full_major ();
        Float.Array.unsafe_set t 1 (Stubs.now ());
        counters)
      else (
        Float.Array.unsafe_set t 1 (Stubs.now ());
        Gc.counters ())
    in
    Stubs.malloc_read m1;
    let q1 = Gc.quick_stat () in
    phases.after ();
    let ns = Float.Array.get t 1 -. Float.Array.get t 0 in
    let delta a i = Float.Array.get m1 i -. Float.Array.get a i in
    samples :=
      {
        ns;
        minor_words = minor1 -. minor0 -. overhead;
        promoted_words = promoted1 -. promoted0;
        major_words = major1 -. major0;
        minor_collections = q1.minor_collections - q0.minor_collections;
        major_collections = q1.major_collections - q0.major_collections;
        malloc =
          (if shim then
             Some
               {
                 calls = delta m0 0;
                 bytes = delta m0 1;
                 frees = delta m0 2;
                 live_bytes = delta m0 3;
               }
           else None);
      }
      :: !samples;
    incr iterations;
    elapsed := !elapsed +. ns
  done;
  List.rev !samples

let percentiles = [ 10; 25; 50; 75; 90; 95; 98; 99 ]

(* Nearest rank, as the spec defines it: i = int(N * p / 100) - 1, with 0 for
   the N < 100 / p cases where i would be -1. *)
let percentile sorted p =
  let n = Array.length sorted in
  sorted.(max 0 ((n * p / 100) - 1))

let sorted_ns samples =
  let a = Array.of_list (List.map (fun s -> s.ns) samples) in
  Array.sort Float.compare a;
  a

let median samples = percentile (sorted_ns samples) 50
