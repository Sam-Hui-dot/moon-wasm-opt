///|
fn validation_check_lane(lane : Byte, lanes : Int32) -> Unit raise WasmError {
  guard lane.to_int() < lanes else {
    raise InvalidInput("SIMD lane \{lane.to_int()} outside 0..\{lanes - 1}")
  }
}

///|
fn ValidationExpr::simd(
  self : ValidationExpr,
  instr : Instr,
) -> Unit raise WasmError {
  match instr {
    SimdV128Const(bytes) => {
      guard bytes.length() == 16 else {
        raise InvalidInput("v128.const requires 16 immediate bytes")
      }
      self.push(V128)
    }
    SimdShuffle(lanes) => {
      guard lanes.length() == 16 else {
        raise InvalidInput("i8x16.shuffle requires 16 lanes")
      }
      for lane in lanes {
        validation_check_lane(lane, 32)
      }
      self.effect([V128, V128], [V128])
    }
    SimdMemOp(op, ma) => {
      let align = match op {
        0x00U | 0x0BU => 4U
        0x01U | 0x02U | 0x03U | 0x04U | 0x05U | 0x06U | 0x0AU | 0x5DU => 3U
        0x09U | 0x5CU => 2U
        0x08U => 1U
        0x07U => 0U
        _ => raise InvalidInput("unknown SIMD memory opcode \{op}")
      }
      let addr = self.check_memarg(ma, align)
      if op == 0x0BU {
        self.effect([addr, V128], [])
      } else {
        self.effect([addr], [V128])
      }
    }
    SimdMemLaneOp(op, ma, lane) => {
      guard op >= 0x54U && op <= 0x5BU else {
        raise InvalidInput("unknown SIMD memory lane opcode \{op}")
      }
      let align = (op - 0x54U) & 3U
      validation_check_lane(lane, 16 >> align.reinterpret_as_int())
      let addr = self.check_memarg(ma, align)
      self.effect([addr, V128], if op < 0x58U { [V128] } else { [] })
    }
    SimdLaneOp(op, lane) => {
      let (lanes, scalar, replace) : (Int32, ValType, Bool) = match op {
        0x15U | 0x16U => (16, I32, false)
        0x17U => (16, I32, true)
        0x18U | 0x19U => (8, I32, false)
        0x1AU => (8, I32, true)
        0x1BU => (4, I32, false)
        0x1CU => (4, I32, true)
        0x1DU => (2, I64, false)
        0x1EU => (2, I64, true)
        0x1FU => (4, F32, false)
        0x20U => (4, F32, true)
        0x21U => (2, F64, false)
        0x22U => (2, F64, true)
        _ => raise InvalidInput("unknown SIMD lane opcode \{op}")
      }
      validation_check_lane(lane, lanes)
      if replace {
        self.effect([V128, scalar], [V128])
      } else {
        self.effect([V128], [scalar])
      }
    }
    SimdSimpleOp(op) => self.simd_simple(op)
    _ => raise InvalidInput("expected a SIMD instruction")
  }
}

///|
fn ValidationExpr::simd_simple(
  self : ValidationExpr,
  op : UInt32,
) -> Unit raise WasmError {
  // Binary opcode assignments from the SIMD and relaxed-SIMD instruction tables.
  // This dispatch lists assigned opcodes only; holes in the encoding are invalid.
  match op {
    0x0FU | 0x10U | 0x11U => self.effect([I32], [V128])
    0x12U => self.effect([I64], [V128])
    0x13U => self.effect([F32], [V128])
    0x14U => self.effect([F64], [V128])
    0x53U | 0x63U | 0x64U | 0x83U | 0x84U | 0xA3U | 0xA4U | 0xC3U | 0xC4U =>
      self.effect([V128], [I32])
    0x6BU
    | 0x6CU
    | 0x6DU
    | 0x8BU
    | 0x8CU
    | 0x8DU
    | 0xABU
    | 0xACU
    | 0xADU
    | 0xCBU
    | 0xCCU
    | 0xCDU => self.effect([V128, I32], [V128])
    0x52U
    | 0x105U
    | 0x106U
    | 0x107U
    | 0x108U
    | 0x109U
    | 0x10AU
    | 0x10BU
    | 0x10CU
    | 0x113U => self.effect([V128, V128, V128], [V128])
    0x4DU
    | 0x5EU
    | 0x5FU
    | 0x60U
    | 0x61U
    | 0x62U
    | 0x67U
    | 0x68U
    | 0x69U
    | 0x6AU
    | 0x74U
    | 0x75U
    | 0x7AU
    | 0x7CU
    | 0x7DU
    | 0x7EU
    | 0x7FU
    | 0x80U
    | 0x81U
    | 0x87U
    | 0x88U
    | 0x89U
    | 0x8AU
    | 0x94U
    | 0xA0U
    | 0xA1U
    | 0xA7U
    | 0xA8U
    | 0xA9U
    | 0xAAU
    | 0xC0U
    | 0xC1U
    | 0xC7U
    | 0xC8U
    | 0xC9U
    | 0xCAU
    | 0xE0U
    | 0xE1U
    | 0xE3U
    | 0xECU
    | 0xEDU
    | 0xEFU
    | 0xF8U
    | 0xF9U
    | 0xFAU
    | 0xFBU
    | 0xFCU
    | 0xFDU
    | 0xFEU
    | 0xFFU
    | 0x101U
    | 0x102U
    | 0x103U
    | 0x104U => self.effect([V128], [V128])
    n if (n >= 0x23U && n <= 0x4CU) ||
      (n >= 0xE4U && n <= 0xEBU) ||
      (n >= 0xF0U && n <= 0xF7U) ||
      (n >= 0x10DU && n <= 0x112U) => self.effect([V128, V128], [V128])
    0x0EU
    | 0x4EU
    | 0x4FU
    | 0x50U
    | 0x51U
    | 0x65U
    | 0x66U
    | 0x6EU
    | 0x6FU
    | 0x70U
    | 0x71U
    | 0x72U
    | 0x73U
    | 0x76U
    | 0x77U
    | 0x78U
    | 0x79U
    | 0x7BU
    | 0x82U
    | 0x85U
    | 0x86U
    | 0x8EU
    | 0x8FU
    | 0x90U
    | 0x91U
    | 0x92U
    | 0x93U
    | 0x95U
    | 0x96U
    | 0x97U
    | 0x98U
    | 0x99U
    | 0x9BU
    | 0x9CU
    | 0x9DU
    | 0x9EU
    | 0x9FU
    | 0xAEU
    | 0xB1U
    | 0xB5U
    | 0xB6U
    | 0xB7U
    | 0xB8U
    | 0xB9U
    | 0xBAU
    | 0xBCU
    | 0xBDU
    | 0xBEU
    | 0xBFU
    | 0xCEU
    | 0xD1U
    | 0xD5U
    | 0xD6U
    | 0xD7U
    | 0xD8U
    | 0xD9U
    | 0xDAU
    | 0xDBU
    | 0xDCU
    | 0xDDU
    | 0xDEU
    | 0xDFU
    | 0x100U => self.effect([V128, V128], [V128])
    _ => raise InvalidInput("unknown SIMD opcode \{op}")
  }
}
