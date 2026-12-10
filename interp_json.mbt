///|
fn interp_json_text(v : Json) -> String raise Trap {
  guard v is String(s) else { raise InvalidArgument("expected a string") }
  s
}

///|
fn interp_json_value(
  instance : InterpInstance,
  v : Json,
) -> InterpValue raise Trap {
  match v {
    Null => Null
    Object(fields) => {
      let kind = interp_json_text(fields.get("type").unwrap_or(@json.null))
      let raw = interp_json_text(fields.get("value").unwrap_or(@json.null))
      try {
        match kind {
          "i32" =>
            Int32(
              if raw.has_prefix("-") {
                @string.parse_int(raw)
              } else {
                @string.parse_uint(raw).reinterpret_as_int()
              },
            )
          "i64" =>
            Int64(
              if raw.has_prefix("-") {
                @string.parse_int64(raw)
              } else {
                @string.parse_uint64(raw).reinterpret_as_int64()
              },
            )
          "f32" => Float32(@string.parse_uint(raw))
          "f64" => Float64(@string.parse_uint64(raw))
          "null" if raw == "null" => Null
          "externref" => instance.extern_reference(raw)
          "v128" => {
            guard raw.split(":").collect() is [lo, hi] else {
              raise Trap::InvalidArgument("expected v128 as lo:hi")
            }
            Vector128(@string.parse_uint64(lo), @string.parse_uint64(hi))
          }
          _ => raise Trap::InvalidArgument("unsupported argument type \{kind}")
        }
      } catch {
        error =>
          raise InvalidArgument("invalid \{kind} argument '\{raw}': \{error}")
      }
    }
    _ => raise InvalidArgument("expected a typed argument object or null")
  }
}

///|
/// Encode a result without rounding integer or floating-point bit patterns in JSON.
pub fn InterpValue::to_execution_json(self : InterpValue) -> Json {
  let (kind, value) = match self {
    Int32(v) => ("i32", v.reinterpret_as_uint().to_string())
    Int64(v) => ("i64", v.reinterpret_as_uint64().to_string())
    Float32(v) => ("f32", v.to_string())
    Float64(v) => ("f64", v.to_string())
    Vector128(lo, hi) => ("v128", "\{lo}:\{hi}")
    Null => ("null", "null")
    I31(v) => ("i31ref", v.to_string())
    Reference(r) =>
      match r.kind {
        Func(_) => ("funcref", "ref")
        Object(_, _) => ("gcref", "ref")
        Exception(_, _) => ("exnref", "ref")
        Extern(_) => ("externref", "ref")
        HostExtern(id) => ("externref", id)
        HostAny({ kind: HostExtern(id), .. }) => ("anyref", id)
        HostAny(_) => ("anyref", "ref")
      }
  }
  @json.Json::object({
    "type": @json.to_json(kind),
    "value": @json.to_json(value),
  })
}

///|
/// Encode a trap for CLI or workbench consumers.
pub fn Trap::to_execution_json(self : Trap) -> Json {
  let message = match self {
    Unsupported(s) | LinkError(s) | InvalidArgument(s) => s
    _ => self.code()
  }
  @json.Json::object({
    "ok": @json.to_json(false),
    "trap": @json.to_json(self.code()),
    "error": @json.to_json(message),
  })
}

///|
/// Encode an instantiation or execution error at the JSON boundary.
pub fn execution_error_json(error : Error) -> Json {
  let trap : Trap = match error {
    Unreachable => Unreachable
    IntegerDivideByZero => IntegerDivideByZero
    IntegerOverflow => IntegerOverflow
    InvalidConversionToInteger => InvalidConversionToInteger
    MemoryOutOfBounds => MemoryOutOfBounds
    TableOutOfBounds => TableOutOfBounds
    ArrayOutOfBounds => ArrayOutOfBounds
    NullReference => NullReference
    IndirectCallTypeMismatch => IndirectCallTypeMismatch
    IndirectCallNull => IndirectCallNull
    CastFailure => CastFailure
    UncaughtException => UncaughtException
    FuelExhausted => FuelExhausted
    StackExhausted => StackExhausted
    ResourceLimit => ResourceLimit
    LinkError(s) => LinkError(s)
    InvalidArgument(s) => InvalidArgument(s)
    Unsupported(s) => Unsupported(s)
    other =>
      return @json.Json::object({
        "ok": @json.to_json(false),
        "error": @json.to_json(error_message(other)),
      })
  }
  trap.to_execution_json()
}

///|
fn interp_json_result(
  instance : InterpInstance,
  values : Array[InterpValue],
) -> Json {
  @json.Json::object({
    "ok": @json.to_json(true),
    "results": @json.Json::array(
      values.map(v => {
        if v is Reference({ kind: Object(t, _), .. }) {
          let kind = if instance.types.defs[t.reinterpret_as_int()].comp
            is Struct(_) {
            "structref"
          } else {
            "arrayref"
          }
          @json.Json::object({
            "type": @json.to_json(kind),
            "value": @json.to_json("ref"),
          })
        } else {
          v.to_execution_json()
        }
      }),
    ),
  })
}

///|
/// Execute one JSON action on an existing instance. The action has a `func`
/// field and optional typed `args`, or a `global` field for a global read.
pub fn InterpInstance::execute_json(
  self : InterpInstance,
  action : Json,
) -> Json {
  try {
    guard action is Object(fields) else {
      raise Trap::InvalidArgument("expected an action object")
    }
    if fields.get("global") is Some(name) {
      return interp_json_result(self, [self.get_global(interp_json_text(name))])
    }
    let func = interp_json_text(fields.get("func").unwrap_or(@json.null))
    guard fields.get("args").unwrap_or(@json.Json::array([])) is Array(args) else {
      raise Trap::InvalidArgument("expected an array of arguments")
    }
    interp_json_result(
      self,
      invoke_export(self, func, args.map(v => interp_json_value(self, v))),
    )
  } catch {
    trap => trap.to_execution_json()
  }
}
