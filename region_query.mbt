///|
/// Axis-aligned queries against a feasible-set search whose evidence has been
/// computed by the solver or replayed from a checkpoint. Axis indices are
/// zero-based in the original request's variable order.
pub(all) struct RegionQuery {
  focus : Array[Interval]?
  axes : Array[Int32]
  points : Array[Array[Double]]
  boxes : Array[Array[Interval]]
  max_box_checks : Int32
}

///|
pub(all) enum RegionQueryStatus {
  RegionFeasible
  RegionExcluded
  RegionUnknown
  RegionOutOfScope
}

///|
pub(all) enum RegionQueryReason {
  CoveredByInnerCell
  CoveredByInnerUnion
  DisjointFromOuterCover
  IncompleteEvidence
  OutsideFocus
  BoxCheckLimit
  FragmentLimit
}

///|
pub(all) struct RegionClassification {
  status : RegionQueryStatus
  reason : RegionQueryReason
  has_inner_witness : Bool
}

///|
/// A connected excluded component in the selected axis range. Endpoints at an
/// outer-cover boundary are open, including when the outer cover is a point.
pub(all) struct ProjectionGap {
  interval : Interval
  includes_lo : Bool
  includes_hi : Bool
}

///|
pub(all) struct AxisProjection {
  axis : Int32
  inner : Array[Interval]
  outer : Array[Interval]
  excluded : Array[ProjectionGap]
  feasible_length_lower : Double
  feasible_length_upper : Double
}

///|
pub(all) struct RegionQueryResult {
  variables : Array[String]
  initial_box : Array[Interval]
  focus : Array[Interval]?
  assessed_boxes : Int32
  complete : Bool
  inner_boxes : Int32
  unresolved_boxes : Int32
  projections : Array[AxisProjection]
  points : Array[RegionClassification]
  boxes : Array[RegionClassification]
  box_checks : Int32
}

///|
const REGION_DEFAULT_BOX_CHECKS : Int32 = 250000

///|
const REGION_MAX_BOX_CHECKS : Int32 = 1000000

///|
const REGION_MAX_BOXES : Int32 = 128

///|
const REGION_MAX_POINTS : Int32 = 256

///|
const REGION_MAX_FRAGMENTS : Int32 = 2048

///|
priv struct RegionCover {
  inner : Array[Array[Interval]]
  unresolved : Array[Array[Interval]]
}

///|
priv struct RegionCheckBudget {
  limit : Int32
  mut used : Int32
}

///|
fn RegionCheckBudget::take(self : RegionCheckBudget) -> Bool {
  if self.used >= self.limit {
    false
  } else {
    self.used = self.used + 1
    true
  }
}

///|
fn region_validate_query(
  query : RegionQuery,
  n : Int32,
) -> Unit raise RootError {
  guard query.max_box_checks >= 1 &&
    query.max_box_checks <= REGION_MAX_BOX_CHECKS else {
    raise Invalid("query box check limit must be in 1..1000000")
  }
  guard query.axes.length() + query.points.length() + query.boxes.length() > 0 else {
    raise Invalid("query needs at least one projection, point or box")
  }
  guard query.axes.length() <= n else {
    raise Invalid("too many projection axes")
  }
  guard query.points.length() <= REGION_MAX_POINTS &&
    query.boxes.length() <= REGION_MAX_BOXES else {
    raise Invalid("query exceeds 256 points or 128 boxes")
  }
  let seen = Array::make(n, false)
  for axis in query.axes {
    guard axis >= 0 && axis < n else {
      raise Invalid("projection axis is out of bounds")
    }
    guard !seen[axis] else { raise Invalid("duplicate projection axis") }
    seen[axis] = true
  }
  if query.focus is Some(box) {
    check_box(box, n)
  }
  for coordinates in query.points {
    guard coordinates.length() == n &&
      coordinates.all(x => !x.is_nan() && !x.is_inf()) else {
      raise Invalid("query points need one finite coordinate per variable")
    }
  }
  for box in query.boxes {
    check_box(box, n)
  }
}

///|
fn region_clip(
  box : Array[Interval],
  focus : Array[Interval],
) -> Array[Interval]? {
  let clipped = []
  for i in 0..<box.length() {
    match box[i].intersection(focus[i]) {
      Some(axis) => clipped.push(axis)
      None => return None
    }
  }
  Some(clipped)
}

///|
fn region_subset(box : Array[Interval], other : Array[Interval]) -> Bool {
  for i in 0..<box.length() {
    if box[i].lo < other[i].lo || box[i].hi > other[i].hi {
      return false
    }
  }
  true
}

///|
fn region_intersects(box : Array[Interval], other : Array[Interval]) -> Bool {
  for i in 0..<box.length() {
    if box[i].hi < other[i].lo || other[i].hi < box[i].lo {
      return false
    }
  }
  true
}

///|
fn region_focus_cover(
  session : PavingSession,
  focus : Array[Interval],
) -> RegionCover {
  let inner = []
  for cell in session.inside {
    if region_clip(cell.box, focus) is Some(box) {
      inner.push(box)
    }
  }
  for cell in session.formula_inside {
    if region_clip(cell.box, focus) is Some(box) {
      inner.push(box)
    }
  }
  let unresolved = []
  for cell in session.unknown {
    if region_clip(cell.box, focus) is Some(box) {
      unresolved.push(box)
    }
  }
  for cell in session.queue.pending() {
    let (box, _) = cell
    if region_clip(box, focus) is Some(clipped) {
      unresolved.push(clipped)
    }
  }
  { inner, unresolved, }
}

///|
fn region_interval_order(a : Interval, b : Interval) -> Int32 {
  if a.lo < b.lo {
    -1
  } else if a.lo > b.lo {
    1
  } else if a.hi < b.hi {
    -1
  } else if a.hi > b.hi {
    1
  } else {
    0
  }
}

///|
fn region_union(spans : Array[Interval]) -> Array[Interval] {
  spans.sort_by(region_interval_order)
  let result : Array[Interval] = []
  for span in spans {
    let last = result.length() - 1
    if last >= 0 && span.lo <= result[last].hi {
      result[last] = { lo: result[last].lo, hi: result[last].hi.max(span.hi), }
    } else {
      result.push(span)
    }
  }
  result
}

///|
fn region_projection_gaps(
  scope : Interval,
  outer : Array[Interval],
) -> Array[ProjectionGap] {
  let result = []
  let mut cursor = scope.lo
  let mut includes_cursor = true
  for span in outer {
    if cursor < span.lo {
      result.push({
        interval: { lo: cursor, hi: span.lo, },
        includes_lo: includes_cursor,
        includes_hi: false,
      })
    }
    cursor = span.hi
    includes_cursor = false
  }
  if cursor < scope.hi || includes_cursor {
    result.push({
      interval: { lo: cursor, hi: scope.hi, },
      includes_lo: includes_cursor,
      includes_hi: true,
    })
  }
  result
}

///|
fn region_measure(spans : Array[Interval], lower~ : Bool) -> Double {
  let mut total = 0.0
  for span in spans {
    if span.lo == span.hi {
      continue
    }
    let width = span.hi - span.lo
    total = if lower {
      next_down(total + next_down(width).max(0.0)).max(0.0)
    } else {
      next_up(total + next_up(width))
    }
  }
  total
}

///|
fn region_axis_projection(
  axis : Int32,
  focus : Interval,
  cover : RegionCover,
) -> AxisProjection {
  let inner = region_union(cover.inner.map(box => box[axis]))
  let outer_candidates = inner.map(span => span)
  for box in cover.unresolved {
    outer_candidates.push(box[axis])
  }
  let outer = region_union(outer_candidates)
  {
    axis,
    inner,
    outer,
    excluded: region_projection_gaps(focus, outer),
    feasible_length_lower: region_measure(inner, lower=true),
    feasible_length_upper: region_measure(outer, lower=false).min(
      region_measure([focus], lower=false),
    ),
  }
}

///|
/// Half-open fragments allow exact subtraction of closed certified cells.
/// Keeping endpoint flags is necessary for lower-dimensional slices and for
/// adjacent closed cells to cover a joint face without creating a false gap.
fn region_closed_face(axis : Interval) -> ProjectionGap {
  { interval: axis, includes_lo: true, includes_hi: true, }
}

///|
fn ProjectionGap::nonempty(self : ProjectionGap) -> Bool {
  self.interval.lo < self.interval.hi ||
  (self.interval.lo == self.interval.hi && self.includes_lo && self.includes_hi)
}

///|
fn ProjectionGap::clip(self : ProjectionGap, axis : Interval) -> ProjectionGap? {
  match self.interval.intersection(axis) {
    None => None
    Some(common) => {
      let result = {
        interval: common,
        includes_lo: common.lo != self.interval.lo || self.includes_lo,
        includes_hi: common.hi != self.interval.hi || self.includes_hi,
      }
      if result.nonempty() {
        Some(result)
      } else {
        None
      }
    }
  }
}

///|
fn region_fragment_intersection(
  fragment : Array[ProjectionGap],
  covered : Array[Interval],
) -> Array[ProjectionGap]? {
  let common = []
  for i in 0..<fragment.length() {
    match fragment[i].clip(covered[i]) {
      None => return None
      Some(axis) => common.push(axis)
    }
  }
  Some(common)
}

///|
fn region_subtract_fragment(
  fragment : Array[ProjectionGap],
  covered : Array[Interval],
  result : Array[Array[ProjectionGap]],
) -> Unit {
  guard region_fragment_intersection(fragment, covered) is Some(common) else {
    result.push(fragment)
    return
  }
  let prefix = fragment.map(axis => axis)
  for i in 0..<fragment.length() {
    let original = fragment[i]
    let overlap = common[i]
    let left = {
      interval: { lo: original.interval.lo, hi: overlap.interval.lo, },
      includes_lo: original.includes_lo,
      includes_hi: !overlap.includes_lo,
    }
    let right = {
      interval: { lo: overlap.interval.hi, hi: original.interval.hi, },
      includes_lo: !overlap.includes_hi,
      includes_hi: original.includes_hi,
    }
    if left.nonempty() {
      let part = prefix.map(axis => axis)
      part[i] = left
      result.push(part)
    }
    if right.nonempty() {
      let part = prefix.map(axis => axis)
      part[i] = right
      result.push(part)
    }
    prefix[i] = overlap
  }
}

///|
fn region_cover_reason(
  box : Array[Interval],
  candidates : Array[Array[Interval]],
  budget : RegionCheckBudget,
) -> RegionQueryReason {
  let mut remaining = [box.map(region_closed_face)]
  for covered in candidates {
    let next = []
    for fragment in remaining {
      if !budget.take() {
        return BoxCheckLimit
      }
      region_subtract_fragment(fragment, covered, next)
      if next.length() > REGION_MAX_FRAGMENTS {
        return FragmentLimit
      }
    }
    if next.is_empty() {
      return CoveredByInnerUnion
    }
    remaining = next
  }
  IncompleteEvidence
}

///|
fn region_classify(
  box : Array[Interval],
  focus : Array[Interval],
  cover : RegionCover,
  budget : RegionCheckBudget,
) -> RegionClassification {
  if !region_subset(box, focus) {
    return {
      status: RegionOutOfScope,
      reason: OutsideFocus,
      has_inner_witness: false,
    }
  }
  let touching = []
  for inner in cover.inner {
    if !budget.take() {
      return {
        status: RegionUnknown,
        reason: BoxCheckLimit,
        has_inner_witness: !touching.is_empty(),
      }
    }
    if region_subset(box, inner) {
      return {
        status: RegionFeasible,
        reason: CoveredByInnerCell,
        has_inner_witness: true,
      }
    }
    if region_intersects(box, inner) {
      touching.push(inner)
    }
  }
  if !touching.is_empty() {
    let reason = region_cover_reason(box, touching, budget)
    return {
      status: match reason {
        CoveredByInnerUnion => RegionFeasible
        _ => RegionUnknown
      },
      reason,
      has_inner_witness: true,
    }
  }
  for outer in cover.unresolved {
    if !budget.take() {
      return {
        status: RegionUnknown,
        reason: BoxCheckLimit,
        has_inner_witness: false,
      }
    }
    if region_intersects(box, outer) {
      return {
        status: RegionUnknown,
        reason: IncompleteEvidence,
        has_inner_witness: false,
      }
    }
  }
  {
    status: RegionExcluded,
    reason: DisjointFromOuterCover,
    has_inner_witness: false,
  }
}

///|
fn region_empty_focus_row() -> RegionClassification {
  { status: RegionOutOfScope, reason: OutsideFocus, has_inner_witness: false, }
}

///|
/// Query a verified snapshot. The inner union is sufficient for feasibility;
/// non-intersection with the outer union is sufficient for exclusion. Work
/// exhaustion, partial intersection and boundary uncertainty remain unknown.
pub fn PavingSession::query_region(
  self : PavingSession,
  query : RegionQuery,
) -> RegionQueryResult raise RootError {
  let variables = self.request.model.names.map(name => name)
  region_validate_query(query, variables.length())
  let initial_box = self.request.box.map(axis => axis)
  let focus = match query.focus {
    None => Some(initial_box.map(axis => axis))
    Some(box) => region_clip(box, initial_box)
  }
  let complete = self.unknown.is_empty() && self.queue.empty()
  guard focus is Some(scope) else {
    return {
      variables,
      initial_box,
      focus,
      assessed_boxes: self.assessments,
      complete,
      inner_boxes: 0,
      unresolved_boxes: 0,
      projections: query.axes.map(axis => {
        axis,
        inner: [],
        outer: [],
        excluded: [],
        feasible_length_lower: 0.0,
        feasible_length_upper: 0.0,
      }),
      points: query.points.map(_ => region_empty_focus_row()),
      boxes: query.boxes.map(_ => region_empty_focus_row()),
      box_checks: 0,
    }
  }
  let cover = region_focus_cover(self, scope)
  let budget = { limit: query.max_box_checks, used: 0, }
  let points = query.points.map(coordinates => {
    region_classify(coordinates.map(point), scope, cover, budget)
  })
  let boxes = query.boxes.map(box => region_classify(box, scope, cover, budget))
  {
    variables,
    initial_box,
    focus,
    assessed_boxes: self.assessments,
    complete,
    inner_boxes: cover.inner.length(),
    unresolved_boxes: cover.unresolved.length(),
    projections: query.axes.map(axis => {
      region_axis_projection(axis, scope[axis], cover)
    }),
    points,
    boxes,
    box_checks: budget.used,
  }
}
