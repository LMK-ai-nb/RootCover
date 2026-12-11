///|
/// For each expression the natural range is retained, even when a centered
/// range tightens the enclosure. A missing gradient denies a whole-box AD bound.
pub(all) struct InspectionAtom {
  index : Int32
  active : Bool
  allowed : Interval
  natural : DomainRange
  centered : Interval?
  range : Interval?
  gradient : Array[Interval]?
  dependencies : Array[Bool]
  truth : Truth
  reason : String
}

///|
pub(all) enum InspectionFormula {
  InspectionLeaf(Int32, Truth)
  InspectionGroup(String, Int32, Int32, Int32, Truth, Array[InspectionFormula])
}

///|
pub(all) struct ModelInspection {
  mode : String
  names : Array[String]
  box : Array[Interval]
  anchor : Array[Double]
  atoms : Array[InspectionAtom]
  formula : InspectionFormula
  rank : InspectionRank
}

///|
fn inspect_dependencies(expression : Expr, used : Array[Bool]) -> Unit {
  match expression {
    Const(_) => ()
    Variable(index) => used[index] = true
    Apply(_, operand) | Pow(operand, _) => inspect_dependencies(operand, used)
    Add(left, right) | Sub(left, right) | Mul(left, right) | Div(left, right) => {
      inspect_dependencies(left, used)
      inspect_dependencies(right, used)
    }
  }
}

///|
fn mark_inspection_atoms(predicate : Predicate, active : Array[Bool]) -> Unit {
  match predicate {
    Atom(index) => active[index] = true
    All(children) | Any(children) | AtLeast(_, children) =>
      for child in children {
        mark_inspection_atoms(child, active)
      }
  }
}

///|
fn inspection_anchor(
  original : Array[Interval],
  box : Array[Interval],
  anchor : Array[Double]?,
  dimension : Int32,
) -> Array[Double] raise RootError {
  check_box(original, dimension)
  check_box(box, dimension)
  for axis in 0..<dimension {
    guard original[axis].contains(box[axis].lo) &&
      original[axis].contains(box[axis].hi) else {
      raise Invalid("inspection box must be inside the request box")
    }
  }
  let values = anchor.unwrap_or_else(() => box.map(axis => axis.midpoint()))
  guard values.length() == dimension else {
    raise Invalid("inspection anchor dimension mismatch")
  }
  for axis in 0..<dimension {
    guard box[axis].contains(values[axis]) else {
      raise Invalid(
        "inspection anchor must be finite and inside the inspection box",
      )
    }
  }
  values.map(value => value)
}

///|
fn inspect_centered_range(
  expression : Expr,
  gradient : Array[Interval],
  anchor_box : Array[Interval],
  displacements : Array[Interval],
) -> Interval? raise RootError {
  let anchor_state = expression_range_unchecked(expression, anchor_box)
  guard anchor_state.range is Some(anchor_range) else { return None }
  let mut enclosure = anchor_range
  for axis in 0..<gradient.length() {
    enclosure = enclosure.add(gradient[axis].mul(displacements[axis]))
  }
  Some(enclosure)
}

///|
fn inspect_constraint_truth(
  domain : DomainRange,
  range : Interval?,
  allowed : Interval,
) -> (Truth, String) {
  match range {
    None => (No, "empty_domain")
    Some(bound) =>
      if bound.hi < allowed.lo || bound.lo > allowed.hi {
        (No, "disjoint_range")
      } else if !domain.fully_defined {
        (Maybe, "not_proved_defined_on_whole_box")
      } else if bound.lo >= allowed.lo && bound.hi <= allowed.hi {
        (Yes, "contained_range")
      } else {
        (Maybe, "inconclusive_range")
      }
  }
}

///|
fn inspect_constraint(
  constraint_ : Constraint,
  index : Int32,
  active : Bool,
  box : Array[Interval],
  anchor_box : Array[Interval],
  displacements : Array[Interval],
) -> InspectionAtom raise RootError {
  let expression = constraint_.polynomial
  let natural = expression_range_unchecked(expression, box)
  let dependencies = Array::make(box.length(), false)
  inspect_dependencies(expression, dependencies)
  let (gradient, centered) = if natural.fully_defined && natural.smooth {
    let (_, derivatives) = dual(expression, box)
    // Absence from the original syntax proves exact zero partial derivative.
    // Outward operations involving numerical zero alone can widen around zero.
    for axis in 0..<dependencies.length() {
      if !dependencies[axis] {
        derivatives[axis] = point(0.0)
      }
    }
    let centered = inspect_centered_range(
      expression, derivatives, anchor_box, displacements,
    )
    (Some(derivatives), centered)
  } else {
    (None, None)
  }
  let range = match (natural.range, centered) {
    (Some(first), Some(second)) => {
      guard first.intersection(second) is Some(overlap) else {
        raise Invalid("centered and natural enclosures are inconsistent")
      }
      Some(overlap)
    }
    _ => natural.range
  }
  let (truth, reason) = inspect_constraint_truth(
    natural,
    range,
    constraint_.allowed,
  )
  {
    index,
    active,
    allowed: constraint_.allowed,
    natural,
    centered,
    range,
    gradient,
    dependencies,
    truth,
    reason,
  }
}

///|
fn inspection_formula_truth(node : InspectionFormula) -> Truth {
  match node {
    InspectionLeaf(_, truth) | InspectionGroup(_, _, _, _, truth, _) => truth
  }
}

///|
fn inspect_formula_group(
  operation : String,
  required : Int32,
  children : Array[Predicate],
  atoms : Array[InspectionAtom],
) -> InspectionFormula {
  let nodes = children.map(child => inspect_formula_tree(child, atoms))
  let mut lower = 0
  let mut upper = 0
  for node in nodes {
    match inspection_formula_truth(node) {
      Yes => {
        lower = lower + 1
        upper = upper + 1
      }
      Maybe => upper = upper + 1
      No => ()
    }
  }
  let truth = if lower >= required {
    Yes
  } else if upper < required {
    No
  } else {
    Maybe
  }
  InspectionGroup(operation, required, lower, upper, truth, nodes)
}

///|
fn inspect_formula_tree(
  predicate : Predicate,
  atoms : Array[InspectionAtom],
) -> InspectionFormula {
  match predicate {
    Atom(index) => InspectionLeaf(index, atoms[index].truth)
    All(children) =>
      inspect_formula_group("all", children.length(), children, atoms)
    Any(children) => inspect_formula_group("any", 1, children, atoms)
    AtLeast(required, children) =>
      inspect_formula_group("at_least", required, children, atoms)
  }
}

///|
fn inspect_model_unchecked(
  mode : String,
  model : ConstraintModel,
  predicate : Predicate,
  original : Array[Interval],
  box : Array[Interval],
  anchor : Array[Double]?,
) -> ModelInspection raise RootError {
  let dimension = model.names.length()
  let anchor = inspection_anchor(original, box, anchor, dimension)
  let at_point = anchor.map(point)
  let displacements = Array::makei(dimension, axis => {
    if box[axis].lo == box[axis].hi {
      point(0.0)
    } else {
      box[axis].sub(at_point[axis])
    }
  })
  let active = Array::make(model.constraints.length(), false)
  mark_inspection_atoms(predicate, active)
  let atoms = Array::makei(model.constraints.length(), index => {
    inspect_constraint(
      model.constraints[index],
      index,
      active[index],
      box,
      at_point,
      displacements,
    )
  })
  {
    mode,
    names: model.names.map(name => name),
    box: box.map(axis => axis),
    anchor,
    atoms,
    formula: inspect_formula_tree(predicate, atoms),
    rank: inspect_rank(atoms, dimension),
  }
}

///|
/// Diagnose a finite subbox of a square root request. A false condition rules
/// out roots in the queried box. An unknown condition proves no existence.
pub fn inspect_root_box(
  request : Request,
  box : Array[Interval],
  anchor? : Array[Double],
) -> ModelInspection raise RootError {
  validate_system(request.system)
  let model = {
    names: request.system.names,
    constraints: request.system.equations.map(polynomial => Constraint::{
      polynomial,
      allowed: point(0.0),
    }),
  }
  let predicate = All(Array::makei(model.constraints.length(), i => Atom(i)))
  inspect_model_unchecked("roots", model, predicate, request.box, box, anchor)
}

///|
/// Diagnose a finite subbox against the request's actual positive predicate.
/// An unused atom remains visible without contributing to formula or rank.
pub fn inspect_feasibility_box(
  request : FeasibilityRequest,
  box : Array[Interval],
  anchor? : Array[Double],
) -> ModelInspection raise RootError {
  let model = request.model
  let predicate = match request.formula {
    Some(predicate) => {
      validate_predicate({ model, predicate, })
      predicate
    }
    None => {
      validate_constraints(model)
      All(Array::makei(model.constraints.length(), i => Atom(i)))
    }
  }
  inspect_model_unchecked(
    "feasibility",
    model,
    predicate,
    request.box,
    box,
    anchor,
  )
}

///|
fn inspect_interval_json(value : Interval) -> Json {
  Json::array([endpoint_json(value.lo), endpoint_json(value.hi)])
}

///|
fn inspect_optional_range(value : Interval?) -> Json {
  match value {
    None => Json::null()
    Some(range) => inspect_interval_json(range)
  }
}

///|
fn inspection_direction(slope : Interval) -> String {
  if slope.lo == 0.0 && slope.hi == 0.0 {
    "flat"
  } else if slope.lo > 0.0 {
    "increasing"
  } else if slope.hi < 0.0 {
    "decreasing"
  } else if slope.lo >= 0.0 {
    "nondecreasing"
  } else if slope.hi <= 0.0 {
    "nonincreasing"
  } else {
    "undetermined"
  }
}

///|
fn inspection_domain_json(state : DomainRange) -> Json {
  Json::string(
    if state.range is None {
      "empty"
    } else if state.fully_defined {
      "fully_defined"
    } else {
      "not_proved_fully_defined"
    },
  )
}

///|
fn inspection_atom_json(atom : InspectionAtom, names : Array[String]) -> Json {
  let gradient = match atom.gradient {
    None => Json::null()
    Some(entries) =>
      Json::array(
        Array::makei(entries.length(), axis => {
          let row : Json = {
            "variable": Json::string(names[axis]),
            "slope": inspect_interval_json(entries[axis]),
            "direction": Json::string(inspection_direction(entries[axis])),
          }
          row
        }),
      )
  }
  let dependencies : Array[Json] = []
  for axis in 0..<names.length() {
    if atom.dependencies[axis] {
      dependencies.push(Json::string(names[axis]))
    }
  }
  {
    "index": Json::number(atom.index.to_double()),
    "active": Json::boolean(atom.active),
    "dependencies": Json::array(dependencies),
    "allowed": inspect_interval_json(atom.allowed),
    "domain": inspection_domain_json(atom.natural),
    "smooth": Json::boolean(atom.gradient is Some(_)),
    "natural_range": inspect_optional_range(atom.natural.range),
    "centered_range": inspect_optional_range(atom.centered),
    "range": inspect_optional_range(atom.range),
    "gradient": gradient,
    "truth": truth_json(atom.truth),
    "reason": Json::string(atom.reason),
  }
}

///|
fn inspection_formula_json(formula : InspectionFormula) -> Json {
  match formula {
    InspectionLeaf(index, truth) =>
      { "atom": Json::number(index.to_double()), "truth": truth_json(truth) }
    InspectionGroup(operation, required, lower, upper, truth, children) =>
      {
        "operator": Json::string(operation),
        "required": Json::number(required.to_double()),
        "certain_children": Json::number(lower.to_double()),
        "possible_children": Json::number(upper.to_double()),
        "truth": truth_json(truth),
        "children": Json::array(children.map(inspection_formula_json)),
      }
  }
}

///|
fn inspection_axis_json(inspection : ModelInspection, axis : Int32) -> Json {
  let active : Array[Json] = []
  let inactive : Array[Json] = []
  for atom in inspection.atoms {
    if atom.dependencies[axis] {
      let index = Json::number(atom.index.to_double())
      if atom.active {
        active.push(index)
      } else {
        inactive.push(index)
      }
    }
  }
  let domain = inspection.box[axis]
  {
    "variable": Json::string(inspection.names[axis]),
    "bounds": inspect_interval_json(domain),
    "fixed": Json::boolean(domain.lo == domain.hi),
    "used_by_active_formula": Json::boolean(!active.is_empty()),
    "active_atoms": Json::array(active),
    "inactive_atoms": Json::array(inactive),
  }
}

///|
fn encode_model_inspection(value : ModelInspection) -> Json {
  {
    "version": 1,
    "kind": "rootcover.model_inspection",
    "scope": "query_box_only",
    "mode": Json::string(value.mode),
    "variables": Json::array(value.names.map(Json::string)),
    "box": box_json(value.box),
    "anchor": Json::array(value.anchor.map(x => Json::number(x))),
    "truth": truth_json(inspection_formula_truth(value.formula)),
    "atoms": Json::array(
      value.atoms.map(atom => inspection_atom_json(atom, value.names)),
    ),
    "axes": Json::array(
      Array::makei(value.names.length(), axis => {
        inspection_axis_json(value, axis)
      }),
    ),
    "formula": inspection_formula_json(value.formula),
    "rank": inspect_rank_json(value.rank, value.names),
  }
}

///|
fn read_inspection_query(
  source : String,
  original : Array[Interval],
) -> (Array[Interval], Array[Double]?) raise RootError {
  guard source.length() <= 16384 else {
    raise Invalid("inspection query exceeds 16 Ki UTF-16 units")
  }
  let object = j_document(source)
  j_only(object, ["version", "box", "anchor"])
  guard j_integer(j_required(object, "version"), 1) == 1 else {
    raise Invalid("unsupported inspection query version")
  }
  let box = match object.get("box") {
    None => original
    Some(value) => {
      let axes = j_array(value)
      guard axes.length() == original.length() else {
        raise Invalid("inspection box dimension mismatch")
      }
      axes.map(axis => {
        let endpoints = j_array(axis)
        guard endpoints.length() == 2 else {
          raise Invalid(
            "each inspection interval requires two finite endpoints",
          )
        }
        interval(j_number(endpoints[0]), j_number(endpoints[1]))
      })
    }
  }
  let anchor = match object.get("anchor") {
    None => None
    Some(value) => {
      let coordinates = j_array(value)
      guard coordinates.length() == original.length() else {
        raise Invalid("inspection anchor dimension mismatch")
      }
      Some(coordinates.map(j_number))
    }
  }
  (box, anchor)
}

///|
/// Query a model without running the contractor, search queue, or root solver.
/// The original request and optional subbox are fully validated first.
pub fn inspect_model_json(
  source : String,
  query : String,
) -> String raise RootError {
  let model = j_document(source)
  let inspection = match request_mode(model) {
    "roots" => {
      let request = decode_root_object(model)
      let (box, anchor) = read_inspection_query(query, request.box)
      inspect_root_box(request, box, anchor?)
    }
    "feasibility" => {
      let request = decode_feasibility_object(model)
      let (box, anchor) = read_inspection_query(query, request.box)
      inspect_feasibility_box(request, box, anchor?)
    }
    _ => raise Invalid("unsupported mode; use roots or feasibility")
  }
  encode_model_inspection(inspection).stringify()
}
