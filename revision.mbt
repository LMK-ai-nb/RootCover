///|
/// Direction is relative to the two verified source models.
priv enum RevisionSide {
  Before
  After
}

///|
priv enum RevisionFinding {
  StillFeasible
  NowExcluded
  NewlyFeasible
  UndecidedChange(String)
}

///|
priv struct RevisionWork {
  side : RevisionSide
  source_index : Int32
  box : Array[Interval]
  depth : Int32
}

///|
priv struct RevisionCell {
  work : RevisionWork
  finding : RevisionFinding
}

///|
priv struct RevisionWindow {
  focus : Array[Interval]
  options : Options
  max_source_cells : Int32
}

///|
fn revision_intersection(
  left : Array[Interval],
  right : Array[Interval],
) -> Array[Interval]? {
  let clipped : Array[Interval] = []
  for i in 0..<left.length() {
    match left[i].intersection(right[i]) {
      None => return None
      Some(bounds) => clipped.push(bounds)
    }
  }
  Some(clipped)
}

///|
fn revision_focus(
  before : FeasibilityRequest,
  after : FeasibilityRequest,
  requested : Json?,
) -> Array[Interval] raise RootError {
  let names = before.model.names
  guard names == after.model.names else {
    raise Invalid("revision requires identical ordered variable names")
  }
  let common = match revision_intersection(before.box, after.box) {
    Some(box) => box
    None => raise Invalid("the recorded initial domains do not intersect")
  }
  match requested {
    None => common
    Some(value) => {
      let focus = j_array(value).map(pair => {
        let ends = j_array(pair)
        guard ends.length() == 2 else {
          raise Invalid("each revision focus interval requires two endpoints")
        }
        interval(j_number(ends[0]), j_number(ends[1]))
      })
      check_box(focus, names.length())
      guard revision_intersection(focus, common) is Some(clipped) &&
        clipped == focus else {
        raise Invalid("revision focus must be inside both recorded domains")
      }
      focus
    }
  }
}

///|
fn revision_window(
  before : FeasibilityRequest,
  after : FeasibilityRequest,
  source : String,
) -> RevisionWindow raise RootError {
  let o = j_document(source)
  j_only(o, [
    "version", "focus", "tolerance", "max_assessments", "max_depth", "max_source_cells",
  ])
  guard j_integer(j_required(o, "version"), 1) == 1 else {
    raise Invalid("unsupported revision query version")
  }
  let options = {
    tolerance: match o.get("tolerance") {
      Some(value) => j_number(value)
      None => before.options.tolerance.max(after.options.tolerance)
    },
    max_assessments: match o.get("max_assessments") {
      Some(value) => j_integer(value, 4096)
      None => 512
    },
    max_depth: match o.get("max_depth") {
      Some(value) => j_integer(value, 40)
      None => 12
    },
  }
  validate_options(options)
  let max_source_cells = match o.get("max_source_cells") {
    Some(value) => j_integer(value, 8192)
    None => 4096
  }
  guard max_source_cells > 0 else {
    raise Invalid("revision source cell limit must be positive")
  }
  {
    focus: revision_focus(before, after, o.get("focus")),
    options,
    max_source_cells,
  }
}

///|
fn revision_source_boxes(
  session : PavingSession,
  focus : Array[Interval],
  side : RevisionSide,
) -> Array[RevisionWork] {
  let confirmed = match session.request.formula {
    None => session.inside.map(cell => cell.box)
    Some(_) => session.formula_inside.map(cell => cell.box)
  }
  let work : Array[RevisionWork] = []
  for i in 0..<confirmed.length() {
    if revision_intersection(confirmed[i], focus) is Some(box) {
      work.push({ side, source_index: i, box, depth: 0, })
    }
  }
  work
}

///|
fn revision_truth(
  target : FeasibilityRequest,
  box : Array[Interval],
) -> Truth raise RootError {
  match target.formula {
    None =>
      match classify_unchecked(target.model, box) {
        Inside(_) => Yes
        Outside(_) => No
        Indeterminate => Maybe
      }
    Some(predicate) =>
      predicate_state_unchecked({ model: target.model, predicate, }, box).truth
  }
}

///|
/// Both directions are seeded alternately so a large earlier archive cannot
/// consume the entire work budget before the revised model is examined.
fn revision_worklist(
  old_cells : Array[RevisionWork],
  new_cells : Array[RevisionWork],
) -> Array[RevisionWork] {
  let work : Array[RevisionWork] = []
  for i in 0..<old_cells.length().max(new_cells.length()) {
    if i < old_cells.length() {
      work.push(old_cells[i])
    }
    if i < new_cells.length() {
      work.push(new_cells[i])
    }
  }
  work
}

///|
fn revision_cells(
  before : FeasibilityRequest,
  after : FeasibilityRequest,
  queue : Array[RevisionWork],
  options : Options,
) -> (Array[RevisionCell], Int32, Int32) raise RootError {
  let result : Array[RevisionCell] = []
  let search = default_search()
  let mut assessments = 0
  let mut splits = 0
  while assessments < queue.length() && assessments < options.max_assessments {
    let work = queue[assessments]
    assessments += 1
    let target = match work.side {
      Before => after
      After => before
    }
    let finding = match revision_truth(target, work.box) {
      Yes => StillFeasible
      No =>
        match work.side {
          Before => NowExcluded
          After => NewlyFeasible
        }
      Maybe if precision_met(work.box, options, search) =>
        UndecidedChange("resolution")
      Maybe if work.depth >= options.max_depth => UndecidedChange("depth")
      Maybe =>
        match split_with_policy(work.box, options, search, []) {
          None => UndecidedChange("representation")
          Some((left, right)) => {
            let depth = work.depth + 1
            queue.push({ ..work, box: left, depth, })
            queue.push({ ..work, box: right, depth, })
            splits += 1
            continue
          }
        }
    }
    result.push({ work, finding, })
  }
  for i in assessments..<queue.length() {
    result.push({ work: queue[i], finding: UndecidedChange("budget"), })
  }
  (result, assessments, splits)
}

///|
fn revision_side_json(side : RevisionSide) -> String {
  match side {
    Before => "before"
    After => "after"
  }
}

///|
fn revision_cell_json(c : RevisionCell) -> Json {
  let (status, reason) : (String, Json) = match c.finding {
    StillFeasible => ("retained", Json::null())
    NowExcluded => ("removed", Json::null())
    NewlyFeasible => ("added", Json::null())
    UndecidedChange(reason) => ("unknown", Json::string(reason))
  }
  {
    "side": Json::string(revision_side_json(c.work.side)),
    "source_index": Json::number(c.work.source_index.to_double()),
    "depth": Json::number(c.work.depth.to_double()),
    "box": box_json(c.work.box),
    "status": Json::string(status),
    "reason": reason,
  }
}

///|
fn revision_counts(cells : Array[RevisionCell], side : RevisionSide) -> Json {
  let mut retained = 0
  let mut removed = 0
  let mut added = 0
  let mut unresolved = 0
  let mut pending = 0
  for cell in cells {
    match (cell.work.side, side) {
      (Before, After) | (After, Before) => continue
      _ => ()
    }
    match cell.finding {
      StillFeasible => retained += 1
      NowExcluded => removed += 1
      NewlyFeasible => added += 1
      UndecidedChange("budget") => pending += 1
      UndecidedChange(_) => unresolved += 1
    }
  }
  {
    "retained": Json::number(retained.to_double()),
    "removed": Json::number(removed.to_double()),
    "added": Json::number(added.to_double()),
    "unresolved": Json::number(unresolved.to_double()),
    "pending": Json::number(pending.to_double()),
  }
}

///|
/// Compare certified cells from two verified feasibility checkpoints on a common
/// domain. Only the source inner cells are visited, and a switched classification
/// needs a whole-box proof from the other model. Uncovered areas and exact set
/// equality are outside this operation's scope.
pub fn compare_checkpoints_json(
  before_source : String,
  after_source : String,
  query_source : String,
) -> String raise RootError {
  let before = restore_paving_session(before_source)
  let after = restore_paving_session(after_source)
  let config = revision_window(before.request, after.request, query_source)
  let older = revision_source_boxes(before, config.focus, Before)
  let newer = revision_source_boxes(after, config.focus, After)
  guard older.length() + newer.length() <= config.max_source_cells else {
    raise Invalid(
      "revision contains too many certified source cells; narrow focus",
    )
  }
  let (cells, assessments, splits) = revision_cells(
    before.request,
    after.request,
    revision_worklist(older, newer),
    config.options,
  )
  let output : Json = {
    "version": 1,
    "kind": "rootcover.checkpoint_comparison",
    "scope": "verified_inner_cells_in_common_domain",
    "variables": Json::array(before.request.model.names.map(Json::string)),
    "focus": box_json(config.focus),
    "before_source_cells": Json::number(older.length().to_double()),
    "after_source_cells": Json::number(newer.length().to_double()),
    "before_counts": revision_counts(cells, Before),
    "after_counts": revision_counts(cells, After),
    "assessments": Json::number(assessments.to_double()),
    "splits": Json::number(splits.to_double()),
    "budget_exhausted": Json::boolean(
      cells.any(cell => cell.finding is UndecidedChange("budget")),
    ),
    "all_source_cells_classified": Json::boolean(
      cells.all(cell => !(cell.finding is UndecidedChange(_))),
    ),
    "cells": Json::array(cells.map(revision_cell_json)),
  }
  output.stringify()
}
