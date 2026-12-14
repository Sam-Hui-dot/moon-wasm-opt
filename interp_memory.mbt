///|
priv struct InterpMemory {
  ty : Limits
  bytes : Array[Byte]
  max : UInt64
}

///|
priv struct InterpTable {
  ty : TableType
  types : ValidationTypes
  values : Array[InterpValue]
  max : UInt64
}

///|
fn interp_range(
  offset : UInt64,
  n : UInt64,
  length : Int32,
  error : Trap,
) -> Int32 raise Trap {
  let end = length.to_uint64()
  guard offset <= end && n <= end - offset else { raise error }
  offset.to_int()
}

///|
fn interp_index(stack : Array[InterpValue]) -> UInt64 {
  interp_offset(interp_pop(stack))
}

///|
fn interp_offset(v : InterpValue) -> UInt64 {
  match v {
    Int64(n) => n.reinterpret_as_uint64()
    _ => v.i32().reinterpret_as_uint().to_uint64()
  }
}

///|
fn interp_size(limits : Limits, size : Int32) -> InterpValue {
  if (limits.flags.to_int() & 4) != 0 {
    Int64(size.to_int64())
  } else {
    Int32(size)
  }
}

///|
fn Interpreter::new_memory(
  self : Interpreter,
  limits : Limits,
) -> InterpMemory raise Trap {
  guard (limits.flags.to_int() & 2) == 0 else {
    raise Unsupported("shared memory")
  }
  let cap = self.instance.limits.max_memory_pages.to_uint64()
  guard limits.min <= cap else { raise ResourceLimit }
  // Allocation is bounded by the page budget. Bulk work uses one unit per byte.
  let n = limits.min.to_int() * 65536
  {
    ty: limits,
    bytes: Array::make(n, b'\x00'),
    max: limits.max.unwrap_or(cap).min(cap),
  }
}

///|
fn Interpreter::new_table(
  self : Interpreter,
  ty : TableType,
  initial : InterpValue,
) -> InterpTable raise Trap {
  let limits = ty.limits
  let cap = self.instance.limits.max_elements.to_uint64()
  guard limits.min <= cap else { raise ResourceLimit }
  self.charge(limits.min)
  {
    ty,
    types: self.instance.types,
    values: Array::make(limits.min.to_int(), initial),
    max: limits.max.unwrap_or(cap).min(cap),
  }
}

///|
fn[A] interp_copy(
  dst : Array[A],
  di : Int32,
  src : Array[A],
  si : Int32,
  n : Int32,
) -> Unit {
  if physical_equal(dst, src) && di > si {
    for i = n - 1; i >= 0; i = i - 1 {
      dst[di + i] = src[si + i]
    }
  } else {
    for i in 0..<n {
      dst[di + i] = src[si + i]
    }
  }
}

///|
fn interp_read(bytes : Array[Byte], offset : Int32, n : Int32) -> UInt64 {
  let mut value = 0UL
  for i in 0..<n {
    value = value | (bytes[offset + i].to_int().to_uint64() << (8 * i))
  }
  value
}

///|
fn interp_write(
  bytes : Array[Byte],
  offset : Int32,
  n : Int32,
  value : UInt64,
) -> Unit {
  for i in 0..<n {
    bytes[offset + i] = (value >> (8 * i)).to_int().to_byte()
  }
}

///|
fn interp_sign(value : UInt64, width : Int32) -> Int64 {
  let shift = 64 - width
  (value << shift).reinterpret_as_int64() >> shift
}

///|
fn interp_address(
  stack : Array[InterpValue],
  mem : InterpMemory,
  arg : MemArg,
  width : Int32,
) -> Int32 raise Trap {
  let addr = interp_index(stack)
  guard arg.offset <= mem.bytes.length().to_uint64() &&
    addr <= mem.bytes.length().to_uint64() else {
    raise MemoryOutOfBounds
  }
  interp_range(
    addr + arg.offset,
    width.to_uint64(),
    mem.bytes.length(),
    MemoryOutOfBounds,
  )
}

///|
fn interp_load_store(
  stack : Array[InterpValue],
  mem : InterpMemory,
  arg : MemArg,
  op : Int32,
) -> Unit raise Trap {
  let width = match op {
    0x28 | 0x2A | 0x34 | 0x35 | 0x36 | 0x38 | 0x3E => 4
    0x29 | 0x2B | 0x37 | 0x39 => 8
    0x2E | 0x2F | 0x32 | 0x33 | 0x3B | 0x3D => 2
    _ => 1
  }
  if op >= 0x36 {
    let value = match interp_pop(stack) {
      Int32(v) => v.reinterpret_as_uint().to_uint64()
      Int64(v) => v.reinterpret_as_uint64()
      Float32(v) => v.to_uint64()
      Float64(v) => v
      _ => raise InvalidArgument("invalid store value")
    }
    let offset = interp_address(stack, mem, arg, width)
    interp_write(mem.bytes, offset, width, value)
  } else {
    let offset = interp_address(stack, mem, arg, width)
    let value = interp_read(mem.bytes, offset, width)
    stack.push(
      match op {
        0x29 | 0x31 | 0x33 | 0x35 => Int64(value.reinterpret_as_int64())
        0x2A => Float32(value.to_uint())
        0x2B => Float64(value)
        0x2C | 0x2E => Int32(interp_sign(value, width * 8).to_int())
        0x30 | 0x32 | 0x34 => Int64(interp_sign(value, width * 8))
        _ => Int32(value.to_int())
      },
    )
  }
}

///|
fn Interpreter::memory_instruction(
  self : Interpreter,
  stack : Array[InterpValue],
  ins : Instr,
) -> Unit raise Trap {
  let inst = self.instance
  match ins {
    MemOp(op, arg) =>
      interp_load_store(
        stack,
        inst.memories[arg.mem_idx.reinterpret_as_int()],
        arg,
        op.to_int(),
      )
    MemorySize(i) =>
      stack.push(
        interp_size(
          inst.memories[i.reinterpret_as_int()].ty,
          inst.memories[i.reinterpret_as_int()].bytes.length() / 65536,
        ),
      )
    MemoryGrow(i) => {
      let mem = inst.memories[i.reinterpret_as_int()]
      let n = interp_index(stack)
      let old = mem.bytes.length() / 65536
      if n > mem.max - old.to_uint64() {
        stack.push(interp_size(mem.ty, -1))
      } else {
        self.charge(n)
        mem.bytes.reserve_capacity((old + n.to_int()) * 65536)
        for _ in 0..<(n.to_int() * 65536) {
          mem.bytes.push(b'\x00')
        }
        stack.push(interp_size(mem.ty, old))
      }
    }
    DataDrop(i) => inst.data[i.reinterpret_as_int()] = b""
    ElemDrop(i) => inst.elems[i.reinterpret_as_int()] = []
    MemoryInit(d, m) => {
      let src = inst.data[d.reinterpret_as_int()]
      let dst = inst.memories[m.reinterpret_as_int()].bytes
      let n = interp_index(stack)
      let from = interp_range(
        interp_index(stack),
        n,
        src.length(),
        MemoryOutOfBounds,
      )
      let to = interp_range(
        interp_index(stack),
        n,
        dst.length(),
        MemoryOutOfBounds,
      )
      self.charge(n)
      for i in 0..<n.to_int() {
        dst[to + i] = src[from + i]
      }
    }
    MemoryCopy(d, s) => {
      let src = inst.memories[s.reinterpret_as_int()].bytes
      let dst = inst.memories[d.reinterpret_as_int()].bytes
      let n = interp_index(stack)
      let from = interp_range(
        interp_index(stack),
        n,
        src.length(),
        MemoryOutOfBounds,
      )
      let to = interp_range(
        interp_index(stack),
        n,
        dst.length(),
        MemoryOutOfBounds,
      )
      self.charge(n)
      interp_copy(dst, to, src, from, n.to_int())
    }
    MemoryFill(i) => {
      let dst = inst.memories[i.reinterpret_as_int()].bytes
      let n = interp_index(stack)
      let value = interp_pop(stack).i32().to_byte()
      let to = interp_range(
        interp_index(stack),
        n,
        dst.length(),
        MemoryOutOfBounds,
      )
      self.charge(n)
      for j in 0..<n.to_int() {
        dst[to + j] = value
      }
    }
    TableGet(i) => {
      let values = inst.tables[i.reinterpret_as_int()].values
      let idx = interp_range(
        interp_index(stack),
        1UL,
        values.length(),
        TableOutOfBounds,
      )
      stack.push(values[idx])
    }
    TableSet(i) => {
      let values = inst.tables[i.reinterpret_as_int()].values
      let value = interp_pop(stack)
      let idx = interp_range(
        interp_index(stack),
        1UL,
        values.length(),
        TableOutOfBounds,
      )
      values[idx] = value
    }
    TableSize(i) =>
      stack.push(
        interp_size(
          inst.tables[i.reinterpret_as_int()].ty.limits,
          inst.tables[i.reinterpret_as_int()].values.length(),
        ),
      )
    TableGrow(i) => {
      let tab = inst.tables[i.reinterpret_as_int()]
      let n = interp_index(stack)
      let value = interp_pop(stack)
      let old = tab.values.length()
      if n > tab.max - old.to_uint64() {
        stack.push(interp_size(tab.ty.limits, -1))
      } else {
        self.charge(n)
        for _ in 0..<n.to_int() {
          tab.values.push(value)
        }
        stack.push(interp_size(tab.ty.limits, old))
      }
    }
    TableFill(i) => {
      let values = inst.tables[i.reinterpret_as_int()].values
      let n = interp_index(stack)
      let value = interp_pop(stack)
      let to = interp_range(
        interp_index(stack),
        n,
        values.length(),
        TableOutOfBounds,
      )
      self.charge(n)
      for j in 0..<n.to_int() {
        values[to + j] = value
      }
    }
    TableCopy(d, s) | TableInit(s, d) => {
      let src = if ins is TableInit(_, _) {
        inst.elems[s.reinterpret_as_int()]
      } else {
        inst.tables[s.reinterpret_as_int()].values
      }
      let dst = inst.tables[d.reinterpret_as_int()].values
      let n = interp_index(stack)
      let from = interp_range(
        interp_index(stack),
        n,
        src.length(),
        TableOutOfBounds,
      )
      let to = interp_range(
        interp_index(stack),
        n,
        dst.length(),
        TableOutOfBounds,
      )
      self.charge(n)
      interp_copy(dst, to, src, from, n.to_int())
    }
    _ => raise Unsupported("memory or table instruction")
  }
}
