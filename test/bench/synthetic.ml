(* Synthetic replacements for the spec's TWEET document and LDJSON line (issue
   #8, Decision 2). Both are a real 2010 tweet: they are personal data that
   MongoDB cannot license, so neither is copied into this repository. The
   harness reads them from the pinned submodule at run time and replaces every
   scalar value, keeping the text otherwise byte for byte:

   - a string value becomes ASCII letters and digits of the same encoded length;

   - a number keeps its sign, digit count, decimal point and exponent, and the
   BSON type libbson gives it (int32, int64 or double);

   - true, false, null, keys, punctuation and whitespace are kept.

   The generator is deterministic. [replace] checks that the result has the
   source's length and JSON shape, that no non-empty string value is kept, and
   that no string value of 4 bytes or more occurs in a replacement value
   (shorter ones, such as "en", may occur by chance). *)

(* A linear congruential generator with a fixed seed. The state keeps 30 bits,
   so that it is the same with 31-bit and 63-bit integers. *)
let generator () =
  let state = ref 0x2545F491 in
  fun bound ->
    (* 29773421 is the C library's 1103515245 modulo 2^30. *)
    state := ((!state * 29773421) + 12345) land 0x3FFFFFFF;
    (!state lsr 8) mod bound

let alphabet = "abcdefghijklmnopqrstuvwxyz0123456789"

(* For an integer literal: 0 for int32, 1 for int64, 2 beyond (libbson then
   parses a double). Lengths are compared first, then digits. *)
let integer_class literal =
  let negative = literal.[0] = '-' in
  let digits =
    if negative then String.sub literal 1 (String.length literal - 1)
    else literal
  in
  let fits bound =
    let n = String.length digits and m = String.length bound in
    n < m || (n = m && String.compare digits bound <= 0)
  in
  if fits (if negative then "2147483648" else "2147483647") then 0
  else if
    fits (if negative then "9223372036854775808" else "9223372036854775807")
  then 1
  else 2

let is_integer literal =
  String.for_all (fun c -> c = '-' || ('0' <= c && c <= '9')) literal

let number_end s i =
  let n = String.length s in
  let rec loop j =
    if j < n && String.contains "-+.eE0123456789" s.[j] then loop (j + 1) else j
  in
  loop i

(* Digits are random; the first digit of a multi-digit integer part is non-zero,
   as JSON requires. *)
let synthetic_number random literal =
  let b = Bytes.of_string literal in
  let n = Bytes.length b in
  let int_start = if literal.[0] = '-' then 1 else 0 in
  let int_end =
    let rec loop j =
      if j < n && '0' <= literal.[j] && literal.[j] <= '9' then loop (j + 1)
      else j
    in
    loop int_start
  in
  Bytes.iteri
    (fun j c ->
      if '0' <= c && c <= '9' then
        let lead = j = int_start && int_end - int_start > 1 in
        Bytes.set b j
          (Char.chr
             (Char.code (if lead then '1' else '0')
             + random (if lead then 9 else 10))))
    b;
  let candidate = Bytes.to_string b in
  if is_integer literal then (
    (* Same length: the class only depends on the leading digit when the
       candidate falls on the other side of a bound. *)
    let source = integer_class literal in
    if integer_class candidate > source then Bytes.set b int_start '1'
    else if integer_class candidate < source then Bytes.set b int_start '9';
    let fixed = Bytes.to_string b in
    if integer_class fixed <> source then
      failwith ("Synthetic: cannot keep the type of " ^ literal);
    fixed)
  else candidate

(* The end of the string literal starting at [i] (the index after its closing
   quote). *)
let string_end s i =
  let rec loop j =
    match s.[j] with '\\' -> loop (j + 2) | '"' -> j + 1 | _ -> loop (j + 1)
  in
  loop (i + 1)

let rec skip_blanks s i =
  if i < String.length s && String.contains " \t\r\n" s.[i] then
    skip_blanks s (i + 1)
  else i

(* The replaced text, and the source and synthetic string values. *)
let substitute source =
  let random = generator () in
  let out = Buffer.create (String.length source) in
  let values = ref [] in
  let n = String.length source in
  let rec loop i =
    if i < n then
      match source.[i] with
      | '"' ->
          let j = string_end source i in
          let literal = String.sub source i (j - i) in
          let is_key =
            let k = skip_blanks source j in
            k < n && source.[k] = ':'
          in
          if is_key then (
            Buffer.add_string out literal;
            loop j)
          else
            let content = String.sub literal 1 (String.length literal - 2) in
            let replaced =
              String.init (String.length content) (fun _ ->
                  alphabet.[random (String.length alphabet)])
            in
            values := (content, replaced) :: !values;
            Buffer.add_char out '"';
            Buffer.add_string out replaced;
            Buffer.add_char out '"';
            loop j
      | '-' | '0' .. '9' ->
          let j = number_end source i in
          Buffer.add_string out
            (synthetic_number random (String.sub source i (j - i)));
          loop j
      | c ->
          Buffer.add_char out c;
          loop (i + 1)
  in
  loop 0;
  (Buffer.contents out, List.rev !values)

(* The JSON type of each scalar, in order, with integers split by BSON type. The
   last case, for yojson 2.x's `Tuple and `Variant, is unused with yojson
   3.x. *)
let[@warning "-11"] rec shape (j : Yojson.Safe.t) =
  match j with
  | `Assoc fields ->
      List.concat_map (fun (k, v) -> ("key " ^ k) :: shape v) fields
  | `List l -> "[" :: List.concat_map shape l
  | `String _ -> [ "string" ]
  | `Int i -> [ Printf.sprintf "int%d" (integer_class (string_of_int i)) ]
  | `Intlit s -> [ Printf.sprintf "int%d" (integer_class s) ]
  | `Float _ -> [ "float" ]
  | `Bool b -> [ string_of_bool b ]
  | `Null -> [ "null" ]
  | _ -> [ "other" ]

let contains ~sub s =
  let n = String.length s and m = String.length sub in
  let rec at i = i + m <= n && (String.sub s i m = sub || at (i + 1)) in
  at 0

let replace ~what source =
  let result, values = substitute source in
  let check ok message =
    if not ok then failwith (Printf.sprintf "Synthetic %s: %s" what message)
  in
  check
    (String.length result = String.length source)
    (Printf.sprintf "%d bytes instead of %d" (String.length result)
       (String.length source));
  check
    (shape (Yojson.Safe.from_string source)
    = shape (Yojson.Safe.from_string result))
    "the JSON shape differs";
  let replaced = List.map snd values in
  List.iter
    (fun (original, synthetic) ->
      check
        (original = "" || original <> synthetic)
        (Printf.sprintf "the value %S is kept" original);
      (* Values of up to 3 bytes, such as "en", may occur by chance. *)
      if String.length original >= 4 then
        check
          (not (List.exists (contains ~sub:original) replaced))
          (Printf.sprintf "the value %S occurs in a synthetic value" original))
    values;
  result
