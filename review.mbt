///|
let review_report_limit : Int32 = 16 * 1024 * 1024

///|
let review_request_limit : Int32 = 40 * 1024 * 1024

///|
priv struct ArchivedResult {
  data : Map[String, Json]
  raw_request : String?
  decoded_request : Json?
}

///|
fn review_report_document(source : String) -> Json raise RootError {
  guard source.length() <= review_report_limit else {
    raise Invalid("review report exceeds 16 Mi UTF-16 units")
  }
  j_parse(source, "invalid review report JSON, duplicate key or nesting limit")
}

///|
/// The workbenches put the result next to the actual input. The CLI writes the
/// result directly and can attach request text in --echo-request mode.
fn review_archive(value : Json) -> ArchivedResult raise RootError {
  let envelope = j_object(value)
  let raw_request = match envelope.get("request_source") {
    None => None
    Some(v) => Some(j_text(v))
  }
  let decoded_request = envelope.get("request")
  let data = match envelope.get("result") {
    Some(result) => {
      j_only(envelope, ["result", "request_source", "request"])
      j_object(result)
    }
    None => {
      let data = Map([])
      for name, field in envelope {
        if name != "request" &&
          name != "request_source" &&
          name != "request_sha256" {
          data[name] = field
        }
      }
      data
    }
  }
  { data, raw_request, decoded_request, }
}

///|
fn review_request_agrees(
  archived : ArchivedResult,
  request_source : String,
) -> Bool raise RootError {
  if archived.raw_request is Some(source) && source != request_source {
    return false
  }
  match archived.decoded_request {
    Some(model) => model == Json::object(j_document(request_source))
    None => true
  }
}

///|
fn review_pointer_key(name : String) -> String {
  name.replace_all(old="~", new="~0").replace_all(old="/", new="~1")
}

///|
/// Return the first structured mismatch without echoing a potentially large
/// proof or amount of private model data into the diagnostic.
fn review_first_difference(
  expected : Json,
  actual : Json,
  path : String,
) -> String? {
  match (expected, actual) {
    (Object(a), Object(b)) => {
      for key, value in a {
        let at = path + "/" + review_pointer_key(key)
        match b.get(key) {
          None => return Some(at)
          Some(other) =>
            if review_first_difference(value, other, at) is Some(found) {
              return Some(found)
            }
        }
      }
      for key, _ in b {
        if !a.contains(key) {
          return Some(path + "/" + review_pointer_key(key))
        }
      }
      None
    }
    (Array(a), Array(b)) => {
      if a.length() != b.length() {
        return Some(path)
      }
      for i in 0..<a.length() {
        if review_first_difference(a[i], b[i], path + "/" + i.to_string())
          is Some(found) {
          return Some(found)
        }
      }
      None
    }
    _ => if expected == actual { None } else { Some(path) }
  }
}

///|
fn review_without_replay_counters(data : Map[String, Json]) -> Json {
  let output = Map([])
  for key, entry in data {
    if key == "session" && entry is Object(session) {
      let comparable = Map([])
      for name, field in session {
        if name != "replayed_events" && name != "replayed_leaf_checks" {
          comparable[name] = field
        }
      }
      output[key] = Json::object(comparable)
    } else {
      output[key] = entry
    }
  }
  Json::object(output)
}

///|
fn review_check_result(
  kind : String,
  difference : String?,
  request_bound : Bool,
  description : String,
) -> String {
  let (status, path) = match difference {
    None => ("verified", Json::null())
    Some(at) => ("mismatch", Json::string(at))
  }
  let result : Json = {
    "version": 1,
    "kind": Json::string(kind),
    "status": Json::string(status),
    "difference": path,
    "report_embeds_input": Json::boolean(request_bound),
    "scope": Json::string(description),
  }
  result.stringify()
}

///|
/// Restore a coverage trace and check that a saved report agrees with the
/// restored boxes, counts, proof fields and actual input. Restoration counters
/// describe how the report was obtained, so they are excluded from equality.
pub fn audit_checkpoint_report_json(
  checkpoint : String,
  report : String,
) -> String raise RootError {
  let session = restore_paving_session(checkpoint)
  let archive = review_archive(review_report_document(report))
  let actual = review_without_replay_counters(archive.data)
  let expected = review_without_replay_counters(
    j_object(session.session_result()),
  )
  let difference = if !review_request_agrees(archive, session.source) {
    Some("/request_source")
  } else {
    review_first_difference(expected, actual, "/result")
  }
  review_check_result(
    "rootcover.checkpoint_report_audit",
    difference,
    archive.raw_request is Some(_) || archive.decoded_request is Some(_),
    "covering_trace_replayed_and_report_compared",
  )
}

///|
/// Repeat this version's deterministic search. This checks complete result
/// reproducibility including statistics. Root witness replay has a separate
/// entry point and does not require rerunning the search.
pub fn verify_solve_replay_json(
  request : String,
  report : String,
) -> String raise RootError {
  let archive = review_archive(review_report_document(report))
  let expected = review_report_document(solve_json(request))
  let difference = if !review_request_agrees(archive, request) {
    Some("/request_source")
  } else {
    review_first_difference(expected, Json::object(archive.data), "/result")
  }
  review_check_result(
    "rootcover.solve_replay",
    difference,
    archive.raw_request is Some(_) || archive.decoded_request is Some(_),
    "same_engine_search_reproduced_entire_result",
  )
}

///|
fn review_input(
  o : Map[String, Json],
  field : String,
) -> String raise RootError {
  j_text(j_required(o, field))
}

///|
/// Strict request envelope for JS and other hosts. Inputs are JSON texts so the
/// model parser still sees the original spelling, duplicate keys and trailing text.
pub fn review_json(source : String) -> String raise RootError {
  guard source.length() <= review_request_limit else {
    raise Invalid("review request exceeds 40 Mi UTF-16 units")
  }
  let o = j_object(
    j_parse(
      source, "invalid review request JSON, duplicate key or nesting limit",
    ),
  )
  guard j_integer(j_required(o, "version"), 1) == 1 else {
    raise Invalid("unsupported review request version")
  }
  match review_input(o, "operation") {
    "inspect" => {
      j_only(o, ["version", "operation", "model", "query"])
      inspect_model_json(review_input(o, "model"), review_input(o, "query"))
    }
    "audit_roots" => {
      j_only(o, ["version", "operation", "model", "report"])
      let model = review_input(o, "model")
      let report = review_input(o, "report")
      let archive = review_archive(review_report_document(report))
      guard review_request_agrees(archive, model) else {
        raise Invalid("the archived report records a different model input")
      }
      audit_roots_json(model, Json::object(archive.data).stringify())
    }
    "verify_replay" => {
      j_only(o, ["version", "operation", "model", "report"])
      verify_solve_replay_json(
        review_input(o, "model"),
        review_input(o, "report"),
      )
    }
    "query" => {
      j_only(o, ["version", "operation", "checkpoint", "query"])
      query_checkpoint_json(
        review_input(o, "checkpoint"),
        review_input(o, "query"),
      )
    }
    "audit_checkpoint" => {
      j_only(o, ["version", "operation", "checkpoint", "report"])
      audit_checkpoint_report_json(
        review_input(o, "checkpoint"),
        review_input(o, "report"),
      )
    }
    "compare" => {
      j_only(o, ["version", "operation", "before", "after", "query"])
      compare_checkpoints_json(
        review_input(o, "before"),
        review_input(o, "after"),
        review_input(o, "query"),
      )
    }
    _ => raise Invalid("unknown RootCover review operation")
  }
}
