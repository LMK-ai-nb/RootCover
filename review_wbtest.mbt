///|
test "review compares a restored coverage trace and rejects a changed report" {
  let source =
    #|{"version":1,"mode":"feasibility","variables":["x"],"constraints":[{"expression":"x","range":[0,1]}],"box":[[0,1]]}
  let session = new_paving_session(source)
  session.advance(1)
  let restored = j_document(
    audit_checkpoint_report_json(session.checkpoint(), session.snapshot()),
  )
  assert_eq(j_text(j_required(restored, "status")), "verified")

  let altered = j_document(session.snapshot())
  altered["inner_box_count"] = Json::number(0.0)
  let result = j_document(
    audit_checkpoint_report_json(
      session.checkpoint(),
      Json::object(altered).stringify(),
    ),
  )
  assert_eq(j_text(j_required(result, "status")), "mismatch")
  assert_eq(j_text(j_required(result, "difference")), "/result/inner_box_count")
}

///|
test "replay checks the complete solved result and the embedded request text" {
  let source =
    #|{"version":1,"variables":["x"],"equations":["x^2-2"],"box":[[1,2]]}
  let actual = solve_json(source)
  let result = j_document(verify_solve_replay_json(source, actual))
  assert_eq(j_text(j_required(result, "status")), "verified")
  let bound : Json = {
    "request_source": Json::string(source + " "),
    "result": Json::object(j_document(actual)),
  }
  let incompatible = j_document(
    verify_solve_replay_json(source, bound.stringify()),
  )
  assert_eq(j_text(j_required(incompatible, "difference")), "/request_source")
}
