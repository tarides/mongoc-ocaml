(* What a result depends on, recorded with it: the machine (from Linux /proc and
   /sys), the build, the libraries, the server, the data and the binding's
   commit. "unknown" where a value cannot be read. Never the host name, the user
   name or an absolute path. *)

let unknown = `String "unknown"
let command = Datasets.command
let trim_opt = Option.map String.trim

let read_file path =
  try Some (String.trim (In_channel.with_open_bin path In_channel.input_all))
  with Sys_error _ -> None

let string = function Some s when s <> "" -> `String s | _ -> unknown

(* The value of "key: value" lines of a /proc file. *)
let field path key =
  match read_file path with
  | None -> None
  | Some text ->
      String.split_on_char '\n' text
      |> List.find_map (fun line ->
             match String.index_opt line ':' with
             | Some i when String.trim (String.sub line 0 i) = key ->
                 Some
                   (String.trim
                      (String.sub line (i + 1) (String.length line - i - 1)))
             | _ -> None)

(* "0-3,8" -> [0; 1; 2; 3; 8] *)
let cpu_list s =
  String.split_on_char ',' s
  |> List.concat_map (fun range ->
         match String.split_on_char '-' (String.trim range) with
         | [ a ] -> [ int_of_string a ]
         | [ a; b ] ->
             List.init
               (int_of_string b - int_of_string a + 1)
               (( + ) (int_of_string a))
         | _ -> [])

let cpu_model () =
  match field "/proc/cpuinfo" "model name" with
  | Some m -> `String m
  | None ->
      string (trim_opt (command "sysctl" [ "-n"; "machdep.cpu.brand_string" ]))

let sys = "/sys/devices/system/cpu"

let governors allowed =
  match allowed with
  | None -> unknown
  | Some list -> (
      let values =
        List.filter_map
          (fun cpu ->
            read_file
              (Printf.sprintf "%s/cpu%d/cpufreq/scaling_governor" sys cpu))
          (try cpu_list list with Failure _ -> [])
        |> List.sort_uniq compare
      in
      match values with
      | [] -> unknown
      | values -> `List (List.map (fun v -> `String v) values))

(* intel_pstate's no_turbo is 1 when turbo is off; cpufreq's boost is 1 when it
   is on. *)
let turbo () =
  match read_file (sys ^ "/intel_pstate/no_turbo") with
  | Some "0" -> `String "enabled (intel_pstate/no_turbo = 0)"
  | Some "1" -> `String "disabled (intel_pstate/no_turbo = 1)"
  | _ -> (
      match read_file (sys ^ "/cpufreq/boost") with
      | Some "1" -> `String "enabled (cpufreq/boost = 1)"
      | Some "0" -> `String "disabled (cpufreq/boost = 0)"
      | _ -> unknown)

(* The 1-minute load average, from /proc/loadavg. *)
let load_average () =
  match read_file "/proc/loadavg" with
  | Some s -> (
      match String.split_on_char ' ' s with
      | x :: _ -> float_of_string_opt x
      | [] -> None)
  | None -> None

let machine () =
  let allowed = field "/proc/self/status" "Cpus_allowed_list" in
  `Assoc
    [
      ("cpu_model", cpu_model ());
      ("cpus_allowed", string allowed);
      ("scaling_governor", governors allowed);
      ("turbo", turbo ());
      ("smt_active", string (read_file (sys ^ "/smt/active")));
      ( "kernel",
        match read_file "/proc/sys/kernel/osrelease" with
        | Some k -> `String ("Linux " ^ k)
        | None -> string (trim_opt (command "uname" [ "-sr" ])) );
    ]

let ocaml () =
  `Assoc
    [
      ("version", `String Sys.ocaml_version);
      ("flambda", `String Build_info.flambda);
      ("architecture", `String Build_info.architecture);
      ("system", `String Build_info.system);
      ("with_frame_pointers", `String Build_info.with_frame_pointers);
      ("ocamlopt_cflags", `String Build_info.ocamlopt_cflags);
      ("dune_profile", `String Build_info.profile);
      ( "OCAMLRUNPARAM",
        match Sys.getenv_opt "OCAMLRUNPARAM" with
        | Some v -> `String v
        | None -> `String "unset" );
      ("ctypes", `String Build_info.ctypes_version);
    ]

let build_options () =
  `Assoc
    (String.split_on_char '\n' (Stubs.build_options ())
    |> List.filter_map (fun line ->
           match String.split_on_char '=' line with
           | [ k; v ] -> Some (k, `Int (int_of_string v))
           | _ -> None))

let libraries () =
  let pkg_config m =
    string (trim_opt (command "pkg-config" [ "--modversion"; m ]))
  in
  `Assoc
    [
      ("libmongoc", `String (Mongoc.get_version ()));
      ("libbson", `String (Bson.get_version ()));
      ("pkg_config_mongoc2", pkg_config "mongoc2");
      ("pkg_config_bson2", pkg_config "bson2");
      ("build_options", build_options ());
    ]

let server = function
  | None -> `String "none"
  | Some (s : Env.server) -> (
      match Yojson.Safe.from_string (Stubs.server_info s.helper) with
      | `Assoc fields -> `Assoc (fields @ [ ("write_concern", `String "w:1") ])
      | _ -> unknown)

(* The repository's root, used to run git; it is not recorded. *)
let git args =
  match trim_opt (command "git" [ "rev-parse"; "--show-toplevel" ]) with
  | None -> None
  | Some top -> trim_opt (command "git" ("-C" :: top :: args))

(* " 4597fe9... test/specifications (...)": the first character is "-" when the
   submodule is not checked out, "+" when it differs from the commit recorded in
   HEAD, and a space otherwise, which [git] trims away. *)
let submodule () =
  match git [ "submodule"; "status"; "test/specifications" ] with
  | Some line when String.length line >= 41 ->
      let state, start =
        match line.[0] with
        | '+' -> ("differs from HEAD", 1)
        | '-' -> ("not checked out", 1)
        | 'U' -> ("merge conflicts", 1)
        | _ -> ("as recorded in HEAD", 0)
      in
      `Assoc
        [
          ("commit", `String (String.sub line start 40));
          ("state", `String state);
        ]
  | _ -> unknown

let data (d : Datasets.t) =
  `Assoc
    [
      ("bson_dataset", `String "extended_bson.tgz (current)");
      ( "tarballs_sha256",
        `Assoc (List.map (fun (f, h) -> (f, `String h)) d.tarballs) );
      ("specifications", submodule ());
      ("tweet", `String "synthetic (test/bench/synthetic.ml)");
      ("ldjson", `String "synthetic (test/bench/synthetic.ml)");
    ]

(* The tree of lib/ survives a reworded commit, so it identifies the binding's
   code across rebases. *)
let binding () =
  let dirty paths =
    match
      git ("status" :: "--porcelain" :: "--untracked-files=no" :: paths)
    with
    | Some "" -> `Bool false
    | Some _ -> `Bool true
    | None -> unknown
  in
  `Assoc
    [
      ("commit", string (git [ "rev-parse"; "HEAD" ]));
      ("dirty", dirty []);
      ("lib_tree", string (git [ "rev-parse"; "HEAD:lib" ]));
      ("lib_dirty", dirty [ "--"; "lib" ]);
    ]

let date () =
  let t = Unix.gmtime (Unix.time ()) in
  Printf.sprintf "%04d-%02d-%02dT%02d:%02d:%02dZ" (t.tm_year + 1900)
    (t.tm_mon + 1) t.tm_mday t.tm_hour t.tm_min t.tm_sec

let collect ~data:d ~server:s ~shim =
  `Assoc
    [
      ("date", `String (date ()));
      ("machine", machine ());
      ("ocaml", ocaml ());
      ("libraries", libraries ());
      ("server", server s);
      ("data", data d);
      ("binding", binding ());
      ("malloc_shim", `Bool shim);
    ]
