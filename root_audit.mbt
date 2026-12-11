///|
/// Local replay of a reported root. The enclosure contains the only root in
/// the proof domain. It is computed again by the current interval kernel.
pub(all) struct RootWitnessAudit {
  proof_domain : Array[Interval]
  verified_image : Array[Interval]
  verified_enclosure : Array[Interval]
  contraction_bound : Double
  refinements : Int32
}

///|
let root_audit_report_limit : Int32 = 16777216

///|
fn root_box_contains(
  container : Array[Interval],
  enclosed : Array[Interval],
) -> Bool {
  for i in 0..<container.length() {
    if container[i].lo > enclosed[i].lo || container[i].hi < enclosed[i].hi {
      return false
    }
  }
  true
}

///|
fn root_box_strictly_contains(
  container : Array[Interval],
  enclosed : Array[Interval],
) -> Bool {
  for i in 0..<container.length() {
    if !(container[i].lo < enclosed[i].lo && enclosed[i].hi < container[i].hi) {
      return false
    }
  }
  true
}

///|
fn root_boxes_intersect(a : Array[Interval], b : Array[Interval]) -> Bool {
  for i in 0..<a.length() {
    if a[i].hi < b[i].lo || b[i].hi < a[i].lo {
      return false
    }
  }
  true
}

///|
fn root_audit_finite(x : Double) -> Bool {
  !x.is_nan() && !x.is_inf()
}

///|
fn validate_root_witness(
  initial : Array[Interval],
  root : RootBox,
) -> Unit raise RootError {
  let n = initial.length()
  let c = root.certificate
  check_box(c.domain, n)
  check_box(c.image, n)
  check_box(c.enclosure, n)
  check_box(root.enclosure, n)
  guard root_box_contains(initial, c.domain) else {
    raise Invalid("certificate domain is outside the request box")
  }
  guard root_box_strictly_contains(c.domain, c.image) else {
    raise Invalid("reported Krawczyk image is not strictly inside its domain")
  }
  guard root_box_contains(c.domain, c.enclosure) &&
    root_box_contains(c.domain, root.enclosure) else {
    raise Invalid("reported enclosure is outside its certificate domain")
  }
  guard c.center.length() == n else {
    raise Invalid("center dimension does not match the request")
  }
  for i in 0..<n {
    guard root_audit_finite(c.center[i]) && c.domain[i].contains(c.center[i]) else {
      raise Invalid("certificate center is outside its domain")
    }
  }
  guard c.preconditioner.length() == n else {
    raise Invalid("preconditioner must be a square matrix matching the model")
  }
  for row in c.preconditioner {
    guard row.length() == n && row.all(root_audit_finite) else {
      raise Invalid("preconditioner entries must form a finite square matrix")
    }
  }
  guard c.q >= 0.0 && c.q < 1.0 else {
    raise Invalid("reported contraction bound must be in [0,1)")
  }
}

///|
// Every refinement step retains the already proved root by intersecting the
// Krawczyk image with its previous enclosure. This uses the original solver's
// rule for v1 reports, which can carry a narrower box than the initial image.
fn replay_root_refinement(
  system : System,
  image : Array[Interval],
  reported : Array[Interval],
  refinement_limit : Int32,
) -> (Array[Interval], Int32) raise RootError {
  let mut enclosure = image
  let mut refinements = 0
  while !root_box_contains(reported, enclosure) {
    guard refinements < refinement_limit else {
      raise Invalid("reported root enclosure did not pass bounded refinement")
    }
    let next = match assess_unchecked(system, enclosure) {
      Unique(c) => c.enclosure
      Contracted(candidate) => candidate
      _ => raise Invalid("reported root enclosure requires unproved refinement")
    }
    guard root_box_contains(enclosure, next) &&
      max_width(next) < max_width(enclosure) else {
      raise Invalid("replayed refinement did not contract the enclosure")
    }
    enclosure = next
    refinements = refinements + 1
  }
  (enclosure, refinements)
}

///|
fn audit_root_unchecked(
  system : System,
  initial : Array[Interval],
  root : RootBox,
  refinement_limit : Int32,
) -> RootWitnessAudit raise RootError {
  validate_root_witness(initial, root)
  let certificate = root.certificate
  let ranges = evaluate_unchecked(system, certificate.domain)
  guard ranges.fully_defined && ranges.smooth && !ranges.empty_domain else {
    raise Invalid("certificate domain is not fully defined and smooth")
  }
  let centered = evaluate_unchecked(system, certificate.center.map(point))
  guard centered.fully_defined && centered.smooth && !centered.empty_domain else {
    raise Invalid("certificate center is outside a smooth expression domain")
  }
  let (image, bound) = krawczyk_operator(
    certificate.domain,
    certificate.center,
    certificate.preconditioner,
    ranges,
    centered,
  )
  guard bound <= certificate.q else {
    raise Invalid("reported contraction bound is smaller than the replay bound")
  }
  guard image.all(x => x.finite()) &&
    root_box_strictly_contains(certificate.domain, image) else {
    raise Invalid("replayed Krawczyk image is not strictly inside the domain")
  }
  guard root_box_contains(certificate.image, image) &&
    root_box_contains(certificate.enclosure, image) else {
    raise Invalid(
      "reported image or certificate enclosure missed the replay image",
    )
  }
  let (enclosure, refinements) = replay_root_refinement(
    system,
    image,
    root.enclosure,
    refinement_limit,
  )
  {
    proof_domain: certificate.domain.map(x => x),
    verified_image: image,
    verified_enclosure: enclosure,
    contraction_bound: bound,
    refinements,
  }
}

///|
/// Verify one witness using its stated center and preconditioner. The input
/// carries the original Krawczyk image and the solver's final enclosure.
/// This checks existence and uniqueness within the indicated proof domain.
pub fn audit_root_witness(
  system : System,
  initial : Array[Interval],
  root : RootBox,
) -> RootWitnessAudit raise RootError {
  validate_system(system)
  check_box(initial, system.names.length())
  audit_root_unchecked(system, initial, root, 12)
}

///|
fn root_audit_axis_span(
  roots : Array[RootWitnessAudit],
  axis : Int32,
) -> Double {
  let mut first = roots[0].verified_enclosure[axis].lo
  let mut last = roots[0].verified_enclosure[axis].hi
  for item in roots {
    let a = item.verified_enclosure[axis]
    first = first.min(a.lo)
    last = last.max(a.hi)
  }
  last - first
}

///|
// Check distinctness using the narrowest proved enclosures. Sorting by one
// axis avoids pairwise work on separated roots. The budget also bounds the
// case where many enclosures overlap on the selected sweep axis.
fn audit_distinct_roots(
  roots : Array[RootWitnessAudit],
  dimension : Int32,
) -> Unit raise RootError {
  if roots.length() < 2 {
    return
  }
  let mut axis = 0
  let mut span = root_audit_axis_span(roots, 0)
  for i in 1..<dimension {
    let candidate = root_audit_axis_span(roots, i)
    if candidate > span {
      axis = i
      span = candidate
    }
  }
  let ordered = roots.map(x => x)
  ordered.sort_by((a, b) => {
    let x = a.verified_enclosure[axis].lo
    let y = b.verified_enclosure[axis].lo
    if x < y {
      -1
    } else if x > y {
      1
    } else {
      0
    }
  })
  let mut pairs = 0
  for i in 0..<ordered.length() {
    let a = ordered[i].verified_enclosure
    for j = i + 1; j < ordered.length(); j = j + 1 {
      let b = ordered[j].verified_enclosure
      if a[axis].hi < b[axis].lo {
        break
      }
      pairs = pairs + 1
      guard pairs <= 2000000 else {
        raise Invalid("distinct-root overlap audit exceeded its pair budget")
      }
      guard !root_boxes_intersect(a, b) else {
        raise Invalid("reported root witnesses do not prove distinct roots")
      }
    }
  }
}

///|
fn root_audit_box(value : Json, n : Int32) -> Array[Interval] raise RootError {
  let axes = j_array(value)
  guard axes.length() == n else {
    raise Invalid("root report box dimension does not match the model")
  }
  axes.map(axis => {
    let ends = j_array(axis)
    guard ends.length() == 2 else {
      raise Invalid("a root report interval must have two endpoints")
    }
    interval(j_number(ends[0]), j_number(ends[1]))
  })
}

///|
fn root_audit_vector(value : Json, n : Int32) -> Array[Double] raise RootError {
  let vector = j_array(value)
  guard vector.length() == n else {
    raise Invalid("root report vector dimension does not match the model")
  }
  vector.map(j_number)
}

///|
fn root_audit_decode_witness(
  value : Json,
  n : Int32,
) -> RootBox raise RootError {
  let item = j_object(value)
  j_only(item, ["certificate", "enclosure"])
  let fields = j_object(j_required(item, "certificate"))
  j_only(fields, [
    "method", "domain", "image", "center", "preconditioner", "contraction_bound",
  ])
  guard j_text(j_required(fields, "method")) == "krawczyk_strict_contraction" else {
    raise Invalid("unsupported root certificate method")
  }
  let image = root_audit_box(j_required(fields, "image"), n)
  let matrix = j_array(j_required(fields, "preconditioner"))
  guard matrix.length() == n else {
    raise Invalid("preconditioner dimension does not match the model")
  }
  {
    enclosure: root_audit_box(j_required(item, "enclosure"), n),
    certificate: {
      domain: root_audit_box(j_required(fields, "domain"), n),
      image,
      enclosure: image,
      center: root_audit_vector(j_required(fields, "center"), n),
      preconditioner: matrix.map(row => root_audit_vector(row, n)),
      q: j_number(j_required(fields, "contraction_bound")),
    },
  }
}

///|
fn root_audit_metadata(
  request : Request,
  report : Map[String, Json],
) -> Unit raise RootError {
  j_only(report, [
    "version", "mode", "variables", "initial_box", "options", "contractors", "search",
    "complete", "tolerance_met", "root_count", "roots", "unresolved", "stats",
  ])
  guard j_integer(j_required(report, "version"), 1) == 1 &&
    j_text(j_required(report, "mode")) == "roots" else {
    raise Invalid("expected a v1 root report")
  }
  let n = request.system.names.length()
  let names = j_array(j_required(report, "variables")).map(j_text)
  guard names == request.system.names &&
    root_audit_box(j_required(report, "initial_box"), n) == request.box else {
    raise Invalid(
      "root report variables or initial box differ from the request",
    )
  }
  let options = j_object(j_required(report, "options"))
  j_only(options, ["tolerance", "max_assessments", "max_depth"])
  guard j_number(j_required(options, "tolerance")) == request.options.tolerance &&
    j_integer(j_required(options, "max_assessments"), 20000) ==
    request.options.max_assessments &&
    j_integer(j_required(options, "max_depth"), 80) == request.options.max_depth else {
    raise Invalid("root report options differ from the request")
  }
  let c = request.contractors
  let contractors = j_object(j_required(report, "contractors"))
  j_only(contractors, ["propagation", "newton", "max_steps", "max_rounds"])
  guard j_required(contractors, "propagation") == Json::boolean(c.propagation) &&
    j_required(contractors, "newton") == Json::boolean(c.newton) &&
    j_integer(j_required(contractors, "max_steps"), c.max_steps) == c.max_steps &&
    j_integer(j_required(contractors, "max_rounds"), c.max_rounds) ==
    c.max_rounds else {
    raise Invalid("root report contractors differ from the request")
  }
  guard j_required(report, "search") ==
    search_json(request.search, request.options, n) else {
    raise Invalid("root report search strategy differs from the request")
  }
}

///|
fn root_audit_unresolved(
  unresolved : Array[Json],
  initial : Array[Interval],
  max_cells : Int32,
) -> Unit raise RootError {
  guard unresolved.length() <= max_cells else {
    raise Invalid("root report has too many unresolved boxes")
  }
  for value in unresolved {
    let cell = j_object(value)
    j_only(cell, ["box", "status", "reason"])
    let box = root_audit_box(j_required(cell, "box"), initial.length())
    let status = j_text(j_required(cell, "status"))
    let reason = j_text(j_required(cell, "reason"))
    guard root_box_contains(initial, box) &&
      (status == "pending" || status == "unknown") &&
      reason.length() > 0 else {
      raise Invalid("invalid unresolved cell in root report")
    }
  }
}

///|
fn root_audit_assessments(
  report : Map[String, Json],
  request : Request,
  root_count : Int32,
) -> Int32 raise RootError {
  let stats = j_object(j_required(report, "stats"))
  j_only(stats, [
    "assessments", "excluded", "contractions", "splits", "contractor_calls",
  ])
  let visits = j_integer(
    j_required(stats, "assessments"),
    request.options.max_assessments,
  )
  let excluded = j_integer(j_required(stats, "excluded"), visits)
  let contractions = j_integer(j_required(stats, "contractions"), visits)
  let splits = j_integer(j_required(stats, "splits"), visits)
  let _ = j_integer(
    j_required(stats, "contractor_calls"),
    request.contractors.max_steps,
  )
  guard visits > 0 && root_count + excluded + contractions + splits <= visits else {
    raise Invalid("root report assessment counts are inconsistent")
  }
  visits
}

///|
fn root_witness_audit_json(audit : RootWitnessAudit) -> Json {
  {
    "proof_domain": box_json(audit.proof_domain),
    "verified_image": box_json(audit.verified_image),
    "verified_enclosure": box_json(audit.verified_enclosure),
    "contraction_bound": Json::number(audit.contraction_bound),
    "refinements": Json::number(audit.refinements.to_double()),
  }
}

///|
/// Replay the root witnesses listed by a v1 report against the original model.
/// Accepted witnesses prove distinct roots. Search-wide coverage, exclusion and
/// the absence of any additional roots require the search trace, which a v1
/// root report does not contain. An empty list checks no existence claims.
pub fn audit_roots_json(
  source : String,
  report : String,
) -> String raise RootError {
  let request = decode_request(source)
  guard report.length() <= root_audit_report_limit else {
    raise Invalid("root report exceeds 16 Mi UTF-16 units")
  }
  let report = j_object(
    j_parse(report, "invalid root report JSON, duplicate key or nesting limit"),
  )
  root_audit_metadata(request, report)
  let entries = j_array(j_required(report, "roots"))
  let count = j_integer(
    j_required(report, "root_count"),
    request.options.max_assessments,
  )
  guard entries.length() == count else {
    raise Invalid("root count does not match the witness list")
  }
  let unresolved = j_array(j_required(report, "unresolved"))
  root_audit_unresolved(
    unresolved,
    request.box,
    request.options.max_assessments + 1,
  )
  let complete = j_required(report, "complete")
  guard complete == Json::boolean(unresolved.is_empty()) else {
    raise Invalid("root report completeness contradicts its unresolved list")
  }
  let visits = root_audit_assessments(report, request, count)
  let n = request.system.names.length()
  let audited : Array[RootWitnessAudit] = []
  let mut tolerance_met = true
  let mut refinement_budget = visits - count
  for i in 0..<count {
    let (witness, audit) = try {
      let witness = root_audit_decode_witness(entries[i], n)
      let audit = audit_root_unchecked(
        request.system,
        request.box,
        witness,
        refinement_budget.min(12),
      )
      (witness, audit)
    } catch {
      Invalid(reason) =>
        raise Invalid("root witness " + i.to_string() + ": " + reason)
    }
    refinement_budget = refinement_budget - audit.refinements
    tolerance_met = tolerance_met &&
      precision_met(witness.enclosure, request.options, request.search)
    audited.push(audit)
  }
  guard j_required(report, "tolerance_met") == Json::boolean(tolerance_met) else {
    raise Invalid(
      "root report precision flag contradicts its listed enclosures",
    )
  }
  audit_distinct_roots(audited, n)
  let result : Json = {
    "version": 1,
    "mode": "root_audit",
    "status": "verified",
    "scope": "listed_distinct_roots",
    "coverage_verified": false,
    "reported_complete": complete,
    "verified_root_count": Json::number(count.to_double()),
    "reported_unresolved_count": Json::number(unresolved.length().to_double()),
    "variables": Json::array(request.system.names.map(Json::string)),
    "initial_box": box_json(request.box),
    "witnesses": Json::array(audited.map(root_witness_audit_json)),
  }
  result.stringify()
}
