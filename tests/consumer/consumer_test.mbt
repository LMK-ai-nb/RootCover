///|
test "packaged root witness review and model inspection serve independent callers" {
  let source =
    #|{"version":1,"variables":["x"],"equations":["x^2-2"],"box":[[1,2]]}
  let report = @rootcover.solve_json(source)
  let audit = @json.parse(@rootcover.audit_roots_json(source, report))
  let inspection = @json.parse(
    @rootcover.inspect_model_json(source, "{\"version\":1}"),
  )
  assert_true(
    audit is { "status": String("verified"), "coverage_verified": False, .. },
  )
  assert_true(
    inspection is { "kind": String("rootcover.model_inspection"), .. },
  )
}

///|
test "packaged verified checkpoints support point queries and report checking" {
  let source =
    #|{"version":1,"mode":"feasibility","variables":["x"],"constraints":[{"expression":"x","range":[0,1]}],"box":[[0,1]]}
  let s = @rootcover.new_paving_session(source)
  s.advance(1)
  let lookup = @json.parse(
    @rootcover.query_checkpoint_json(
      s.checkpoint(),
      "{\"version\":1,\"points\":[[0.5],[2]]}",
    ),
  )
  assert_true(
    lookup
    is {
      "points": [
        { "status": String("feasible"), .. },
        { "status": String("out_of_scope"), .. },
      ],
      ..
    },
  )
  let checked = @json.parse(
    @rootcover.audit_checkpoint_report_json(s.checkpoint(), s.snapshot()),
  )
  assert_true(checked is { "status": String("verified"), .. })
}

///|
test "packaged revision comparison checks both directions in the common domain" {
  let before_source =
    #|{"version":1,"mode":"feasibility","variables":["x"],"constraints":[{"expression":"x","range":[0,1]}],"box":[[0,1]]}
  let after_source =
    #|{"version":1,"mode":"feasibility","variables":["x"],"constraints":[{"expression":"x","range":[2,3]}],"box":[[0,1]]}
  let a = @rootcover.new_paving_session(before_source)
  let b = @rootcover.new_paving_session(after_source)
  a.advance(1)
  b.advance(1)
  let report = @json.parse(
    @rootcover.compare_checkpoints_json(
      a.checkpoint(),
      b.checkpoint(),
      "{\"version\":1}",
    ),
  )
  assert_true(report is { "cells": [{ "status": String("removed"), .. }], .. })
}

///|
test "packaged parsers reject an incomplete expression" {
  let source = "x \u0000"
  let names = ["x"]
  let expression_rejected = try {
    ignore(@rootcover.parse_expression(source, names))
    false
  } catch {
    @rootcover.Invalid(_) => true
  }
  let polynomial_rejected = try {
    ignore(@rootcover.parse_polynomial(source, names))
    false
  } catch {
    @rootcover.Invalid(_) => true
  }
  assert_true(expression_rejected && polynomial_rejected)
}

///|
test "packaged public solver certifies an elementary root" {
  let names = ["x"]
  let system : @rootcover.System = {
    names,
    equations: [@rootcover.parse_expression("exp(x)-2", names)],
  }
  let initial = [@rootcover.interval(0.0, 1.0)]
  let result = @rootcover.solve(system, initial, @rootcover.default_options())
  assert_true(result.complete)
  assert_eq(result.roots.length(), 1)
  assert_true(result.roots[0].enclosure[0].contains(0.6931471805599453))
  assert_true(result.roots[0].certificate.q < 1.0)
  assert_eq(initial[0].lo, 0.0)
  assert_eq(initial[0].hi, 1.0)
}

///|
test "packaged non-square paving preserves a feasible parameter" {
  let names = ["x", "y"]
  let model : @rootcover.ConstraintModel = {
    names,
    constraints: [
      {
        polynomial: @rootcover.parse_expression("x+y", names),
        allowed: @rootcover.interval(1.9, 2.1),
      },
      {
        polynomial: @rootcover.parse_expression("x", names),
        allowed: @rootcover.interval(0.0, 2.0),
      },
      {
        polynomial: @rootcover.parse_expression("y", names),
        allowed: @rootcover.interval(0.0, 2.0),
      },
    ],
  }
  let result = @rootcover.pave(
    model,
    [@rootcover.interval(0.9, 1.1), @rootcover.interval(0.9, 1.1)],
    @rootcover.default_options(),
  )
  assert_true(!result.inside.is_empty())
  assert_true(
    result.inside.any(b => b.box.all(axis => axis.contains(1.0))) ||
    result.unresolved.any(b => b.box.all(axis => axis.contains(1.0))),
  )
  for inner in result.inside {
    assert_true(inner.ranges[0].lo >= 1.9 && inner.ranges[0].hi <= 2.1)
  }
}

///|
test "packaged positive quorum retains only the overlapping alternatives" {
  let model : @rootcover.ConstraintModel = {
    names: ["x"],
    constraints: [
      {
        polynomial: @rootcover.Expr::Variable(0),
        allowed: @rootcover.interval(0.0, 2.0),
      },
      {
        polynomial: @rootcover.Expr::Variable(0),
        allowed: @rootcover.interval(1.0, 3.0),
      },
      {
        polynomial: @rootcover.Expr::Variable(0),
        allowed: @rootcover.interval(20.0, 30.0),
      },
    ],
  }
  let problem : @rootcover.PredicateProblem = {
    model,
    predicate: @rootcover.Predicate::AtLeast(2, [
      @rootcover.Predicate::Atom(0),
      @rootcover.Predicate::Atom(1),
      @rootcover.Predicate::Atom(2),
    ]),
  }
  let result = @rootcover.pave_predicate(
    problem,
    [@rootcover.interval(0.0, 30.0)],
    @rootcover.default_options(),
    @rootcover.default_contractors(),
    @rootcover.default_search(),
  )
  assert_true(result.complete)
  assert_true(result.inside.any(b => b.box[0].contains(1.5)))
  assert_true(result.inside.all(b => !b.box[0].contains(25.0)))
}

///|
fn field(value : Json, key : String) -> Json {
  match value {
    Object(o) => o.get(key).unwrap()
    _ => abort("expected object")
  }
}

///|
test "packaged opaque session can be saved restored and advanced by a consumer" {
  let source =
    #|{"version":1,"mode":"feasibility","variables":["x"],"constraints":[{"expression":"x","range":[-0.25,0.25]}],"box":[[-1,1]],"contractors":{"propagation":false,"newton":false}}
  let session = @rootcover.new_paving_session(source)
  session.advance(1)
  let saved = session.checkpoint()
  let restored = @rootcover.restore_paving_session(saved)
  assert_eq(restored.checkpoint(), saved)
  restored.advance(2)
  let json = @json.parse(restored.snapshot())
  match field(field(json, "stats"), "assessments") {
    Number(n, ..) => assert_eq(n, 3.0)
    _ => abort("expected cumulative assessments")
  }
  let rejected = try {
    @rootcover.new_paving_session("{}") |> ignore
    false
  } catch {
    @rootcover.Invalid(_) => true
  }
  assert_true(rejected)
}

///|
test "packaged domain API distinguishes an undefined expression" {
  let expression = @rootcover.parse_expression("log(x)", ["x"])
  let result = @rootcover.evaluate_expression(expression, [
    @rootcover.interval(-2.0, -1.0),
  ])
  assert_true(result.range is None)
  assert_true(!result.fully_defined)
}
