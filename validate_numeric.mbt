///|
fn ValidationExpr::numeric(
  self : ValidationExpr,
  op : Int32,
) -> Unit raise WasmError {
  // Contiguous ranges in the core opcode space share a stack signature.
  let (arity, input, output) : (Int32, ValType, ValType) = match op {
    0x45 => (1, I32, I32)
    n if n >= 0x46 && n <= 0x4F => (2, I32, I32)
    0x50 => (1, I64, I32)
    n if n >= 0x51 && n <= 0x5A => (2, I64, I32)
    n if n >= 0x5B && n <= 0x60 => (2, F32, I32)
    n if n >= 0x61 && n <= 0x66 => (2, F64, I32)
    n if n >= 0x67 && n <= 0x69 => (1, I32, I32)
    n if n >= 0x6A && n <= 0x78 => (2, I32, I32)
    n if n >= 0x79 && n <= 0x7B => (1, I64, I64)
    n if n >= 0x7C && n <= 0x8A => (2, I64, I64)
    n if n >= 0x8B && n <= 0x91 => (1, F32, F32)
    n if n >= 0x92 && n <= 0x98 => (2, F32, F32)
    n if n >= 0x99 && n <= 0x9F => (1, F64, F64)
    n if n >= 0xA0 && n <= 0xA6 => (2, F64, F64)
    0xA7 => (1, I64, I32)
    0xA8 | 0xA9 | 0xBC => (1, F32, I32)
    0xAA | 0xAB => (1, F64, I32)
    0xAC | 0xAD => (1, I32, I64)
    0xAE | 0xAF => (1, F32, I64)
    0xB0 | 0xB1 | 0xBD => (1, F64, I64)
    0xB2 | 0xB3 | 0xBE => (1, I32, F32)
    0xB4 | 0xB5 => (1, I64, F32)
    0xB6 => (1, F64, F32)
    0xB7 | 0xB8 => (1, I32, F64)
    0xB9 | 0xBA | 0xBF => (1, I64, F64)
    0xBB => (1, F32, F64)
    0xC0 | 0xC1 => (1, I32, I32)
    0xC2 | 0xC3 | 0xC4 => (1, I64, I64)
    _ => raise InvalidInput("unknown numeric opcode \{op}")
  }
  self.pop(input)
  if arity == 2 {
    self.pop(input)
  }
  self.push(output)
}

///|
fn ValidationExpr::mem_index(
  self : ValidationExpr,
  idx : UInt32,
) -> ValType raise WasmError {
  validation_index_type(validation_at(self.ctx.memories, idx, "memory"))
}

///|
fn ValidationExpr::check_memarg(
  self : ValidationExpr,
  memarg : MemArg,
  natural : UInt32,
) -> ValType raise WasmError {
  let addr = self.mem_index(memarg.mem_idx)
  guard memarg.align <= natural else {
    raise InvalidInput(
      "memory alignment exponent \{memarg.align} exceeds natural alignment \{natural}",
    )
  }
  guard addr == I64 || memarg.offset <= 0xFFFF_FFFFUL else {
    raise InvalidInput("memory32 offset \{memarg.offset} exceeds u32")
  }
  addr
}

///|
fn ValidationExpr::check_data_index(
  self : ValidationExpr,
  idx : UInt32,
) -> Unit raise WasmError {
  guard self.ctx.data_count is Some(count) else {
    raise InvalidInput("data segment instruction requires a DataCount section")
  }
  guard idx < count.reinterpret_as_uint() else {
    raise InvalidInput("unknown data segment index \{idx} (size \{count})")
  }
}

///|
fn ValidationExpr::memory_instr(
  self : ValidationExpr,
  instr : Instr,
) -> Unit raise WasmError {
  match instr {
    MemOp(op, ma) => {
      let (ty, align) : (ValType, UInt32) = match op {
        b'\x28' | b'\x36' => (I32, 2U)
        b'\x29' | b'\x37' => (I64, 3U)
        b'\x2A' | b'\x38' => (F32, 2U)
        b'\x2B' | b'\x39' => (F64, 3U)
        b'\x2C' | b'\x2D' | b'\x3A' => (I32, 0U)
        b'\x2E' | b'\x2F' | b'\x3B' => (I32, 1U)
        b'\x30' | b'\x31' | b'\x3C' => (I64, 0U)
        b'\x32' | b'\x33' | b'\x3D' => (I64, 1U)
        b'\x34' | b'\x35' | b'\x3E' => (I64, 2U)
        _ => raise InvalidInput("unknown memory opcode \{op.to_int()}")
      }
      let addr = self.check_memarg(ma, align)
      if op.to_int() >= 0x36 {
        self.effect([addr, ty], [])
      } else {
        self.effect([addr], [ty])
      }
    }
    MemorySize(idx) => self.push(self.mem_index(idx))
    MemoryGrow(idx) => {
      let ty = self.mem_index(idx)
      self.effect([ty], [ty])
    }
    MemoryInit(segment, mem) => {
      self.check_data_index(segment)
      self.effect([self.mem_index(mem), I32, I32], [])
    }
    DataDrop(idx) => self.check_data_index(idx)
    MemoryCopy(dst, src) => {
      let d = self.mem_index(dst)
      let s = self.mem_index(src)
      let length = if s == I32 { I32 } else { d }
      self.effect([d, s, length], [])
    }
    MemoryFill(idx) => {
      let ty = self.mem_index(idx)
      self.effect([ty, I32, ty], [])
    }
    MiscSatTrunc(op) => {
      guard op <= 7U else {
        raise InvalidInput("unknown saturation opcode \{op}")
      }
      self.pop(if (op & 2U) == 0U { F32 } else { F64 })
      self.push(if op < 4U { I32 } else { I64 })
    }
    _ => raise InvalidInput("expected a memory or conversion instruction")
  }
}

///|
fn ValidationExpr::table_instr(
  self : ValidationExpr,
  instr : Instr,
) -> Unit raise WasmError {
  let ctx = self.ctx
  match instr {
    TableInit(seg, idx) => {
      let table = validation_at(ctx.tables, idx, "table")
      let elem = validation_at(ctx.elems, seg, "element segment")
      ctx.types.require(elem, table.elem_type)
      self.effect([validation_index_type(table.limits), I32, I32], [])
    }
    ElemDrop(idx) => ignore(validation_at(ctx.elems, idx, "element segment"))
    TableCopy(dst, src) => {
      let d = validation_at(ctx.tables, dst, "table")
      let s = validation_at(ctx.tables, src, "table")
      ctx.types.require(s.elem_type, d.elem_type)
      let dt = validation_index_type(d.limits)
      let st = validation_index_type(s.limits)
      let length = if st == I32 { I32 } else { dt }
      self.effect([dt, st, length], [])
    }
    TableGet(idx)
    | TableSet(idx)
    | TableGrow(idx)
    | TableSize(idx)
    | TableFill(idx) => {
      let table = validation_at(ctx.tables, idx, "table")
      let addr = validation_index_type(table.limits)
      let elem = table.elem_type
      match instr {
        TableGet(_) => self.effect([addr], [elem])
        TableSet(_) => self.effect([addr, elem], [])
        TableGrow(_) => self.effect([elem, addr], [addr])
        TableSize(_) => self.push(addr)
        _ => self.effect([addr, elem, addr], [])
      }
    }
    _ => raise InvalidInput("expected a table instruction")
  }
}
