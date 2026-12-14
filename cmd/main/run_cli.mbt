///|
fn interp_cli_uint(
  value : String,
  flag : String,
) -> UInt64 raise @moon-wasm-opt.WasmError {
  @string.parse_uint64(value) catch {
    _ =>
      raise @moon-wasm-opt.WasmError::InvalidInput("invalid \{flag}: \{value}")
  }
}

///|
fn interp_cli_actions(
  bytes : Bytes,
  actions : Array[Json],
  limits : @moon-wasm-opt.InterpLimits,
) -> Json raise {
  let instance = @moon-wasm-opt.instantiate_wasm_bytes(bytes, limits~)
  @json.Json::object({
    "ok": @json.to_json(true),
    "actions": @json.Json::array(
      actions.map(action => instance.execute_json(action)),
    ),
  })
}

///|
fn interp_cli_comparable(report : Json) -> Bool {
  guard report is Object(fields) &&
    fields.get("actions") is Some(Array(actions)) else {
    return false
  }
  actions.all(action => {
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
  })
}

///|
async fn cmd_run(args : Array[String]) -> Int32 {
  guard args.length() >= 2 else {
    raise @moon-wasm-opt.WasmError::InvalidInput(usage)
  }
  let defaults = @moon-wasm-opt.InterpLimits::default()
  let mut fuel = defaults.fuel
  let mut depth = defaults.call_depth
  let mut name : String? = None
  let mut raw_args = "[]"
  let mut script = ""
  let mut compare = ""
  let mut optimize = false
  let session = args[1] == "--session"
  let mut i = if session { 1 } else { 2 }
  while i < args.length() {
    let flag = args[i]
    if flag == "--optimize" {
      optimize = true
      i += 1
      continue
    }
    let value = next_flag_value(args, i, flag)
    match flag {
      "--func" => name = Some(value)
      "--args" => raw_args = value
      "--script" if !session => script = value
      "--session" if i == 1 => script = value
      "--compare" => compare = value
      "--fuel" => fuel = interp_cli_uint(value, flag)
      "--max-depth" => depth = parse_int_arg(flag, value)
      "--format" if value == "json" => ()
      _ =>
        raise @moon-wasm-opt.WasmError::InvalidInput(
          "invalid option \{flag} \{value}",
        )
    }
    i += 2
  }
  guard (name is Some(_)) == script.is_empty() &&
    (!optimize || compare.is_empty()) else {
    raise @moon-wasm-opt.WasmError::InvalidInput(
      "use --func or --script, with optional --optimize or --compare",
    )
  }
  let actions = if script.is_empty() {
    [
      @json.Json::object({
        "func": @json.to_json(name.unwrap_or("")),
        "args": @json.parse(raw_args),
      }),
    ]
  } else {
    guard @json.parse(@fs.read_file(script).text()) is Array(actions) else {
      raise @moon-wasm-opt.WasmError::InvalidInput(
        "expected a JSON array of actions",
      )
    }
    actions
  }
  let limits = { ..defaults, fuel, call_depth: depth, }
  if session {
    guard !optimize && compare.is_empty() else {
      raise @moon-wasm-opt.WasmError::InvalidInput(usage)
    }
    let outputs = interp_cli_session(actions, limits)
    println(@json.Json::array(outputs).stringify())
    return 0
  }
  let bytes = @fs.read_file(args[1]).binary()
  try {
    if !optimize && compare.is_empty() && script.is_empty() {
      let inst = @moon-wasm-opt.instantiate_wasm_bytes(bytes, limits~)
      let result = inst.execute_json(actions[0])
      println(result.stringify())
      return if result is Object(fields) && fields.get("ok") is Some(True) {
        0
      } else {
        1
      }
    }
    let before = interp_cli_actions(bytes, actions, limits)
    if optimize || !compare.is_empty() {
      let after_bytes = if optimize {
        let (candidate, _) = @moon-wasm-opt.optimize_bytes(
          bytes,
          config=@moon-wasm-opt.opt_config(level=Oz),
        )
        candidate
      } else {
        @fs.read_file(compare).binary()
      }
      let after = interp_cli_actions(after_bytes, actions, limits)
      let equal = interp_cli_comparable(before) &&
        before.stringify() == after.stringify()
      println(
        @json.Json::object({
          "ok": @json.to_json(equal),
          "before": before,
          "after": after,
        }).stringify(),
      )
      return if equal { 0 } else { 1 }
    }
    println(before.stringify())
    0
  } catch {
    error => {
      let result = @moon-wasm-opt.execution_error_json(error)
      println(result.stringify())
      return if result is Object(fields) && fields.contains("trap") {
        1
      } else {
        2
      }
    }
  }
}

///|
// Replay the normalized manifest in source order. Negative module assertions
// execute all initialization effects but never replace the current instance.
// The oracle checks each returned observation against the WAST expectation.
async fn interp_cli_session(
  commands : Array[Json],
  limits : @moon-wasm-opt.InterpLimits,
) -> Array[Json] {
  let store = @moon-wasm-opt.InterpStore::new()
  store.install_spectest()
  let named : Map[String, @moon-wasm-opt.InterpInstance] = Map([])
  let definitions : Map[String, Bytes] = Map([])
  let mut current = None
  let outputs = []
  let success = @json.Json::object({ "ok": @json.to_json(true) })
  for command in commands {
    let result = try {
      guard command is Object(fields) &&
        fields.get("type") is Some(String(kind)) else {
        raise @moon-wasm-opt.Trap::InvalidArgument("expected session command")
      }
      match kind {
        "module"
        | "module_definition"
        | "module_instance"
        | "assert_unlinkable"
        | "assert_uninstantiable" => {
          let bytes = if kind == "module_instance" {
            guard fields.get("module") is Some(String(name)) &&
              definitions.get(name) is Some(bytes) else {
              raise @moon-wasm-opt.Trap::InvalidArgument(
                "unknown module definition",
              )
            }
            bytes
          } else {
            guard fields.get("path") is Some(String(path)) else {
              raise @moon-wasm-opt.Trap::InvalidArgument("missing module path")
            }
            @fs.read_file(path).binary()
          }
          if kind == "module_definition" {
            @moon-wasm-opt.validate_bytes(bytes)
            if fields.get("name") is Some(String(name)) {
              definitions[name] = bytes
            }
          } else {
            let inst = store.instantiate(bytes, limits~)
            if kind == "module" || kind == "module_instance" {
              current = Some(inst)
              if fields.get("name") is Some(String(name)) {
                named[name] = inst
              }
            }
          }
          success
        }
        "register"
        | "action"
        | "assert_return"
        | "assert_trap"
        | "assert_exception"
        | "assert_exhaustion" => {
          let target = match fields.get("module") {
            Some(String(name)) => named.get(name)
            _ => current
          }
          guard target is Some(inst) else {
            raise @moon-wasm-opt.Trap::InvalidArgument("unknown instance")
          }
          if kind == "register" {
            guard fields.get("as") is Some(String(reg_name)) else {
              raise @moon-wasm-opt.Trap::InvalidArgument(
                "missing registration name",
              )
            }
            store.register(reg_name, inst)
            success
          } else {
            inst.execute_json(command)
          }
        }
        _ =>
          raise @moon-wasm-opt.Trap::InvalidArgument("unknown command \{kind}")
      }
    } catch {
      e => @moon-wasm-opt.execution_error_json(e)
    }
    outputs.push(result)
  }
  outputs
}
