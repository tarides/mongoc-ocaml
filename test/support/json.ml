(* JSON values of the spec files and of the binding's output. Yojson.Safe keeps
   64-bit integers as [`Intlit]. Matches end with a catch-all, so that they
   compile with yojson 2.x, whose [t] also has [`Tuple] and [`Variant]. *)

type t = Yojson.Safe.t

let read path : t = Yojson.Safe.from_file path
let parse s : t = Yojson.Safe.from_string s
let to_string (j : t) = Yojson.Safe.to_string j

let member key (j : t) =
  match j with `Assoc fields -> List.assoc_opt key fields | _ -> None

let string key j =
  match member key j with
  | Some (`String s) -> s
  | _ -> Alcotest.failf "no string %S in %s" key (to_string j)

let list key j = match member key j with Some (`List l) -> l | _ -> []

(* [Exact]: the same JSON type and value, as the BSON corpus requires.
   [Flexible]: numbers compare by value, as the unified test format's flexible
   numeric comparisons require. In both, NaN equals NaN. *)
type numbers = Exact | Flexible

let float_equal x y =
  (Float.is_nan x && Float.is_nan y)
  || Int64.equal (Int64.bits_of_float x) (Int64.bits_of_float y)

let integer : t -> string option = function
  | `Int i -> Some (string_of_int i)
  | `Intlit s -> Some s
  | _ -> None

let number : t -> float option = function
  | `Int i -> Some (float_of_int i)
  | `Intlit s -> float_of_string_opt s
  | `Float f -> Some f
  | _ -> None

let numbers_equal numbers (a : t) (b : t) =
  match (numbers, a, b) with
  | _, `Int x, `Int y -> x = y
  | _, `Intlit x, `Intlit y -> x = y
  | Exact, `Float x, `Float y -> float_equal x y
  | Exact, _, _ -> false
  | Flexible, _, _ -> (
      match (integer a, integer b) with
      | Some x, Some y -> (
          match (Int64.of_string_opt x, Int64.of_string_opt y) with
          | Some x, Some y -> Int64.equal x y
          | _ -> false)
      | _ -> (
          match (number a, number b) with
          | Some x, Some y -> x = y || (Float.is_nan x && Float.is_nan y)
          | _ -> false))

(* Objects compare in order. *)
let rec equal ~numbers (a : t) (b : t) =
  match (a, b) with
  | `Assoc x, `Assoc y ->
      List.length x = List.length y
      && List.for_all2
           (fun (k, v) (k', v') -> k = k' && equal ~numbers v v')
           x y
  | `List x, `List y ->
      List.length x = List.length y && List.for_all2 (equal ~numbers) x y
  | `String x, `String y -> x = y
  | `Bool x, `Bool y -> x = y
  | `Null, `Null -> true
  | _ -> Option.is_some (number a) && numbers_equal numbers a b

(* The unified test format's matching rules used by the CRUD tests: a root-level
   document may have extra fields, [$$unsetOrMatches] accepts a missing value,
   and numbers are flexible. Other operators are not implemented. *)
let rec matches ~root (expected : t) (actual : t) =
  match expected with
  | `Assoc [ ("$$unsetOrMatches", e) ] -> matches ~root e actual
  | `Assoc [ (op, _) ] when String.starts_with ~prefix:"$$" op ->
      Alcotest.failf "unsupported operator %s" op
  | `Assoc fields -> (
      match actual with
      | `Assoc actual_fields ->
          List.for_all
            (fun (k, e) ->
              match (List.assoc_opt k actual_fields, e) with
              | None, `Assoc [ ("$$unsetOrMatches", _) ] -> true
              | None, _ -> false
              | Some a, _ -> matches ~root:false e a)
            fields
          && (root
             || List.for_all
                  (fun (k, _) -> List.mem_assoc k fields)
                  actual_fields)
      | _ -> false)
  | `List es -> (
      match actual with
      | `List l ->
          List.length es = List.length l
          && List.for_all2 (matches ~root:false) es l
      | _ -> false)
  | _ -> equal ~numbers:Flexible expected actual

let testable numbers =
  Alcotest.testable
    (fun ppf j -> Format.pp_print_string ppf (to_string j))
    (equal ~numbers)
