///|
fn audit_two_root_source() -> String {
  (
    #|{"version":1,"variables":["x"],"equations":["x^2-2"],"box":[[-2,2]]}
  )
}

///|
test "root audit proves both listed roots by replay and refinement" {
  let source = audit_two_root_source()
  let report = solve_json(source)
  let outcome = j_document(audit_roots_json(source, report))
  assert_eq(j_text(outcome["scope"]), "listed_distinct_roots")
  assert_true(outcome["coverage_verified"] is False)
  assert_eq(j_integer(outcome["verified_root_count"], 2), 2)
  let witnesses = j_array(outcome["witnesses"])
  let refined = witnesses.map(item => j_object(item))
  assert_true(refined.any(item => j_integer(item["refinements"], 12) > 0))
  let boxes = refined.map(item => {
    root_audit_box(item["verified_enclosure"], 1)[0]
  })
  assert_true(boxes.any(box => box.contains(1.4142135623730951)))
  assert_true(boxes.any(box => box.contains(-1.4142135623730951)))
}

///|
test "root replay uses the supplied preconditioner and center" {
  let system : System = {
    names: ["x"],
    equations: [Sub(Variable(0), Const(1.0))],
  }
  let initial = [interval(-1.0, 3.0)]
  let broad = [interval(0.0, 2.0)]
  let certificate : Certificate = {
    domain: initial,
    center: [0.75],
    preconditioner: [[0.75]],
    image: broad,
    enclosure: broad,
    q: 0.3,
  }
  let audit = audit_root_witness(system, initial, {
    enclosure: broad,
    certificate,
  })
  assert_true(audit.verified_image[0].contains(0.5))
  assert_true(audit.verified_image[0].contains(1.5))
  assert_true(audit.contraction_bound >= 0.25 && audit.contraction_bound < 0.3)
  let rejected = try {
    ignore(
      audit_root_witness(system, initial, {
        enclosure: broad,
        certificate: { ..certificate, q: 0.2, },
      }),
    )
    false
  } catch {
    Invalid(reason) => reason.contains("smaller than the replay bound")
  }
  assert_true(rejected)
}

///|
test "root audit rejects a copied witness and an altered source" {
  let source = audit_two_root_source()
  let report = j_document(solve_json(source))
  let entries = j_array(report["roots"])
  report["roots"] = Json::array([entries[0], entries[0]])
  let duplicated = try {
    ignore(audit_roots_json(source, Json::object(report).stringify()))
    false
  } catch {
    Invalid(reason) => reason.contains("do not prove distinct roots")
  }
  assert_true(duplicated)
  let other =
    #|{"version":1,"variables":["x"],"equations":["x^2-3"],"box":[[-2,2]]}
  let wrong_model = try {
    ignore(audit_roots_json(other, solve_json(source)))
    false
  } catch {
    Invalid(reason) => reason.contains("root witness 0")
  }
  assert_true(wrong_model)
}

///|
test "root audit does not promote an empty witness list to coverage" {
  let source =
    #|{"version":1,"variables":["x"],"equations":["x^2+1"],"box":[[-2,2]]}
  let audit = j_document(audit_roots_json(source, solve_json(source)))
  assert_true(audit["reported_complete"] is True)
  assert_true(audit["coverage_verified"] is False)
  assert_eq(j_integer(audit["verified_root_count"], 1), 0)
  assert_true(j_array(audit["witnesses"]).is_empty())
}
