(* Server-free tests of the binding. *)

open Mongoc_test

(* The ctypes declaration of [bson_error_t] against the libbson headers used at
   build time. In libbson 2.x the struct is [domain], [code], [char
   message[503]] and a [uint8_t reserved] byte holding an internal error
   category. The declared [message] field must not cover [reserved]. This uses
   the internal [bson] library, which exposes the declaration. *)
let bson_error =
  let declared_length = Ctypes.(sizeof (field_type Bson.Error.message_field)) in
  let message_offset = Ctypes.offsetof Bson.Error.message_field in
  let struct_size = Ctypes.sizeof Bson.Error.t in
  [
    Alcotest.test_case "declared message length = BSON_ERROR_BUFFER_SIZE" `Quick
      (fun () ->
        Alcotest.(check int) "length" Bson.Error.buffer_size declared_length);
    Alcotest.test_case
      "declared message field ends before the last byte of bson_error_t" `Quick
      (fun () ->
        if message_offset + declared_length > struct_size - 1 then
          Alcotest.failf
            "offsetof(message) %d + declared length %d > sizeof(bson_error_t) \
             %d - 1"
            message_offset declared_length struct_size);
    Alcotest.test_case "message holds no NUL and no category byte" `Quick
      (fun () ->
        match Bson.new_from_json "{" with
        | Ok b ->
            Bson.destroy b;
            Alcotest.fail "Bson.new_from_json \"{\" is Ok"
        | Error e ->
            let message = Bson.Error.message e in
            if
              message = ""
              || String.contains message '\000'
              || String.contains message '\001'
            then Alcotest.failf "message is %S" message);
  ]

(* Not ["[1]"]: libbson reads a top-level array as the document [{"0": 1}]. *)
let invalid_json =
  List.map
    (fun json ->
      Alcotest.test_case (Printf.sprintf "new_from_json %S is Error" json)
        `Quick (fun () ->
          match Mongoc.Bson.new_from_json json with
          | Ok b ->
              Mongoc.Bson.destroy b;
              Alcotest.failf "Bson.new_from_json %S is Ok" json
          | Error _ -> ()))
    [ "{"; ""; "1"; {|{"a": "abc|} ]

(* The functions copy libbson's string into the OCaml heap, then free it with
   bson_free. This test checks the results: the first is checked after the
   second call, which may reuse the freed buffer, so it must not have changed.
   It cannot see a leak; the benchmarks' allocation pass (test/bench, --alloc)
   fails if the strings leak again. *)
let as_extended_json =
  let json = {|{"a": 1, "b": "x", "c": 2.5, "d": [true, null]}|} in
  let check name f expected =
    Alcotest.test_case name `Quick (fun () ->
        Handles.with_document json @@ fun d ->
        let first = f d in
        let second = f d in
        Alcotest.(check string) "first call" expected first;
        Alcotest.(check string) "second call" expected second)
  in
  [
    check "canonical" Mongoc.Bson.as_canonical_extended_json
      {|{ "a" : { "$numberInt" : "1" }, "b" : "x", "c" : { "$numberDouble" : "2.5" }, "d" : [ true, null ] }|};
    check "relaxed" Mongoc.Bson.as_relaxed_extended_json
      {|{ "a" : 1, "b" : "x", "c" : 2.5, "d" : [ true, null ] }|};
  ]

(* The copy outlives its original. The address check uses the internal [bson]
   library, where [Bson.t] is a ctypes pointer. *)
let copy =
  let json = {|{"a": 1, "b": {"c": "x"}}|} in
  [
    Alcotest.test_case "copy outlives destroy of the original" `Quick (fun () ->
        let original =
          Handles.ok "Bson.new_from_json" (Mongoc.Bson.new_from_json json)
        in
        let expected = Mongoc.Bson.as_canonical_extended_json original in
        let copy = Mongoc.Bson.copy original in
        Mongoc.Bson.destroy original;
        Fun.protect ~finally:(fun () -> Mongoc.Bson.destroy copy) @@ fun () ->
        Alcotest.(check string)
          "canonical JSON" expected
          (Mongoc.Bson.as_canonical_extended_json copy));
    Alcotest.test_case "copy is a new bson_t" `Quick (fun () ->
        match Bson.new_from_json json with
        | Error e ->
            Alcotest.failf "Bson.new_from_json: %s" (Bson.Error.message e)
        | Ok original ->
            let copy = Bson.copy original in
            let address p = Ctypes.(raw_address_of_ptr (to_voidp p)) in
            let distinct = address copy <> address original in
            Bson.destroy copy;
            Bson.destroy original;
            if not distinct then Alcotest.fail "copy has the original's address");
  ]

let version =
  let dotted =
    Printf.sprintf "%d.%d.%d"
      (Mongoc.get_major_version ())
      (Mongoc.get_minor_version ())
      (Mongoc.get_micro_version ())
  in
  [
    Alcotest.test_case "get_version = major.minor.micro" `Quick (fun () ->
        Alcotest.(check string) "version" dotted (Mongoc.get_version ()));
    Alcotest.test_case "get_version = pkg-config --modversion mongoc2" `Quick
      (fun () ->
        let pkg_config =
          In_channel.with_open_text "pkg_config_version" In_channel.input_all
          |> String.trim
        in
        Alcotest.(check string) "version" pkg_config (Mongoc.get_version ()));
    Alcotest.test_case "major version = 2" `Quick (fun () ->
        Alcotest.(check int) "major" 2 (Mongoc.get_major_version ()));
  ]

(* Port 1 on the loopback address: no DNS lookup, and nothing listens there,
   also inside opam's sandbox, which has no network. *)
let unreachable =
  [
    Alcotest.test_case "get_database_names on an unreachable server is Error"
      `Quick (fun () ->
        Handles.with_uri "mongodb://127.0.0.1:1/?serverSelectionTimeoutMS=200"
        @@ fun uri ->
        let client =
          Handles.ok "Client.new_from_uri_with_error"
            (Mongoc.Client.new_from_uri_with_error uri)
        in
        Fun.protect ~finally:(fun () -> Mongoc.Client.destroy client)
        @@ fun () ->
        match Mongoc.Client.get_database_names client with
        | Ok names -> Alcotest.failf "Ok [%s]" (String.concat "; " names)
        | Error _ -> ());
  ]

let () =
  run "unit"
    [
      ("bson_error", bson_error);
      ("invalid_json", invalid_json);
      ("as_extended_json", as_extended_json);
      ("copy", copy);
      ("version", version);
      ("unreachable", unreachable);
    ]
