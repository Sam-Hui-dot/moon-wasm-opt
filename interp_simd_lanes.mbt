///|
fn interp_extended_lane(
  v : (UInt64, UInt64),
  width : Int32,
  i : Int32,
  signed : Bool,
) -> Int64 {
  let x = interp_lane(v, width, i)
  if signed {
    interp_sign(x, width)
  } else {
    x.reinterpret_as_int64()
  }
}

///|
fn interp_saturate(x : Int64, width : Int32, signed : Bool) -> UInt64 {
  let max = if signed { 1L << (width - 1) } else { 1L << width }
  let min = if signed { -max } else { 0L }
  x.max(min).min(max - 1L).reinterpret_as_uint64()
}

///|
fn interp_simd_compare(
  stack : Array[InterpValue],
  op : Int32,
) -> InterpValue raise Trap {
  let b = interp_vector(interp_pop(stack))
  let a = interp_vector(interp_pop(stack))
  let (width, cmp) = if op >= 0xD6 {
    let c = op - 0xD6
    (64, if c < 2 { c } else { 2 * c - 2 })
  } else {
    (8 << ((op - 0x23) / 10), (op - 0x23) % 10)
  }
  interp_lanes(width, i => {
    let x = interp_extended_lane(a, width, i, (cmp & 1) == 0)
    let y = interp_extended_lane(b, width, i, (cmp & 1) == 0)
    let yes = match cmp {
      0 => x == y
      1 => x != y
      2 | 3 => x < y
      4 | 5 => x > y
      6 | 7 => x <= y
      _ => x >= y
    }
    if yes {
      interp_lane_mask(width)
    } else {
      0UL
    }
  })
}

///|
fn interp_simd_widen(
  stack : Array[InterpValue],
  op : Int32,
) -> InterpValue raise Trap {
  let pairwise = op < 0x80
  let multiply = (op & 31) >= 28 && !pairwise
  let width = if pairwise {
    8 << ((op - 0x7C) / 2)
  } else {
    8 << ((op - 0x80) / 32)
  }
  let mode = if multiply { op - 0x9C } else { op - 0x87 }
  let signed = if pairwise { (op & 1) == 0 } else { (mode & 2) == 0 }
  let b = if multiply { interp_vector(interp_pop(stack)) } else { (0UL, 0UL) }
  let a = interp_vector(interp_pop(stack))
  interp_lanes(width * 2, i => {
    let j = if pairwise { 2 * i } else { i + (mode & 1) * (64 / width) }
    let x = interp_extended_lane(a, width, j, signed)
    let n = if pairwise {
      x + interp_extended_lane(a, width, j + 1, signed)
    } else if multiply {
      x * interp_extended_lane(b, width, j, signed)
    } else {
      x
    }
    n.reinterpret_as_uint64()
  })
}

///|
fn interp_simd_dot(
  stack : Array[InterpValue],
  op : Int32,
) -> InterpValue raise Trap {
  let acc = if op == 0x113 {
    interp_vector(interp_pop(stack))
  } else {
    (0UL, 0UL)
  }
  let b = interp_vector(interp_pop(stack))
  let a = interp_vector(interp_pop(stack))
  let width = if op == 0xBA { 16 } else { 8 }
  let count = if op == 0x113 { 4 } else { 2 }
  interp_lanes(width * count, i => {
    let mut sum = interp_lane(acc, width * count, i)
    for j in (i * count)..<((i + 1) * count) {
      let product = interp_extended_lane(a, width, j, true) *
        interp_extended_lane(b, width, j, true)
      sum += product.reinterpret_as_uint64()
    }
    sum
  })
}

///|
fn interp_simd_integer(
  stack : Array[InterpValue],
  op : Int32,
) -> InterpValue raise Trap {
  let b = interp_vector(interp_pop(stack))
  let a = interp_vector(interp_pop(stack))
  let width = 8 << ((op - 0x60) / 32)
  let mode = op & 31
  interp_lanes(width, i => {
    if mode == 5 || mode == 6 {
      let half = 64 / width
      let v = if i < half { a } else { b }
      return interp_saturate(
        interp_extended_lane(v, 2 * width, i % half, true),
        width,
        mode == 5,
      )
    }
    let signed = match mode {
      16 | 19 | 23 | 25 | 27 => false
      _ => true
    }
    let x = interp_extended_lane(a, width, i, signed)
    let y = interp_extended_lane(b, width, i, signed)
    match mode {
      2 => interp_saturate((x * y + 16384L) >> 15, 16, true)
      15 | 16 => interp_saturate(x + y, width, signed)
      18 | 19 => interp_saturate(x - y, width, signed)
      22 | 23 => x.min(y).reinterpret_as_uint64()
      24 | 25 => x.max(y).reinterpret_as_uint64()
      _ => ((x + y + 1L) >> 1).reinterpret_as_uint64()
    }
  })
}

///|
fn interp_simd_float_lane(
  v : (UInt64, UInt64),
  width : Int32,
  i : Int32,
) -> InterpValue {
  let bits = interp_lane(v, width, i)
  if width == 32 {
    Float32(bits.to_uint())
  } else {
    Float64(bits)
  }
}

///|
// Use scalar instructions for bit-preserving abs/neg, rounding, signed
// zero and NaN rules. Relaxed multiply-add chooses two rounded operations.
fn interp_simd_float(
  stack : Array[InterpValue],
  op : Int32,
) -> InterpValue raise Trap {
  let (width, scalar, arity) = match op {
    0x41..<=0x46 => (32, 0x5B + op - 0x41, 2)
    0x47..<=0x4C => (64, 0x61 + op - 0x47, 2)
    0x67..<=0x6A => (32, 0x8D + op - 0x67, 1)
    0x74 | 0x75 => (64, 0x9B + op - 0x74, 1)
    0x7A => (64, 0x9D, 1)
    0x94 => (64, 0x9E, 1)
    0xE0 | 0xE1 => (32, 0x8B + op - 0xE0, 1)
    0xE3 => (32, 0x91, 1)
    0xE4..<=0xEB => (32, 0x92 + op - 0xE4, 2)
    0xEC | 0xED => (64, 0x99 + op - 0xEC, 1)
    0xEF => (64, 0x9F, 1)
    0xF0..<=0xF7 => (64, 0xA0 + op - 0xF0, 2)
    0x105 | 0x106 => (32, 0x94, 3)
    0x107 | 0x108 => (64, 0xA2, 3)
    _ => raise Unsupported("SIMD float opcode \{op}")
  }
  let c = if arity == 3 { interp_vector(interp_pop(stack)) } else { (0UL, 0UL) }
  let b = if arity >= 2 { interp_vector(interp_pop(stack)) } else { (0UL, 0UL) }
  let a = interp_vector(interp_pop(stack))
  let mut v = (0UL, 0UL)
  let tmp = []
  for i in 0..<(128 / width) {
    let x = interp_simd_float_lane(a, width, i)
    let y = interp_simd_float_lane(b, width, i)
    tmp.push(x)
    if arity >= 2 {
      tmp.push(y)
    }
    let bits = if op == 0xEA || op == 0xEB || op == 0xF6 || op == 0xF7 {
      let lt = if width == 32 { 0x5D } else { 0x63 }
      interp_numeric(tmp, if (op & 1) == 0 { lt + 1 } else { lt })
      interp_simd_scalar(if interp_pop(tmp).i32() != 0 { y } else { x })
    } else {
      interp_numeric(tmp, scalar)
      if arity == 3 {
        if (op & 1) == 0 {
          interp_numeric(tmp, if width == 32 { 0x8C } else { 0x9A })
        }
        tmp.push(interp_simd_float_lane(c, width, i))
        interp_numeric(tmp, scalar - 2)
      }
      let r = interp_pop(tmp)
      if op <= 0x4C {
        if r.i32() == 0 {
          0UL
        } else {
          interp_lane_mask(width)
        }
      } else {
        interp_simd_scalar(r)
      }
    }
    v = interp_replace(v, width, i, bits)
  }
  Vector128(v.0, v.1)
}

///|
fn interp_simd_convert(
  stack : Array[InterpValue],
  op : Int32,
) -> InterpValue raise Trap {
  let a = interp_vector(interp_pop(stack))
  let (src, dst) = match op {
    0x5E | 0xFC | 0xFD => (64, 32)
    0x5F | 0xFE | 0xFF => (32, 64)
    _ => (32, 32)
  }
  let mut v = (0UL, 0UL)
  for i in 0..<(128 / src.max(dst)) {
    let tmp = [interp_simd_float_lane(a, src, i)]
    match op {
      0x5E => interp_numeric(tmp, 0xB6)
      0x5F => interp_numeric(tmp, 0xBB)
      0xF8 | 0xF9 | 0xFC | 0xFD =>
        interp_trunc_op(tmp, (op & 1) + (if src == 64 { 2 } else { 0 }), true)
      _ => {
        tmp[0] = Int32(interp_lane(a, 32, i).to_int())
        interp_numeric(tmp, (if dst == 32 { 0xB2 } else { 0xB7 }) + (op & 1))
      }
    }
    v = interp_replace(v, dst, i, interp_simd_scalar(tmp[0]))
  }
  Vector128(v.0, v.1)
}
