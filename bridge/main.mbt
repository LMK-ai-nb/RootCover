///|
extern "js" fn js_is_string(value : String) -> Bool =
  #|(value) => typeof value === 'string'

///|
extern "js" fn js_is_integer(value : Int32) -> Bool =
  #|Number.isInteger

///|
fn request_failure(message : String) -> String {
  let value : Json = {
    "version": 1,
    "error": { "code": "INVALID_REQUEST", "message": Json::string(message) },
  }
  value.stringify()
}

///|
/// Both CLI and web submit JSON text to the same MoonBit solver.
pub fn run_request(source : String) -> String {
  if !js_is_string(source) {
    return request_failure("request must be JSON text")
  }
  @root.solve_json(source) catch {
    @root.Invalid(message) => request_failure(message)
  }
}

///|
fn review_failure(message : String) -> String {
  let result : Json = {
    "version": 1,
    "error": { "code": "INVALID_REVIEW", "message": Json::string(message) },
  }
  result.stringify()
}

///|
pub fn run_review(source : String) -> String {
  if !js_is_string(source) {
    return review_failure("review request must be JSON text")
  }
  @root.review_json(source) catch {
    @root.Invalid(message) => review_failure(message)
  }
}

///|
let active_session : Ref[@root.PavingSession?] = Ref(None)

///|
fn session_failure(message : String) -> String {
  let value : Json = {
    "error": { "code": "INVALID_SESSION", "message": Json::string(message) },
  }
  value.stringify()
}

///|
/// start/restore replace the session only after successful validation; advance
/// retains the in-memory frontier. CLI does not depend on this mutable slot.
pub fn run_session(source : String, steps : Int32, action : String) -> String {
  if !js_is_string(source) || !js_is_string(action) {
    return session_failure("session source and action must be strings")
  }
  // MoonBit types alone do not validate values supplied by JavaScript callers.
  if action != "load" && (!js_is_integer(steps) || steps < 1 || steps > 20000) {
    return session_failure("session steps must be an integer in 1..20000")
  }
  try {
    let session = match action {
      "start" => @root.new_paving_session(source)
      "restore" | "load" => @root.restore_paving_session(source)
      "advance" =>
        match active_session.val {
          Some(s) => s
          None => return session_failure("no active feasible-set session")
        }
      _ =>
        return session_failure(
          "session action must be start, restore, load or advance",
        )
    }
    if action != "load" {
      session.advance(steps)
    }
    active_session.val = Some(session)
    session.envelope()
  } catch {
    @root.Invalid(message) => session_failure(message)
  }
}
