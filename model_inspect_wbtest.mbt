///|
test "centered inspection proves a relation that natural intervals cannot settle" {
  let source =
    #|{"version":1,"mode":"feasibility","variables":["x"],"box":[[0.4,0.6]],"constraints":[{"expression":"x^2-x","range":[-0.28,-0.22]}]}
  let request = decode_feasibility_request(source)
  let inspection = inspect_feasibility_box(request, request.box, anchor=[0.5])
  let atom = inspection.atoms[0]
  assert_true(atom.natural.range.unwrap().lo < -0.28)
  assert_true(atom.natural.range.unwrap().hi > -0.22)
  assert_true(atom.range.unwrap().lo > -0.28)
  assert_true(atom.range.unwrap().hi < -0.22)
  assert_true(atom.range.unwrap().contains(-0.25))
  assert_true(atom.gradient.unwrap()[0].contains(0.0))
  assert_true(atom.truth is Yes)
  assert_true(inspection_formula_truth(inspection.formula) is Yes)
}

///|
test "inspection reports formula alternatives and variables used only by inactive atoms" {
  let source =
    #|{"version":1,"mode":"feasibility","variables":["x","y","unused"],"box":[[-1,1],[-1,1],[2,3]],"constraints":[{"expression":"x","range":[0,null]},{"expression":"sqrt(y)","range":[0,null]},{"expression":"unused","range":[0,null]}],"formula":{"at_least":{"count":1,"of":[0,1]}}}
  let broad = inspect_model_json(source, "{\"version\":1}")
    |> @json.parse
    |> j_object
  assert_eq(j_text(j_required(broad, "truth")), "unknown")
  let atom_state = j_array(j_required(broad, "atoms"))
  let partial = j_object(atom_state[1])
  assert_eq(j_text(j_required(partial, "domain")), "not_proved_fully_defined")
  assert_true(j_required(partial, "gradient") is Null)
  let unused_axis = j_object(j_array(j_required(broad, "axes"))[2])
  assert_true(j_required(unused_axis, "used_by_active_formula") is False)
  assert_eq(j_array(j_required(unused_axis, "inactive_atoms")).length(), 1)
  let narrow = inspect_model_json(
      source, "{\"version\":1,\"box\":[[0.25,0.5],[-1,1],[2,2]]}",
    )
    |> @json.parse
    |> j_object
  assert_eq(j_text(j_required(narrow, "truth")), "true")
  let formula = j_object(j_required(narrow, "formula"))
  assert_eq(j_number(j_required(formula, "certain_children")), 1.0)
  assert_eq(j_number(j_required(formula, "possible_children")), 2.0)
  assert_true(
    j_required(j_object(j_array(j_required(narrow, "axes"))[2]), "fixed")
    is True,
  )
}

///|
test "an undefined atom does not invalidate a certified positive alternative" {
  let source =
    #|{"version":1,"mode":"feasibility","variables":["x"],"box":[[-2,-1]],"constraints":[{"expression":"log(x)","range":[null,null]},{"expression":"x","range":[-2,-1]}],"formula":{"any":[0,1]}}
  let request = decode_feasibility_request(source)
  let inspected = inspect_feasibility_box(request, request.box)
  assert_true(inspected.atoms[0].range is None)
  assert_true(inspected.atoms[0].gradient is None)
  assert_true(inspected.atoms[0].truth is No)
  assert_eq(inspected.atoms[0].reason, "empty_domain")
  assert_true(inspected.atoms[1].truth is Yes)
  assert_true(inspection_formula_truth(inspected.formula) is Yes)
  assert_eq(inspected.rank.active_rows, 2)
  assert_eq(inspected.rank.available_rows, 1)
}

///|
test "certified rank is independent of an unknown equality verdict" {
  let source =
    #|{"version":1,"variables":["x","y"],"box":[[-1,1],[-1,1]],"equations":["x+y","x-y"]}
  let request = decode_request(source)
  let inspection = inspect_root_box(request, request.box)
  assert_true(inspection_formula_truth(inspection.formula) is Maybe)
  assert_eq(inspection.rank.verified_lower, 2)
  assert_eq(inspection.rank.structural_upper, 2)
  assert_eq(inspection.rank.pivot_columns, [0, 1])
  let box = [interval(0.5, 1.0), interval(0.5, 1.0)]
  assert_true(
    inspection_formula_truth(inspect_root_box(request, box).formula) is No,
  )
}

///|
test "structure matching detects deficient rows despite every variable appearing" {
  let source =
    #|{"version":1,"variables":["x","y","z"],"box":[[-1,1],[-1,1],[-1,1]],"equations":["x+y","z","z+1"]}
  let request = decode_request(source)
  let inspection = inspect_root_box(request, request.box)
  assert_eq(inspection.rank.verified_lower, 2)
  assert_eq(inspection.rank.structural_upper, 2)
  let deps = inspection.atoms.map(atom => atom.dependencies)
  assert_true(
    deps.any(row => row[0]) &&
    deps.any(row => row[1]) &&
    deps.any(row => row[2]),
  )
}

///|
test "an interval pivot containing zero does not increase the verified rank" {
  let source =
    #|{"version":1,"variables":["x","y"],"box":[[-1,1],[-1,1]],"equations":["x+y","2*x+2*y"]}
  let request = decode_request(source)
  let inspection = inspect_root_box(request, request.box)
  assert_eq(inspection.rank.verified_lower, 1)
  assert_eq(inspection.rank.structural_upper, 2)
}

///|
test "strict directions use derivative signs and do not infer smoothness at a corner" {
  let source =
    #|{"version":1,"mode":"feasibility","variables":["x","never_used"],"box":[[-2,1],[-4,4]],"constraints":[{"expression":"x^2","range":[0,null]},{"expression":"abs(x)","range":[0,null]}]}
  let request = decode_feasibility_request(source)
  let inspection = inspect_feasibility_box(request, request.box)
  assert_true(inspection.atoms[1].natural.fully_defined)
  assert_true(inspection.atoms[1].gradient is None)
  assert_true(inspection.atoms[1].truth is Yes)
  let selected = [interval(-2.0, -1.0), request.box[1]]
  let narrow = inspect_feasibility_box(request, selected)
  let gradient = narrow.atoms[0].gradient.unwrap()
  assert_eq(inspection_direction(gradient[0]), "decreasing")
  assert_true(gradient[0].contains(-4.0) && gradient[0].contains(-2.0))
  assert_eq(inspection_direction(gradient[1]), "flat")
}

///|
test "inspection rejects invalid queries and malformed original input" {
  let source =
    #|{"version":1,"variables":["x"],"box":[[-1,1]],"equations":["x^2-0.25"]}
  let queries = [
    "{\"version\":1,\"version\":1}", "{\"version\":1,\"unrecognized\":null}", "{\"version\":1,\"box\":[[-2,1]]}",
    "{\"version\":1,\"box\":[[null,1]]}", "{\"version\":1,\"box\":[[1,-1]]}", "{\"version\":1,\"anchor\":[2]}",
    "{\"version\":1,\"anchor\":[]}", "{\"version\":1.0}",
  ]
  for query in queries {
    let rejected = try {
      ignore(inspect_model_json(source, query))
      false
    } catch {
      Invalid(_) => true
    }
    assert_true(rejected, msg=query)
  }
  let malformed =
    #|{"version":1,"variables":["x"],"box":[[-1,1]],"equations":["x\u0000"]}
  let rejected = try {
    ignore(inspect_model_json(malformed, "{\"version\":1}"))
    false
  } catch {
    Invalid(_) => true
  }
  assert_true(rejected)
}
