///|
fn interp_int32(op : Int32, a : Int32, b : Int32) -> InterpValue raise Trap {
  let au = a.reinterpret_as_uint()
  let bu = b.reinterpret_as_uint()
  let shift = b & 31
  match op {
    0x46 => interp_bool(a == b)
    0x47 => interp_bool(a != b)
    0x48 => interp_bool(a < b)
    0x49 => interp_bool(au < bu)
    0x4A => interp_bool(a > b)
    0x4B => interp_bool(au > bu)
    0x4C => interp_bool(a <= b)
    0x4D => interp_bool(au <= bu)
    0x4E => interp_bool(a >= b)
    0x4F => interp_bool(au >= bu)
    _ =>
      Int32(
        match op {
          0x6A => a + b
          0x6B => a - b
          0x6C => a * b
          0x6D => {
            guard b != 0 else { raise IntegerDivideByZero }
            guard a != -2147483648 || b != -1 else { raise IntegerOverflow }
            a / b
          }
          0x6E => {
            guard bu != 0U else { raise IntegerDivideByZero }
            (au / bu).reinterpret_as_int()
          }
          0x6F => {
            guard b != 0 else { raise IntegerDivideByZero }
            if b == -1 {
              0
            } else {
              a % b
            }
          }
          0x70 => {
            guard bu != 0U else { raise IntegerDivideByZero }
            (au % bu).reinterpret_as_int()
          }
          0x71 => a & b
          0x72 => a | b
          0x73 => a ^ b
          0x74 => a << shift
          0x75 => a >> shift
          0x76 => (au >> shift).reinterpret_as_int()
          0x77 => ((au << shift) | (au >> (-shift & 31))).reinterpret_as_int()
          0x78 => ((au >> shift) | (au << (-shift & 31))).reinterpret_as_int()
          _ => raise Unsupported("i32 opcode \{op}")
        },
      )
  }
}

///|
fn interp_int64(op : Int32, a : Int64, b : Int64) -> InterpValue raise Trap {
  let au = a.reinterpret_as_uint64()
  let bu = b.reinterpret_as_uint64()
  let shift = b.to_int() & 63
  match op {
    0x51 => interp_bool(a == b)
    0x52 => interp_bool(a != b)
    0x53 => interp_bool(a < b)
    0x54 => interp_bool(au < bu)
    0x55 => interp_bool(a > b)
    0x56 => interp_bool(au > bu)
    0x57 => interp_bool(a <= b)
    0x58 => interp_bool(au <= bu)
    0x59 => interp_bool(a >= b)
    0x5A => interp_bool(au >= bu)
    _ =>
      Int64(
        match op {
          0x7C => a + b
          0x7D => a - b
          0x7E => a * b
          0x7F => {
            guard b != 0L else { raise IntegerDivideByZero }
            guard a != -9223372036854775808L || b != -1L else {
              raise IntegerOverflow
            }
            a / b
          }
          0x80 => {
            guard bu != 0UL else { raise IntegerDivideByZero }
            (au / bu).reinterpret_as_int64()
          }
          0x81 => {
            guard b != 0L else { raise IntegerDivideByZero }
            if b == -1L {
              0L
            } else {
              a % b
            }
          }
          0x82 => {
            guard bu != 0UL else { raise IntegerDivideByZero }
            (au % bu).reinterpret_as_int64()
          }
          0x83 => a & b
          0x84 => a | b
          0x85 => a ^ b
          0x86 => a << shift
          0x87 => a >> shift
          0x88 => (au >> shift).reinterpret_as_int64()
          0x89 => ((au << shift) | (au >> (-shift & 63))).reinterpret_as_int64()
          0x8A => ((au >> shift) | (au << (-shift & 63))).reinterpret_as_int64()
          _ => raise Unsupported("i64 opcode \{op}")
        },
      )
  }
}

///|
fn interp_nearest(x : Double) -> Double {
  let magnitude = (x.reinterpret_as_uint64() & 0x7FFFFFFFFFFFFFFFUL).reinterpret_as_double()
  // Beyond 2^52 all finite doubles are already integral.
  if !(magnitude < 4503599627370496.0) {
    return x
  }
  let whole = magnitude.floor()
  let fraction = magnitude - whole
  let rounded = if fraction > 0.5 ||
    (fraction == 0.5 && (whole.to_int64() & 1L) != 0L) {
    whole + 1.0
  } else {
    whole
  }
  ((rounded.reinterpret_as_uint64() & 0x7FFFFFFFFFFFFFFFUL) |
  (x.reinterpret_as_uint64() & 0x8000000000000000UL)).reinterpret_as_double()
}

///|
fn interp_float_compare(op : Int32, a : Double, b : Double) -> InterpValue {
  interp_bool(
    match op {
      0 => a == b
      1 => a != b
      2 => a < b
      3 => a > b
      4 => a <= b
      _ => a >= b
    },
  )
}

///|
fn interp_float_unary(op : Int32, bits : UInt64) -> UInt64 {
  let x = bits.reinterpret_as_double()
  match op {
    0 => bits & 0x7FFFFFFFFFFFFFFFUL
    1 => bits ^ 0x8000000000000000UL
    _ => {
      if x.is_nan() {
        return 0x7FF8000000000000UL
      }
      let y = match op {
        2 => x.ceil()
        3 => x.floor()
        4 => x.trunc()
        5 => interp_nearest(x)
        _ => x.sqrt()
      }
      if y == 0.0 {
        bits & 0x8000000000000000UL
      } else {
        y.reinterpret_as_uint64()
      }
    }
  }
}

///|
fn interp_float_binary(op : Int32, a : Double, b : Double) -> UInt64 {
  let x = a.reinterpret_as_uint64()
  let y = b.reinterpret_as_uint64()
  if op == 6 {
    return (x & 0x7FFFFFFFFFFFFFFFUL) | (y & 0x8000000000000000UL)
  }
  if a.is_nan() || b.is_nan() {
    return 0x7FF8000000000000UL
  }
  match op {
    0 => (a + b).reinterpret_as_uint64()
    1 => (a - b).reinterpret_as_uint64()
    2 => (a * b).reinterpret_as_uint64()
    3 => (a / b).reinterpret_as_uint64()
    4 => if a == b { x | y } else if a < b { x } else { y }
    _ => if a == b { x & y } else if a > b { x } else { y }
  }
}

///|
fn interp_trunc_op(
  stack : Array[InterpValue],
  op : Int32,
  saturate : Bool,
) -> Unit raise Trap {
  let input = interp_pop(stack)
  let x = if (op & 2) == 0 { input.f32().to_double() } else { input.f64() }
  let x = x.trunc()
  let wide = op >= 4
  let unsigned = (op & 1) != 0
  let (lower, upper, min_value, max_value) = match (wide, unsigned) {
    (false, false) => (-2147483648.0, 2147483648.0, -2147483648L, 2147483647L)
    (false, true) => (0.0, 4294967296.0, 0L, 4294967295L)
    (true, false) =>
      (
        -9223372036854775808.0, 9223372036854775808.0, -9223372036854775808L, 9223372036854775807L,
      )
    (true, true) => (0.0, 18446744073709551616.0, 0L, -1L)
  }
  let value = if x.is_nan() {
    guard saturate else { raise InvalidConversionToInteger }
    0L
  } else if x < lower {
    guard saturate else { raise IntegerOverflow }
    min_value
  } else if x >= upper {
    guard saturate else { raise IntegerOverflow }
    max_value
  } else if unsigned {
    x.to_uint64().reinterpret_as_int64()
  } else {
    x.to_int64()
  }
  stack.push(if wide { Int64(value) } else { Int32(value.to_int()) })
}

///|
// Round the integer directly to binary32 so the JS backend cannot introduce
// a second rounding through its binary64 Number representation.
fn interp_integer_f32(value : UInt64, negative : Bool) -> InterpValue {
  if value == 0UL {
    return Float32(0U)
  }
  let msb = 63 - value.clz()
  let shift = msb - 23
  let significand = if shift <= 0 {
    value << -shift
  } else {
    let top = value >> shift
    let remainder = value - (top << shift)
    let half = 1UL << (shift - 1)
    if remainder > half || (remainder == half && (top & 1UL) != 0UL) {
      top + 1UL
    } else {
      top
    }
  }
  let exponent = ((msb + 127) << 23).reinterpret_as_uint()
  let mantissa = (significand - 0x800000UL).to_uint()
  Float32((exponent + mantissa) | (if negative { 0x80000000U } else { 0U }))
}

///|
fn interp_numeric(stack : Array[InterpValue], op : Int32) -> Unit raise Trap {
  let value : InterpValue = match op {
    0x45 => interp_bool(interp_pop(stack).i32() == 0)
    0x50 => interp_bool(interp_pop(stack).i64() == 0L)
    0x46..<=0x4F | 0x6A..<=0x78 => {
      let b = interp_pop(stack).i32()
      interp_int32(op, interp_pop(stack).i32(), b)
    }
    0x51..<=0x5A | 0x7C..<=0x8A => {
      let b = interp_pop(stack).i64()
      interp_int64(op, interp_pop(stack).i64(), b)
    }
    0x5B..<=0x60 => {
      let b = interp_pop(stack).f32().to_double()
      interp_float_compare(op - 0x5B, interp_pop(stack).f32().to_double(), b)
    }
    0x61..<=0x66 => {
      let b = interp_pop(stack).f64()
      interp_float_compare(op - 0x61, interp_pop(stack).f64(), b)
    }
    0x67 => Int32(interp_pop(stack).i32().clz())
    0x68 => Int32(interp_pop(stack).i32().ctz())
    0x69 => Int32(interp_pop(stack).i32().popcnt())
    0x79 => Int64(interp_pop(stack).i64().clz().to_int64())
    0x7A => Int64(interp_pop(stack).i64().ctz().to_int64())
    0x7B => Int64(interp_pop(stack).i64().popcnt().to_int64())
    0x8B..<=0x91 => {
      guard interp_pop(stack) is Float32(bits) else {
        raise InvalidArgument("expected f32")
      }
      Float32(
        match op {
          0x8B => bits & 0x7FFFFFFFU
          0x8C => bits ^ 0x80000000U
          _ =>
            Float::from_double(
              interp_float_unary(
                op - 0x8B,
                Float::reinterpret_from_uint(bits)
                .to_double()
                .reinterpret_as_uint64(),
              ).reinterpret_as_double(),
            ).reinterpret_as_uint()
        },
      )
    }
    0x92..<=0x98 => {
      guard interp_pop(stack) is Float32(b) && interp_pop(stack) is Float32(a) else {
        raise InvalidArgument("expected f32")
      }
      if op == 0x98 {
        Float32((a & 0x7FFFFFFFU) | (b & 0x80000000U))
      } else {
        let a = Float::reinterpret_from_uint(a)
        let b = Float::reinterpret_from_uint(b)
        Float32(
          (match op {
            0x92 => a + b
            0x93 => a - b
            0x94 => a * b
            0x95 => a / b
            _ =>
              Float::from_double(
                interp_float_binary(op - 0x92, a.to_double(), b.to_double()).reinterpret_as_double(),
              )
          }).reinterpret_as_uint(),
        )
      }
    }
    0x99..<=0x9F =>
      Float64(
        interp_float_unary(
          op - 0x99,
          interp_pop(stack).f64().reinterpret_as_uint64(),
        ),
      )
    0xA0..<=0xA6 => {
      let b = interp_pop(stack).f64()
      Float64(interp_float_binary(op - 0xA0, interp_pop(stack).f64(), b))
    }
    0xA7 => Int32(interp_pop(stack).i64().to_int())
    0xA8..<=0xAB => {
      interp_trunc_op(stack, op - 0xA8, false)
      return
    }
    0xAC => Int64(interp_pop(stack).i32().to_int64())
    0xAD => Int64(interp_pop(stack).i32().reinterpret_as_uint().to_int64())
    0xAE..<=0xB1 => {
      interp_trunc_op(stack, op - 0xAA, false)
      return
    }
    0xB2 =>
      Float32(Float::from_int(interp_pop(stack).i32()).reinterpret_as_uint())
    0xB3 =>
      Float32(
        Float::from_uint(interp_pop(stack).i32().reinterpret_as_uint()).reinterpret_as_uint(),
      )
    0xB4 => {
      let value = interp_pop(stack).i64()
      let bits = value.reinterpret_as_uint64()
      interp_integer_f32(if value < 0L { 0UL - bits } else { bits }, value < 0L)
    }
    0xB5 =>
      interp_integer_f32(interp_pop(stack).i64().reinterpret_as_uint64(), false)
    0xB6 =>
      Float32(Float::from_double(interp_pop(stack).f64()).reinterpret_as_uint())
    0xB7 => Float64(interp_pop(stack).i32().to_double().reinterpret_as_uint64())
    0xB8 =>
      Float64(
        interp_pop(stack)
        .i32()
        .reinterpret_as_uint()
        .to_double()
        .reinterpret_as_uint64(),
      )
    0xB9 => Float64(interp_pop(stack).i64().to_double().reinterpret_as_uint64())
    0xBA =>
      Float64(
        interp_pop(stack)
        .i64()
        .reinterpret_as_uint64()
        .to_double()
        .reinterpret_as_uint64(),
      )
    0xBB => Float64(interp_pop(stack).f32().to_double().reinterpret_as_uint64())
    0xBC => {
      guard interp_pop(stack) is Float32(v) else {
        raise InvalidArgument("expected f32")
      }
      Int32(v.reinterpret_as_int())
    }
    0xBD => {
      guard interp_pop(stack) is Float64(v) else {
        raise InvalidArgument("expected f64")
      }
      Int64(v.reinterpret_as_int64())
    }
    0xBE => Float32(interp_pop(stack).i32().reinterpret_as_uint())
    0xBF => Float64(interp_pop(stack).i64().reinterpret_as_uint64())
    0xC0 => Int32(interp_pop(stack).i32() << 24 >> 24)
    0xC1 => Int32(interp_pop(stack).i32() << 16 >> 16)
    0xC2 => Int64(interp_pop(stack).i64() << 56 >> 56)
    0xC3 => Int64(interp_pop(stack).i64() << 48 >> 48)
    0xC4 => Int64(interp_pop(stack).i64() << 32 >> 32)
    _ => raise Unsupported("numeric opcode \{op}")
  }
  stack.push(value)
}
