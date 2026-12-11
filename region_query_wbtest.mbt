///|
fn region_test_request() -> String {
  let source =
    #|{"version":1,"mode":"feasibility","variables":["x","y"],"constraints":[{"expression":"x","range":[-0.5,0.75]},{"expression":"y","range":[-0.125,0.125]}],"box":[[-1,1],[-1,1]],"options":{"tolerance":0.015625,"max_assessments":500}}
  source
}

///|
test "checkpoint query preserves pending coverage without inventing feasible points" {
  let raw = new_paving_session(region_test_request()).checkpoint()
  let query =
    #|{"version":1,"focus":[[-0.75,0.75],[0,0]],"project":["x","y"],"points":[[0,0],[0,0.25]]}
  let result = j_object(
    j_parse(query_checkpoint_json(raw, query), "invalid test output"),
  )
  let rows = j_array(j_required(result, "points"))
  inspect(j_text(j_required(j_object(rows[0]), "status")), content="unknown")
  inspect(
    j_text(j_required(j_object(rows[1]), "status")),
    content="out_of_scope",
  )
  let spans = j_array(j_required(result, "projections"))
  inspect(j_required(j_object(spans[0]), "inner").stringify(), content="[]")
  inspect(
    j_required(j_object(spans[0]), "outer").stringify(),
    content="[[-0.75,0.75]]",
  )
  let lengths = j_object(j_required(j_object(spans[1]), "feasible_length"))
  assert_eq(j_number(j_required(lengths, "lower")), 0.0)
  assert_eq(j_number(j_required(lengths, "upper")), 0.0)
}

///|
test "a restored trace proves feasible and excluded points in a fixed slice" {
  let session = new_paving_session(region_test_request())
  session.advance(500)
  let query =
    #|{"version":1,"focus":[[-1,1],[0,0]],"project":["x"],"points":[[0,0],[0.875,0],[0,0.25]],"boxes":[[[-0.25,0.5],[0,0]]]}
  let original = session.checkpoint()
  let restored = restore_paving_session(original)
  let result = restored.query_region(
    region_read_query(j_document(query), ["x", "y"]),
  )
  assert_true(result.points[0].status is RegionFeasible)
  assert_true(result.points[1].status is RegionExcluded)
  assert_true(result.points[2].status is RegionOutOfScope)
  assert_true(result.boxes[0].status is RegionFeasible)
  let projection = result.projections[0]
  assert_true(projection.inner.any(span => span.contains(0.0)))
  assert_true(!projection.outer.any(span => span.contains(0.875)))
  assert_true(projection.feasible_length_lower <= 1.25)
  assert_true(projection.feasible_length_upper >= 1.25)
  assert_eq(restored.checkpoint(), original)
}

///|
test "complete box coverage uses the union of adjacent inside cells" {
  let scope = [interval(-1.0, 1.0), interval(0.0, 1.0)]
  let budget = { limit: 50, used: 0, }
  let left = [interval(-1.0, 0.0), interval(0.0, 1.0)]
  let full_right = [interval(0.0, 1.0), interval(0.0, 1.0)]
  let with_join = region_classify(
    scope,
    scope,
    { inner: [left, full_right], unresolved: [], },
    budget,
  )
  assert_true(with_join.status is RegionFeasible)
  assert_true(with_join.reason is CoveredByInnerUnion)
  let short_right = [interval(0.0, 1.0), interval(0.0, 0.75)]
  let partial = region_classify(
    scope,
    scope,
    { inner: [left, short_right], unresolved: [], },
    budget,
  )
  assert_true(partial.status is RegionUnknown && partial.has_inner_witness)
  let middle = [point(0.0), interval(0.0, 1.0)]
  assert_true(
    region_classify(
      middle,
      scope,
      { inner: [left, short_right], unresolved: [], },
      budget,
    ).status
    is RegionFeasible,
  )
}

///|
test "box union agrees with the exact integer cell arrangement" {
  let scope = [interval(0.0, 2.0), interval(0.0, 2.0)]
  // Every candidate endpoint is an integer. Testing each endpoint and the
  // midpoint of every elementary interval therefore covers all open cells,
  // faces and corners of this independently constructed arrangement.
  let representatives = [0.0, 0.5, 1.0, 1.5, 2.0]
  let spans = [
    point(0.0),
    point(1.0),
    point(2.0),
    interval(0.0, 1.0),
    interval(1.0, 2.0),
    interval(0.0, 2.0),
  ]
  for seed in 0..<240 {
    let cells = Array::makei(4, i => {
      let x = (seed * (3 + i) + 2 * i + seed / 6) % spans.length()
      let y = (seed * (7 + 2 * i) + i + seed / 17) % spans.length()
      [spans[x], spans[y]]
    })
    let expected = representatives.all(x => {
      representatives.all(y => {
        cells.any(box => box[0].contains(x) && box[1].contains(y))
      })
    })
    let actual = region_classify(
      scope,
      scope,
      { inner: cells, unresolved: [], },
      { limit: 10000, used: 0, },
    )
    assert_eq(actual.status is RegionFeasible, expected)
  }
}

///|
test "projection gaps are open at possible-point boundaries" {
  let cover = {
    inner: [[interval(-1.0, 0.0)], [interval(-0.5, 0.0)]],
    unresolved: [[interval(1.0, 2.0)], [point(2.5)]],
  }
  let item = region_axis_projection(0, interval(-3.0, 3.0), cover)
  assert_eq(item.inner, [interval(-1.0, 0.0)])
  assert_eq(item.outer, [interval(-1.0, 0.0), interval(1.0, 2.0), point(2.5)])
  assert_eq(item.excluded.length(), 4)
  assert_true(item.excluded[0].includes_lo && !item.excluded[0].includes_hi)
  assert_eq(item.excluded[2].interval, interval(2.0, 2.5))
  assert_true(!item.excluded[2].includes_hi && !item.excluded[3].includes_lo)
  assert_true(item.excluded[3].includes_hi)
  assert_true(item.feasible_length_lower <= 1.0)
  assert_true(item.feasible_length_upper >= 2.0)
}

///|
test "empty focus and interrupted checks never create false exclusions" {
  let session = new_paving_session(region_test_request())
  let out =
    #|{"version":1,"focus":[[2,3],[0,0]],"project":["x"],"points":[[0,0]]}
  let result = session.query_region(
    region_read_query(j_document(out), ["x", "y"]),
  )
  assert_true(
    result.focus is None && result.points[0].status is RegionOutOfScope,
  )
  assert_true(result.projections[0].excluded.is_empty())
  let query =
    #|{"version":1,"project":["x"],"points":[[0,0],[0,0],[3,3]],"max_box_checks":1}
  let limited = session.query_region(
    region_read_query(j_document(query), ["x", "y"]),
  )
  assert_true(limited.points[0].reason is IncompleteEvidence)
  assert_true(limited.points[1].status is RegionUnknown)
  assert_true(limited.points[1].reason is BoxCheckLimit)
  assert_true(limited.points[2].status is RegionOutOfScope)
  assert_eq(limited.projections[0].outer, [interval(-1.0, 1.0)])
}

///|
test "checkpoint queries reject malformed geometry and use replayed evidence" {
  let source = region_test_request()
  let snapshot = new_paving_session(source).checkpoint()
  let invalid_queries = [
    "{\"version\":1,\"project\":[\"z\"]}", "{\"version\":1,\"project\":[\"x\",\"x\"]}",
    "{\"version\":1,\"focus\":[[0,1]],\"project\":[\"x\"]}", "{\"version\":1,\"points\":[[0]]}",
    "{\"version\":1,\"points\":[[0,0]],\"max_box_checks\":1.5}", "{\"version\":1,\"project\":[\"x\"],\"project\":[\"y\"]}",
  ]
  for query in invalid_queries {
    let rejected = try {
      ignore(query_checkpoint_json(snapshot, query))
      false
    } catch {
      Invalid(_) => true
    }
    assert_true(rejected)
  }
  let inconsistent : Json = {
    "checkpoint_version": 1,
    "kind": "rootcover.feasibility",
    "request": Json::string(source),
    "events": [{ "kind": "split", "axis": 0, "point": 10 }],
  }
  let request = "{\"version\":1,\"project\":[\"x\"]}"
  let rejected = try {
    ignore(query_checkpoint_json(inconsistent.stringify(), request))
    false
  } catch {
    Invalid(_) => true
  }
  assert_true(rejected)
}
