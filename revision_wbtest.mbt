///|
fn revision_test_request(
  expression : String,
  lo : Double,
  hi : Double,
) -> String {
  let request : Json = {
    "version": 1,
    "mode": "feasibility",
    "variables": ["x"],
    "constraints": [
      {
        "expression": Json::string(expression),
        "range": [Json::number(lo), Json::number(hi)],
      },
    ],
    "box": [[0, 1]],
    "options": { "max_assessments": 512, "tolerance": 0.015625 },
    "contractors": { "propagation": false, "newton": false },
  }
  request.stringify()
}

///|
test "revision proves removed cells and added cells under opposite observation bands" {
  let before = new_paving_session(revision_test_request("x", 0.0, 0.25))
  let after = new_paving_session(revision_test_request("x", 0.75, 1.0))
  before.advance(512)
  after.advance(512)
  let output = compare_checkpoints_json(
    before.checkpoint(),
    after.checkpoint(),
    "{\"version\":1,\"max_assessments\":512}",
  )
  let object = j_document(output)
  assert_eq(
    j_text(j_required(object, "scope")),
    "verified_inner_cells_in_common_domain",
  )
  let entries = j_array(j_required(object, "cells"))
  let mut removed = 0
  let mut added = 0
  for value in entries {
    let cell = j_object(value)
    let x = j_array(j_array(j_required(cell, "box"))[0])
    match j_text(j_required(cell, "status")) {
      "removed" => {
        removed += 1
        assert_true(j_number(x[1]) <= 0.25)
      }
      "added" => {
        added += 1
        assert_true(j_number(x[0]) >= 0.75)
      }
      other => fail("unexpected revision status: " + other)
    }
  }
  assert_true(removed > 0 && added > 0)
}

///|
test "revision keeps every unexamined certified cell when budget runs out" {
  let a = new_paving_session(revision_test_request("x", 0.0, 0.25))
  let b = new_paving_session(revision_test_request("x", 0.75, 1.0))
  a.advance(512)
  b.advance(512)
  let output = j_document(
    compare_checkpoints_json(
      a.checkpoint(),
      b.checkpoint(),
      "{\"version\":1,\"max_assessments\":1}",
    ),
  )
  assert_eq(j_integer(j_required(output, "assessments"), 1), 1)
  assert_true(j_required(output, "budget_exhausted") is True)
  assert_true(j_required(output, "all_source_cells_classified") is False)
  let total = j_integer(j_required(output, "before_source_cells"), 4096) +
    j_integer(j_required(output, "after_source_cells"), 4096)
  assert_eq(j_array(j_required(output, "cells")).length(), total)
}
