///|
/// Observations on one candidate. Indices are zero-based and include
/// inconclusive observations such as resource exhaustion.
#derive(ToJson)
pub(all) struct EquivCheck {
  preset : String
  after_bytes : Int32
  after : Array[Json]
  mismatches : Array[Int32]
  ok : Bool
}

///|
pub extend EquivCheck with @json.ToJson::{to_json}

///|
/// Differential execution on the supplied actions, not a proof for all inputs.
#derive(ToJson)
pub(all) struct EquivReport {
  before_bytes : Int32
  before : Array[Json]
  checks : Array[EquivCheck]
  ok : Bool
}

///|
pub extend EquivReport with @json.ToJson::{to_json}

///|
fn comparable_observation(action : Json) -> Bool {
  guard action is Object(fields) else { return false }
  match fields.get("trap") {
    Some(
      String(
        "fuel-exhausted"
        | "stack-exhausted"
        | "resource-limit"
        | "link-error"
        | "unsupported"
        | "invalid-argument",
      ),
    ) => false
    Some(_) => true
    None => {
      guard fields.get("results") is Some(Array(values)) else { return false }
      values.all(value => {
        guard value is Object(fields) else { return false }
        fields.get("type")
        is Some(
          String("i32" | "i64" | "f32" | "f64" | "v128" | "null" | "i31ref"),
        )
      })
    }
  }
}

///|
fn observe_actions(
  bytes : Bytes,
  actions : Array[Json],
  limits : InterpLimits,
) -> Array[Json] raise {
  guard !actions.is_empty() else {
    raise WasmError::InvalidInput("expected at least one action")
  }
  // Instantiation decodes and statically validates the exact serialized bytes.
  // Share state within a script, never across two runs.
  let instance = instantiate_wasm_bytes(bytes, limits~)
  actions.map(action => instance.execute_json(action))
}

///|
fn check_candidate(
  preset : String,
  candidate : Bytes,
  actions : Array[Json],
  before : Array[Json],
  limits : InterpLimits,
) -> EquivCheck raise {
  let after = observe_actions(candidate, actions, limits)
  let mismatches = []
  for i, result in before {
    if !comparable_observation(result) || result != after[i] {
      mismatches.push(i)
    }
  }
  {
    preset,
    after_bytes: candidate.length(),
    after,
    mismatches,
    ok: mismatches.is_empty(),
  }
}

///|
/// Replay the same nonempty sequence of execute_json actions on two Core binaries.
pub fn compare_wasm_bytes(
  bytes : Bytes,
  candidate : Bytes,
  actions : Array[Json],
  limits~ : InterpLimits = InterpLimits::default(),
) -> EquivReport raise {
  let before = observe_actions(bytes, actions, limits)
  let check = check_candidate("external", candidate, actions, before, limits)
  { before_bytes: bytes.length(), before, checks: [check], ok: check.ok, }
}

///|
/// Optimize the original Core binary independently at each level and compare
/// scripted calls and global reads on fresh, validated instances. Floating-point
/// results use raw bits. Traps compare by kind. Host imports and start failures
/// raise, and opaque references and interpreter limits cannot establish a match.
pub fn verify_equiv(
  bytes : Bytes,
  actions : Array[Json],
  levels~ : Array[OptLevel] = [O1, O2, Oz],
  limits~ : InterpLimits = InterpLimits::default(),
) -> EquivReport raise {
  guard !levels.is_empty() else {
    raise WasmError::InvalidInput("expected at least one optimization level")
  }
  let before = observe_actions(bytes, actions, limits)
  let checks = levels.map(level => {
    let (candidate, _) = optimize_bytes(bytes, config=opt_config(level~))
    check_candidate(
      preset_label(level, false),
      candidate,
      actions,
      before,
      limits,
    )
  })
  {
    before_bytes: bytes.length(),
    before,
    checks,
    ok: checks.all(check => check.ok),
  }
}
