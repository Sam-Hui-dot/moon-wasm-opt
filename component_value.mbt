///|
priv enum ComponentValueType {
  Primitive(Int32)
  Fields(Array[ComponentValueType])
  Cases(Array[ComponentValueType?])
  List(ComponentValueType, UInt32?)
  Flags(Int32)
  Enum(Int32)
  Tagged(ComponentValueType?, ComponentValueType?)
  Uninhabitable
}

///|
fn component_value_item(
  signature : String,
  shape : ComponentValueType,
) -> ComponentItem {
  { signature, members: None, value_type: Some(shape), resource_owner: None, }
}

///|
fn read_component_value(
  r : BinReader,
  shape : ComponentValueType,
  depth : Int32,
) -> Unit raise WasmError {
  guard depth < 64 else {
    raise InvalidBinary("component value nesting exceeds 64")
  }
  match shape {
    Primitive(tag) =>
      match tag {
        0x7f => ignore(r.component_option())
        0x7e | 0x7d => ignore(r.read_byte())
        0x7c => ignore(r.read_leb(16, true))
        0x7b => ignore(r.read_leb(16, false))
        0x7a => ignore(r.read_i32())
        0x79 => ignore(r.read_u32())
        0x78 => ignore(r.read_i64())
        0x77 => ignore(r.read_u64())
        0x76 => {
          let n = r.read_fixed_u32()
          guard (n & 0x7fffffffU) <= 0x7f800000U || n == 0x7fc00000U else {
            raise InvalidBinary("noncanonical NaN component value")
          }
        }
        0x75 => {
          let n = r.read_fixed_u64()
          guard (n & 0x7fffffffffffffffUL) <= 0x7ff0000000000000UL ||
            n == 0x7ff8000000000000UL else {
            raise InvalidBinary("noncanonical NaN component value")
          }
        }
        0x74 => {
          let first = r.peek_byte().to_int()
          let width = if first < 0x80 {
            1
          } else if first < 0xe0 {
            2
          } else if first < 0xf0 {
            3
          } else {
            4
          }
          let bytes = r.read_bytes(width)
          ignore(
            @utf8.decode(bytes[:]) catch {
              _ => raise InvalidBinary("invalid UTF-8 character")
            },
          )
        }
        0x73 => ignore(r.read_name())
        _ => raise InvalidBinary("type is unsupported in literal values")
      }
    Fields(fields) =>
      for field in fields {
        read_component_value(r, field, depth + 1)
      }
    Cases(cases) => {
      let index = r.read_u32()
      guard index < cases.length().reinterpret_as_uint() else {
        raise InvalidBinary("unknown variant case \{index}")
      }
      if cases[index.reinterpret_as_int()] is Some(ty) {
        read_component_value(r, ty, depth + 1)
      }
    }
    List(ty, fixed) => {
      let count = match fixed {
        Some(n) => {
          guard n <= r.remaining().reinterpret_as_uint() else {
            raise InvalidBinary("fixed-list count exceeds value payload")
          }
          n.reinterpret_as_int()
        }
        None => r.read_count()
      }
      for _ in 0..<count {
        read_component_value(r, ty, depth + 1)
      }
    }
    Flags(count) => {
      let width = (count + 7) / 8
      for i in 0..<width {
        let bits = r.read_byte().to_int()
        guard i + 1 != width || (count & 7) == 0 || bits >> (count & 7) == 0 else {
          raise InvalidBinary("unknown flag bits")
        }
      }
    }
    Enum(count) => {
      let index = r.read_u32()
      guard index < count.reinterpret_as_uint() else {
        raise InvalidBinary("unknown enum case \{index}")
      }
    }
    Tagged(zero, one) => {
      let ty = if r.component_option() { one } else { zero }
      if ty is Some(ty) {
        read_component_value(r, ty, depth + 1)
      }
    }
    Uninhabitable => raise InvalidBinary("type has no literal value encoding")
  }
}
