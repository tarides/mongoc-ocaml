(* The DriverBench datasets, read at run time from the tarballs of the pinned
   test/specifications submodule (source/benchmarking/data), so that building
   the harness never needs the submodule. Nothing is extracted to disk. *)

type t = {
  flat : string;  (** extended_bson/flat_bson.json (current dataset). *)
  deep : string;
  full : string;
  small : string;  (** single_and_multi_document/small_doc.json. *)
  large : string;
  tweet : string;  (** The synthetic TWEET. *)
  ldjson_line : string;  (** The synthetic LDJSON line, without its newline. *)
  tarballs : (string * string) list;  (** File name and SHA-256. *)
}

let tarballs =
  [
    "extended_bson.tgz";
    "single_and_multi_document.tgz";
    "parallel.tgz";
    "extended_bson_legacy.tgz";
  ]

let directory () = Mongoc_test.Spec.directory "benchmarking/data"

(* The standard output of a command, or [None] if it cannot run or fails. *)
let command prog args =
  match Unix.open_process_args_in prog (Array.of_list (prog :: args)) with
  | exception Unix.Unix_error _ -> None
  | ic -> (
      let out = try Some (In_channel.input_all ic) with Sys_error _ -> None in
      match (Unix.close_process_in ic, out) with
      | Unix.WEXITED 0, Some out -> Some out
      | _ -> None)

let member tarball path =
  match
    command "tar" [ "-xzOf"; Filename.concat (directory ()) tarball; path ]
  with
  | Some s when s <> "" -> s
  | _ -> failwith (Printf.sprintf "cannot read %s from %s" path tarball)

let first_word s =
  match String.split_on_char ' ' (String.trim s) with
  | w :: _ when w <> "" -> Some w
  | _ -> None

(* sha256sum on Linux, shasum on macOS. *)
let sha256 file =
  let first = function Some s -> first_word s | None -> None in
  match first (command "sha256sum" [ file ]) with
  | Some h -> h
  | None -> (
      match first (command "shasum" [ "-a"; "256"; file ]) with
      | Some h -> h
      | None -> "unknown")

let first_line s =
  match String.index_opt s '\n' with Some i -> String.sub s 0 i | None -> s

let tweet_source () =
  member "single_and_multi_document.tgz" "single_and_multi_document/tweet.json"

let ldjson_source () =
  first_line (member "parallel.tgz" "parallel/ldjson_multi/ldjson000.txt")

let synthetic_tweet () = Synthetic.replace ~what:"TWEET" (tweet_source ())

let synthetic_ldjson_line () =
  Synthetic.replace ~what:"LDJSON line" (ldjson_source ())

let load () =
  let bson name = member "extended_bson.tgz" ("extended_bson/" ^ name) in
  let single name =
    member "single_and_multi_document.tgz" ("single_and_multi_document/" ^ name)
  in
  {
    flat = bson "flat_bson.json";
    deep = bson "deep_bson.json";
    full = bson "full_bson.json";
    small = single "small_doc.json";
    large = single "large_doc.json";
    tweet = synthetic_tweet ();
    ldjson_line = synthetic_ldjson_line ();
    tarballs =
      List.map
        (fun f -> (f, sha256 (Filename.concat (directory ()) f)))
        tarballs;
  }

(* No data: what --list builds its tasks with, since it runs none of them. *)
let empty =
  {
    flat = "";
    deep = "";
    full = "";
    small = "";
    large = "";
    tweet = "";
    ldjson_line = "";
    tarballs = [];
  }
