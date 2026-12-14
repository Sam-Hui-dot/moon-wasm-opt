///|
fn interp_vector(value : InterpValue) -> (UInt64, UInt64) raise Trap {
  guard value is Vector128(lo, hi) else {
    raise InvalidArgument("expected v128")
  }
  (lo, hi)
}

///|
fn interp_lane_mask(width : Int32) -> UInt64 {
  0xFFFFFFFFFFFFFFFFUL >> (64 - width)
}

///|
fn interp_lane(value : (UInt64, UInt64), width : Int32, lane : Int32) -> UInt64 {
  let bit = width * lane
  let word = if bit < 64 { value.0 } else { value.1 }
  (word >> (bit & 63)) & interp_lane_mask(width)
}

///|
fn interp_replace(
  value : (UInt64, UInt64),
  width : Int32,
  lane : Int32,
  scalar : UInt64,
) -> (UInt64, UInt64) {
  let bit = width * lane
  let mask = interp_lane_mask(width)
  let clear = (mask << (bit & 63)) ^ 0xFFFFFFFFFFFFFFFFUL
  let bits = (scalar & mask) << (bit & 63)
  if bit < 64 {
    ((value.0 & clear) | bits, value.1)
  } else {
    (value.0, (value.1 & clear) | bits)
  }
}

///|
fn interp_lanes(width : Int32, f : (Int32) -> UInt64) -> InterpValue {
  let mut value = (0UL, 0UL)
  for lane in 0..<(128 / width) {
    value = interp_replace(value, width, lane, f(lane))
  }
  Vector128(value.0, value.1)
}

///|
fn interp_simd_scalar(value : InterpValue) -> UInt64 raise Trap {
  match value {
    Int32(v) => v.reinterpret_as_uint().to_uint64()
    Int64(v) => v.reinterpret_as_uint64()
    Float32(v) => v.to_uint64()
    Float64(v) => v
    _ => raise InvalidArgument("expected SIMD lane scalar")
  }
}

///|
fn interp_simd_lane(
  stack : Array[InterpValue],
  op : Int32,
  lane : Int32,
) -> Unit raise Trap {
  let width = match op {
    0x15..<=0x17 => 8
    0x18..<=0x1A => 16
    0x1B | 0x1C | 0x1F | 0x20 => 32
    _ => 64
  }
  match op {
    0x17 | 0x1A | 0x1C | 0x1E | 0x20 | 0x22 => {
      let bits = interp_simd_scalar(interp_pop(stack))
      let vec = interp_vector(interp_pop(stack))
      let (lo, hi) = interp_replace(vec, width, lane, bits)
      stack.push(Vector128(lo, hi))
    }
    _ => {
      let bits = interp_lane(interp_vector(interp_pop(stack)), width, lane)
      stack.push(
        match op {
          0x15 | 0x18 => Int32(interp_sign(bits, width).to_int())
          0x1D => Int64(bits.reinterpret_as_int64())
          0x1F => Float32(bits.to_uint())
          0x21 => Float64(bits)
          _ => Int32(bits.to_int())
        },
      )
    }
  }
}

///|
fn interp_simd_mem(
  stack : Array[InterpValue],
  mem : InterpMemory,
  arg : MemArg,
  op : Int32,
) -> Unit raise Trap {
  match op {
    0 => {
      let i = interp_address(stack, mem, arg, 16)
      stack.push(
        Vector128(
          interp_read(mem.bytes, i, 8),
          interp_read(mem.bytes, i + 8, 8),
        ),
      )
    }
    1..<=6 => {
      let width = 1 << ((op - 1) / 2)
      let i = interp_address(stack, mem, arg, 8)
      stack.push(
        interp_lanes(width * 16, lane => {
          let raw = interp_read(mem.bytes, i + lane * width, width)
          if (op & 1) == 1 {
            interp_sign(raw, width * 8).reinterpret_as_uint64()
          } else {
            raw
          }
        }),
      )
    }
    7..<=10 => {
      let width = 1 << (op - 7)
      let i = interp_address(stack, mem, arg, width)
      let raw = interp_read(mem.bytes, i, width)
      stack.push(interp_lanes(width * 8, _ => raw))
    }
    11 => {
      let (lo, hi) = interp_vector(interp_pop(stack))
      let i = interp_address(stack, mem, arg, 16)
      interp_write(mem.bytes, i, 8, lo)
      interp_write(mem.bytes, i + 8, 8, hi)
    }
    0x5C | 0x5D => {
      let width = if op == 0x5C { 4 } else { 8 }
      let i = interp_address(stack, mem, arg, width)
      stack.push(Vector128(interp_read(mem.bytes, i, width), 0UL))
    }
    _ => raise Unsupported("SIMD memory opcode \{op}")
  }
}

///|
fn interp_simd_bits(op : Int32, a : UInt64, b : UInt64) -> UInt64 {
  match op {
    0x4E => a & b
    0x4F => a & (b ^ 0xFFFFFFFFFFFFFFFFUL)
    0x50 => a | b
    _ => a ^ b
  }
}

///|
fn interp_simd_simple(
  stack : Array[InterpValue],
  op : Int32,
) -> Unit raise Trap {
  // Select a deterministic permitted result for each relaxed instruction.
  let op = match op {
    0x100 => 0x0E
    0x101 | 0x102 => 0xF8 + op - 0x101
    0x103 | 0x104 => 0xFC + op - 0x103
    0x109..<=0x10C => 0x52
    0x10D | 0x10E => 0xE8 + op - 0x10D
    0x10F | 0x110 => 0xF4 + op - 0x10F
    0x111 => 0x82
    _ => op
  }
  let result = match op {
    0x23..<=0x40 | 0xD6..<=0xDB => interp_simd_compare(stack, op)
    0x41..<=0x4C
    | 0x67..<=0x6A
    | 0x74
    | 0x75
    | 0x7A
    | 0x94
    | 0xE0..<=0xF7
    | 0x105..<=0x108 => interp_simd_float(stack, op)
    0x5E | 0x5F | 0xF8..<=0xFF => interp_simd_convert(stack, op)
    0x7C..<=0x7F
    | 0x87..<=0x8A
    | 0x9C..<=0x9F
    | 0xA7..<=0xAA
    | 0xBC..<=0xBF
    | 0xC7..<=0xCA
    | 0xDC..<=0xDF => interp_simd_widen(stack, op)
    0xBA | 0x112 | 0x113 => interp_simd_dot(stack, op)
    0x65
    | 0x66
    | 0x6F
    | 0x70
    | 0x72
    | 0x73
    | 0x76..<=0x79
    | 0x7B
    | 0x82
    | 0x85
    | 0x86
    | 0x8F
    | 0x90
    | 0x92
    | 0x93
    | 0x96..<=0x99
    | 0x9B
    | 0xB6..<=0xB9 => interp_simd_integer(stack, op)
    0x0E => {
      let indices = interp_vector(interp_pop(stack))
      let values = interp_vector(interp_pop(stack))
      interp_lanes(8, i => {
        let lane = interp_lane(indices, 8, i).to_int()
        if lane < 16 {
          interp_lane(values, 8, lane)
        } else {
          0UL
        }
      })
    }
    0x0F..<=0x14 => {
      let width = match op {
        0x0F => 8
        0x10 => 16
        0x12 | 0x14 => 64
        _ => 32
      }
      let raw = interp_simd_scalar(interp_pop(stack))
      interp_lanes(width, _ => raw)
    }
    0x4D => {
      let (a, b) = interp_vector(interp_pop(stack))
      Vector128(a ^ 0xFFFFFFFFFFFFFFFFUL, b ^ 0xFFFFFFFFFFFFFFFFUL)
    }
    0x4E..<=0x51 => {
      let (bl, bh) = interp_vector(interp_pop(stack))
      let (al, ah) = interp_vector(interp_pop(stack))
      Vector128(interp_simd_bits(op, al, bl), interp_simd_bits(op, ah, bh))
    }
    0x52 => {
      let (ml, mh) = interp_vector(interp_pop(stack))
      let (bl, bh) = interp_vector(interp_pop(stack))
      let (al, ah) = interp_vector(interp_pop(stack))
      Vector128(
        (al & ml) | (bl & (ml ^ 0xFFFFFFFFFFFFFFFFUL)),
        (ah & mh) | (bh & (mh ^ 0xFFFFFFFFFFFFFFFFUL)),
      )
    }
    0x53 => {
      let (a, b) = interp_vector(interp_pop(stack))
      interp_bool((a | b) != 0UL)
    }
    0x63 | 0x64 | 0x83 | 0x84 | 0xA3 | 0xA4 | 0xC3 | 0xC4 => {
      let width = match op {
        0x63 | 0x64 => 8
        0x83 | 0x84 => 16
        0xA3 | 0xA4 => 32
        _ => 64
      }
      let vec = interp_vector(interp_pop(stack))
      let mut mask = 0
      let mut all = true
      for i in 0..<(128 / width) {
        let v = interp_lane(vec, width, i)
        mask = mask | (v.to_int64_bits_sign(width) << i)
        all = all && v != 0UL
      }
      if (op & 1) == 1 {
        interp_bool(all)
      } else {
        Int32(mask)
      }
    }
    0x6B..<=0x6D | 0x8B..<=0x8D | 0xAB..<=0xAD | 0xCB..<=0xCD => {
      let width = 8 << ((op - 0x6B) / 32)
      let shift = interp_pop(stack).i32() & (width - 1)
      let vec = interp_vector(interp_pop(stack))
      interp_lanes(width, i => {
        let x = interp_lane(vec, width, i)
        match op & 31 {
          11 => x << shift
          12 => (interp_sign(x, width) >> shift).reinterpret_as_uint64()
          _ => x >> shift
        }
      })
    }
    0x60 | 0x61 | 0x62 | 0x80 | 0x81 | 0xA0 | 0xA1 | 0xC0 | 0xC1 => {
      let width = 8 << ((op - 0x60) / 32)
      let a = interp_vector(interp_pop(stack))
      interp_lanes(width, i => {
        let x = interp_lane(a, width, i)
        if op == 0x62 {
          x.popcnt().to_uint64()
        } else if (op & 1) == 1 || interp_sign(x, width) < 0L {
          0UL - x
        } else {
          x
        }
      })
    }
    0x6E
    | 0x71
    | 0x8E
    | 0x91
    | 0x95
    | 0xAE
    | 0xB1
    | 0xB5
    | 0xCE
    | 0xD1
    | 0xD5 => {
      let width = 8 << ((op - 0x6E) / 32)
      let b = interp_vector(interp_pop(stack))
      let a = interp_vector(interp_pop(stack))
      interp_lanes(width, i => {
        let x = interp_lane(a, width, i)
        let y = interp_lane(b, width, i)
        match op & 31 {
          14 => x + y
          17 => x - y
          _ => x * y
        }
      })
    }
    _ => raise Unsupported("SIMD opcode \{op}")
  }
  stack.push(result)
}

///|
fn UInt64::to_int64_bits_sign(self : UInt64, width : Int32) -> Int32 {
  (self >> (width - 1)).to_int()
}

///|
fn Interpreter::simd_instruction(
  self : Interpreter,
  stack : Array[InterpValue],
  ins : Instr,
) -> Unit raise Trap {
  match ins {
    SimdV128Const(bytes) =>
      stack.push(interp_lanes(8, i => bytes[i].to_int().to_uint64()))
    SimdShuffle(lanes) => {
      let b = interp_vector(interp_pop(stack))
      let a = interp_vector(interp_pop(stack))
      stack.push(
        interp_lanes(8, i => {
          let lane = lanes[i].to_int()
          if lane < 16 {
            interp_lane(a, 8, lane)
          } else {
            interp_lane(b, 8, lane - 16)
          }
        }),
      )
    }
    SimdLaneOp(op, lane) =>
      interp_simd_lane(stack, op.reinterpret_as_int(), lane.to_int())
    SimdSimpleOp(op) => interp_simd_simple(stack, op.reinterpret_as_int())
    SimdMemOp(op, arg) =>
      interp_simd_mem(
        stack,
        self.instance.memories[arg.mem_idx.reinterpret_as_int()],
        arg,
        op.reinterpret_as_int(),
      )
    SimdMemLaneOp(op, arg, lane) => {
      let mem = self.instance.memories[arg.mem_idx.reinterpret_as_int()]
      let width = 1 << ((op - 0x54U).reinterpret_as_int() & 3)
      let vec = interp_vector(interp_pop(stack))
      let i = interp_address(stack, mem, arg, width)
      if op < 0x58U {
        let (lo, hi) = interp_replace(
          vec,
          width * 8,
          lane.to_int(),
          interp_read(mem.bytes, i, width),
        )
        stack.push(Vector128(lo, hi))
      } else {
        interp_write(
          mem.bytes,
          i,
          width,
          interp_lane(vec, width * 8, lane.to_int()),
        )
      }
    }
    _ => raise Unsupported("SIMD instruction")
  }
}
