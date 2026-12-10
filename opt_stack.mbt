///|
/// Locate a straight-line expression producing the top stack value. An
/// unknown stack effect, a multi-value producer, or a control boundary ends
/// the search. Keep lookback bounded on generated functions with huge stacks.
fn stack_value_start(
  seq : Array[Instr],
  end : Int32,
  mod : WasmModule,
  types : Array[SubType],
) -> Int32 {
  let mut need = 1
  let mut pos = end
  while pos > 0 && end - pos < 64 {
    pos -= 1
    let arity = match seq[pos] {
      op if is_pure_single_push(op) => 0
      NumOp(op) => numeric_arity(op)
      LocalTee(_)
      | TableGet(_)
      | MemoryGrow(_)
      | MiscSatTrunc(_)
      | RefIsNull
      | RefAsNonNull
      | RefCast(_)
      | RefCastNull(_)
      | RefTest(_)
      | RefTestNull(_)
      | StructGet(_, _)
      | StructGetS(_, _)
      | StructGetU(_, _)
      | ArrayLen
      | RefI31
      | I31GetS
      | I31GetU
      | AnyConvertExtern
      | ExternConvertAny => 1
      MemOp(op, _) if op.to_int() < 0x36 => 1
      ArrayGet(_) | ArrayGetS(_) | ArrayGetU(_) | RefEq => 2
      Select | SelectTyped([_]) => 3
      op =>
        match outline_trap_instr_delta(op, mod, types) {
          Some((pops, 1)) if pops >= 0 => pops
          _ => return -1
        }
    }
    need += arity - 1
    if need == 0 {
      return pos
    }
  }
  -1
}

///|
fn numeric_arity(op : Byte) -> Int32 {
  let n = op.to_int()
  if (n >= 0x46 && n <= 0x4f) ||
    (n >= 0x51 && n <= 0x66) ||
    (n >= 0x6a && n <= 0x78) ||
    (n >= 0x7c && n <= 0x8a) ||
    (n >= 0x92 && n <= 0x98) ||
    (n >= 0xa0 && n <= 0xa6) {
    2
  } else {
    1
  }
}

///|
// Find a bounded scalar expression that can be discarded without eliding a
// memory access, trap, local write or allocation.
fn pure_stack_value_start(seq : Array[Instr], end : Int32) -> Int32 {
  let mut need = 1
  let mut pos = end
  while pos > 0 && end - pos < 32 {
    pos -= 1
    let pops = match seq[pos] {
      ins if is_pure_single_push(ins) => 0
      NumOp(op) => {
        let n = op.to_int()
        if (n >= 0x6d && n <= 0x70) ||
          (n >= 0x7f && n <= 0x82) ||
          (n >= 0xa8 && n <= 0xab) ||
          (n >= 0xae && n <= 0xb1) {
          return -1
        }
        numeric_arity(op)
      }
      RefIsNull | RefI31 | MiscSatTrunc(_) => 1
      RefEq => 2
      Select | SelectTyped([_]) => 3
      _ => return -1
    }
    need += pops - 1
    if need == 0 {
      return pos
    }
  }
  -1
}
