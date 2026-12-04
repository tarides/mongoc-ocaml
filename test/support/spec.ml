(* The spec files of the test/specifications submodule, and the cases where
   libmongoc or libbson deviate from them. *)

(* From the root, where dune exec and the benchmark commands run, the submodule
   itself; otherwise, from the directories of test/spec, test/server and
   test/bench, where their rules run, ../specifications. *)
let source =
  if Sys.file_exists "test/specifications" then "test/specifications/source"
  else "../specifications/source"

let directory path =
  let d = Filename.concat source path in
  if Sys.file_exists d && Sys.is_directory d then d
  else (
    prerr_endline
      "test/specifications is empty: run git submodule update --init";
    exit 1)

let json_file path file = Json.read (Filename.concat (directory path) file)

let json_files path =
  let d = directory path in
  Sys.readdir d |> Array.to_list
  |> List.filter (fun f -> Filename.check_suffix f ".json")
  |> List.sort compare
  |> List.map (fun f -> (f, Json.read (Filename.concat d f)))

type exception_ = { file : string; description : string; reason : string }

let used = ref []

let reason table ~file ~description =
  List.find_map
    (fun e ->
      if e.file = file && e.description = description then (
        used := e :: !used;
        Some e.reason)
      else None)
    table

(* After a submodule update, an entry may name a case that no longer exists. *)
let unused table = List.filter (fun e -> not (List.mem e !used)) table

(* A skipped case. Alcotest truncates long names, so the reasons are printed in
   full before the run. *)
let skipped = ref []

let case ~file ?skip description f =
  match skip with
  | None -> Alcotest.test_case description `Quick f
  | Some reason ->
      skipped := (file, description, reason) :: !skipped;
      Alcotest.test_case description `Quick (fun () -> Alcotest.skip ())

let excepted table ~file ~description f =
  case ~file ?skip:(reason table ~file ~description) description f

let print_skips () =
  List.iter
    (fun (file, description, reason) ->
      Printf.printf "skipped %s: %s: %s\n" file description reason)
    (List.rev !skipped)

(* The cases where libmongoc 2.2.2, 2.5.10 or 2.6.0 deviate from the spec files
   at the pinned commit. The reasons follow libmongoc's own runners at 2.2.2
   (test-mongoc-connection-uri.c, test-bson-corpus.c) and the CDRIVER
   tickets. *)

let dotted = "libmongoc rejects database names with a dot"

let cdriver_3167 =
  "libmongoc rejects a value the spec makes a warning (CDRIVER-3167)"

let cdriver_4128 =
  "libmongoc accepts only true and false for CANONICALIZE_HOST_NAME \
   (CDRIVER-4128)"

let cdriver_5580 =
  "libmongoc splits TOKEN_RESOURCE at a percent-encoded comma (CDRIVER-5580)"

let cdriver_4187 = "libmongoc does not support proxies (CDRIVER-4187)"

let cdriver_1879 =
  "libbson cannot make Code with an embedded NUL (CDRIVER-1879)"

let cdriver_3500 = "libbson prints this double differently (CDRIVER-3500)"

let before version =
  ( Mongoc.get_major_version (),
    Mongoc.get_minor_version (),
    Mongoc.get_micro_version () )
  < version

let uri_exceptions =
  (if before (2, 6, 0) then
     [
       {
         file = "srv-options.json";
         description = "Non-SRV URI with srvAllowedHostsSuffix";
         reason =
           "libmongoc before 2.6.0 does not know srvAllowedHostsSuffix \
            (CDRIVER-6542)";
       };
     ]
   else [])
  @ [
      {
        file = "auth-options.json";
        description = "Valid auth options are parsed correctly (GSSAPI)";
        reason = cdriver_4128;
      };
      {
        file = "compression-options.json";
        description = "Non-numeric zlibCompressionLevel causes a warning";
        reason = cdriver_3167;
      };
      {
        file = "compression-options.json";
        description = "Too low zlibCompressionLevel causes a warning";
        reason = cdriver_3167;
      };
      {
        file = "compression-options.json";
        description = "Too high zlibCompressionLevel causes a warning";
        reason = cdriver_3167;
      };
      {
        file = "concern-options.json";
        description = "Non-numeric wTimeoutMS causes a warning";
        reason = cdriver_3167;
      };
      {
        file = "concern-options.json";
        description = "Too low wTimeoutMS causes a warning";
        reason = cdriver_3167;
      };
      {
        file = "concern-options.json";
        description = "Invalid journal causes a warning";
        reason = cdriver_3167;
      };
      {
        file = "connection-options.json";
        description = "Non-numeric connectTimeoutMS causes a warning";
        reason = cdriver_3167;
      };
      {
        file = "connection-options.json";
        description = "Non-numeric heartbeatFrequencyMS causes a warning";
        reason = cdriver_3167;
      };
      {
        file = "connection-options.json";
        description = "Too low heartbeatFrequencyMS causes a warning";
        reason = cdriver_3167;
      };
      {
        file = "connection-options.json";
        description = "Non-numeric localThresholdMS causes a warning";
        reason = cdriver_3167;
      };
      {
        file = "connection-options.json";
        description = "Invalid retryWrites causes a warning";
        reason = cdriver_3167;
      };
      {
        file = "connection-options.json";
        description = "Non-numeric serverSelectionTimeoutMS causes a warning";
        reason = cdriver_3167;
      };
      {
        file = "connection-options.json";
        description = "Non-numeric socketTimeoutMS causes a warning";
        reason = cdriver_3167;
      };
      {
        file = "connection-options.json";
        description = "Invalid directConnection value";
        reason = cdriver_3167;
      };
      {
        file = "proxy-options.json";
        description = "proxyPort without proxyHost";
        reason = cdriver_4187;
      };
      {
        file = "proxy-options.json";
        description = "proxyUsername without proxyHost";
        reason = cdriver_4187;
      };
      {
        file = "proxy-options.json";
        description = "proxyPassword without proxyHost";
        reason = cdriver_4187;
      };
      {
        file = "proxy-options.json";
        description = "all other proxy options without proxyHost";
        reason = cdriver_4187;
      };
      {
        file = "proxy-options.json";
        description = "proxyUsername without proxyPassword";
        reason = cdriver_4187;
      };
      {
        file = "proxy-options.json";
        description = "proxyPassword without proxyUsername";
        reason = cdriver_4187;
      };
      {
        file = "proxy-options.json";
        description = "multiple proxyHost parameters";
        reason = cdriver_4187;
      };
      {
        file = "proxy-options.json";
        description = "multiple proxyPort parameters";
        reason = cdriver_4187;
      };
      {
        file = "proxy-options.json";
        description = "multiple proxyUsername parameters";
        reason = cdriver_4187;
      };
      {
        file = "proxy-options.json";
        description = "multiple proxyPassword parameters";
        reason = cdriver_4187;
      };
      {
        file = "read-preference-options.json";
        description = "Invalid readPreferenceTags causes a warning";
        reason = cdriver_3167;
      };
      {
        file = "read-preference-options.json";
        description = "Non-numeric maxStalenessSeconds causes a warning";
        reason = cdriver_3167;
      };
      {
        file = "sdam-options.json";
        description = "invalid serverMonitoringMode";
        reason = cdriver_3167;
      };
      {
        file = "single-threaded-options.json";
        description = "Invalid serverSelectionTryOnce causes a warning";
        reason = cdriver_3167;
      };
      {
        file = "srv-options.json";
        description = "SRV URI with negative integer for srvMaxHosts";
        reason = cdriver_3167;
      };
      {
        file = "srv-options.json";
        description = "SRV URI with invalid type for srvMaxHosts";
        reason = cdriver_3167;
      };
      {
        file = "tls-options.json";
        description = "Invalid tlsAllowInvalidCertificates causes a warning";
        reason = cdriver_3167;
      };
      {
        file = "tls-options.json";
        description = "Invalid tlsAllowInvalidHostnames causes a warning";
        reason = cdriver_3167;
      };
      {
        file = "tls-options.json";
        description = "Invalid tlsInsecure causes a warning";
        reason = cdriver_3167;
      };
      {
        file = "valid-auth.json";
        description = "Escaped username (GSSAPI)";
        reason = cdriver_4128;
      };
      {
        file = "valid-db-with-dotted-name.json";
        description =
          "Multiple Unix domain sockets and auth DB resembling a socket \
           (relative path)";
        reason = dotted;
      };
      {
        file = "valid-db-with-dotted-name.json";
        description =
          "Multiple Unix domain sockets with auth DB resembling a path \
           (relative path)";
        reason = dotted;
      };
      {
        file = "valid-db-with-dotted-name.json";
        description =
          "Multiple Unix domain sockets and auth DB resembling a socket \
           (absolute path)";
        reason = dotted;
      };
      {
        file = "valid-db-with-dotted-name.json";
        description =
          "Multiple Unix domain sockets with auth DB resembling a path \
           (absolute path)";
        reason = dotted;
      };
      {
        file = "valid-warnings.json";
        description = "Comma in a key value pair causes a warning";
        reason = cdriver_5580;
      };
    ]

let corpus_exceptions =
  [
    {
      file = "code.json";
      description = "Embedded nulls";
      reason = cdriver_1879;
    };
    {
      file = "code_w_scope.json";
      description = "Unicode and embedded null in code string, empty scope";
      reason = cdriver_1879;
    };
    {
      file = "double.json";
      description = "1.2345678921232E+18";
      reason = cdriver_3500;
    };
    {
      file = "double.json";
      description = "-1.2345678921232E+18";
      reason = cdriver_3500;
    };
  ]

let leaking =
  [
    "credential present with no at-sign to delimit it from the host \
     information: noat-bare-1";
    "credential present with no at-sign to delimit it from the host \
     information: noat-bare-2";
    "credential present with no at-sign to delimit it from the host \
     information: noat-bare-pctenc";
    "credential present with no at-sign to delimit it from the host \
     information: noat-ipv6";
    "credential present with no at-sign to delimit it from the host \
     information: noat-seedlist-first";
    "credential present with no at-sign to delimit it from the host \
     information: noat-seedlist-first-withdb";
    "credential present with no at-sign to delimit it from the host \
     information: noat-seedlist-later";
    "credential present with no at-sign to delimit it from the host \
     information: noat-seedlist-later-withdb";
    "credential present with no at-sign to delimit it from the host \
     information: noat-srv-withdb";
    "credential present with no at-sign to delimit it from the host \
     information: noat-srv-withdb-pctenc";
    "credential present with no at-sign to delimit it from the host \
     information: noat-withdb";
    "credential present with no at-sign to delimit it from the host \
     information: noat-withdb-pctenc";
    "credential present with no at-sign to delimit it from the host \
     information: noat-withdb-withopts";
    "unencoded at-sign in the password: pw-at-after-1";
    "unencoded at-sign in the password: pw-at-after-badport";
    "unencoded at-sign in the password: pw-at-after-badport-pctenc";
    "unencoded at-sign in the password: pw-at-after-pctenc-2";
    "credential merged into an option key by a missing equals sign: \
     optkey-merged";
    "credential as the argument of a known integer option, where it fails \
     integer conversion: optarg-known-integer-unparsable";
    "credential as the argument of authMechanism, naming no mechanism the \
     driver knows: optarg-unknown-mechanism";
  ]

(* These error messages hold the credential before libmongoc 2.5.9
   (CDRIVER-6441). Later versions run them. *)
let credential_exceptions =
  if before (2, 5, 9) then
    List.map
      (fun description ->
        {
          file = "credential-disclosure.json";
          description;
          reason = "disclosed before libmongoc 2.5.9 (CDRIVER-6441)";
        })
      leaking
  else []
