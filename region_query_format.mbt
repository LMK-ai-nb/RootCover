///|
fn region_query_box(value : Json, n : Int32) -> Array[Interval] raise RootError {
  let raw = j_array(value)
  guard raw.length() == n else {
    raise Invalid("query box dimension must equal the number of variables")
  }
  raw.map(axis => {
    let endpoints = j_array(axis)
    guard endpoints.length() == 2 else {
      raise Invalid("query interval requires two finite endpoints")
    }
    interval(j_number(endpoints[0]), j_number(endpoints[1]))
  })
}

///|
fn region_read_query(
  object : Map[String, Json],
  variables : Array[String],
) -> RegionQuery raise RootError {
  j_only(object, [
    "version", "focus", "project", "points", "boxes", "max_box_checks",
  ])
  guard j_integer(j_required(object, "version"), 1) == 1 else {
    raise Invalid("unsupported checkpoint query version")
  }
  let n = variables.length()
  let focus = match object.get("focus") {
    None => None
    Some(value) => Some(region_query_box(value, n))
  }
  let axes = match object.get("project") {
    None => []
    Some(value) => {
      let raw = j_array(value)
      guard raw.length() <= n else { raise Invalid("too many projection axes") }
      raw.map(axis => {
        let name = j_text(axis)
        for i in 0..<n {
          if variables[i] == name {
            return i
          }
        }
        raise Invalid("unknown projection variable: " + name)
      })
    }
  }
  let points = match object.get("points") {
    None => []
    Some(value) => {
      let raw = j_array(value)
      guard raw.length() <= REGION_MAX_POINTS else {
        raise Invalid("query exceeds 256 points")
      }
      raw.map(point => {
        let coordinates = j_array(point)
        guard coordinates.length() == n else {
          raise Invalid("query points need one coordinate per variable")
        }
        coordinates.map(j_number)
      })
    }
  }
  let boxes = match object.get("boxes") {
    None => []
    Some(value) => {
      let raw = j_array(value)
      guard raw.length() <= REGION_MAX_BOXES else {
        raise Invalid("query exceeds 128 boxes")
      }
      raw.map(box => region_query_box(box, n))
    }
  }
  let max_box_checks = match object.get("max_box_checks") {
    None => REGION_DEFAULT_BOX_CHECKS
    Some(value) => j_integer(value, REGION_MAX_BOX_CHECKS)
  }
  { focus, axes, points, boxes, max_box_checks, }
}

///|
fn region_query_status_json(status : RegionQueryStatus) -> Json {
  Json::string(
    match status {
      RegionFeasible => "feasible"
      RegionExcluded => "excluded"
      RegionUnknown => "unknown"
      RegionOutOfScope => "out_of_scope"
    },
  )
}

///|
fn region_query_reason_json(reason : RegionQueryReason) -> Json {
  Json::string(
    match reason {
      CoveredByInnerCell => "covered_by_inner_cell"
      CoveredByInnerUnion => "covered_by_inner_union"
      DisjointFromOuterCover => "disjoint_from_outer_cover"
      IncompleteEvidence => "incomplete_evidence"
      OutsideFocus => "outside_focus"
      BoxCheckLimit => "box_check_limit"
      FragmentLimit => "fragment_limit"
    },
  )
}

///|
fn region_query_classification_json(row : RegionClassification) -> Json {
  {
    "status": region_query_status_json(row.status),
    "reason": region_query_reason_json(row.reason),
    "has_inner_witness": Json::boolean(row.has_inner_witness),
  }
}

///|
fn region_interval_json(span : Interval) -> Json {
  Json::array([endpoint_json(span.lo), endpoint_json(span.hi)])
}

///|
fn region_projection_json(
  projection : AxisProjection,
  variables : Array[String],
) -> Json {
  let gaps = projection.excluded.map(gap => {
    let value : Json = {
      "interval": region_interval_json(gap.interval),
      "includes_lo": Json::boolean(gap.includes_lo),
      "includes_hi": Json::boolean(gap.includes_hi),
    }
    value
  })
  {
    "variable": Json::string(variables[projection.axis]),
    "inner": Json::array(projection.inner.map(region_interval_json)),
    "outer": Json::array(projection.outer.map(region_interval_json)),
    "excluded": Json::array(gaps),
    "feasible_length": {
      "lower": endpoint_json(projection.feasible_length_lower),
      "upper": endpoint_json(projection.feasible_length_upper),
    },
  }
}

///|
fn region_query_result_json(result : RegionQueryResult) -> Json {
  {
    "version": 1,
    "mode": "checkpoint_query",
    "coverage": "verified_checkpoint",
    "variables": Json::array(result.variables.map(Json::string)),
    "initial_box": box_json(result.initial_box),
    "focus": match result.focus {
      None => Json::null()
      Some(box) => box_json(box)
    },
    "trace": {
      "assessments": Json::number(result.assessed_boxes.to_double()),
      "complete": Json::boolean(result.complete),
      "focus_inner_boxes": Json::number(result.inner_boxes.to_double()),
      "focus_unresolved_boxes": Json::number(
        result.unresolved_boxes.to_double(),
      ),
    },
    "projections": Json::array(
      result.projections.map(projection => {
        region_projection_json(projection, result.variables)
      }),
    ),
    "points": Json::array(result.points.map(region_query_classification_json)),
    "boxes": Json::array(result.boxes.map(region_query_classification_json)),
    "box_checks": Json::number(result.box_checks.to_double()),
  }
}

///|
/// Replay a checkpoint before interpreting its feasible-set results. The query
/// is independent of CLI or browser state. Focus clips to the model domain;
/// projections use variable names, while point and box coordinates follow
/// the original request's order.
pub fn query_checkpoint_json(
  checkpoint : String,
  query : String,
) -> String raise RootError {
  let object = j_document(query)
  let restored = restore_paving_session(checkpoint)
  let request = region_read_query(object, restored.request.model.names)
  let result = restored.query_region(request)
  region_query_result_json(result).stringify()
}
