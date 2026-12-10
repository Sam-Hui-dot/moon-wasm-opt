///|
// Append an i32-producing expression. Each alternative consumes only its own
// operands, so callers can compose expressions above existing stack values.
fn smith_i32_expr(
  random : SmithRandom,
  out : Array[Instr],
  depth : Int32,
  local_count : Int32,
) -> Unit {
  if depth == 0 {
    out.push(
      match random.pick(5) {
        0 => GlobalGet(0U)
        1 => GlobalGet(1U)
        2 => LocalGet(random.pick(local_count).reinterpret_as_uint())
        3 => I32Const(random.pick(17) - 8)
        _ => random.i32()
      },
    )
    return
  }
  match random.pick(5) {
    0 => smith_i32_expr(random, out, 0, local_count)
    1 => {
      smith_i32_expr(random, out, depth - 1, local_count)
      let unary : Array[Byte] = [
        b'\x45', b'\x67', b'\x68', b'\x69', b'\xc0', b'\xc1',
      ]
      out.push(NumOp(unary[random.pick(unary.length())]))
    }
    2 => {
      smith_i32_expr(random, out, depth - 1, local_count)
      smith_i32_expr(random, out, 0, local_count)
      out.push(LocalGet(0U))
      out.push(Select)
    }
    _ => {
      smith_i32_expr(random, out, depth - 1, local_count)
      smith_i32_expr(random, out, depth - 1, local_count)
      let binary : Array[Byte] = [
        b'\x46', b'\x48', b'\x4b', b'\x6a', b'\x6b', b'\x6c', b'\x71', b'\x72', b'\x73',
        b'\x74', b'\x75', b'\x76', b'\x77', b'\x78',
      ]
      out.push(NumOp(binary[random.pick(binary.length())]))
    }
  }
}

///|
fn smith_branch_value(random : SmithRandom, depth : Int32) -> Array[Instr] {
  let body : Array[Instr] = []
  if depth > 0 && random.pick(3) != 0 {
    smith_i32_expr(random, body, 2, 4)
    if random.pick(2) == 0 {
      body.push(Block(Val(I32), smith_branch_value(random, depth - 1)))
      body.push(NumOp(b'\x73'))
    } else {
      body.push(
        If(Val(I32), smith_branch_value(random, depth - 1), [
          LocalGet(1U),
          random.i32(),
          NumOp(b'\x6a'),
        ]),
      )
    }
  } else {
    smith_i32_expr(random, body, 2, 4)
  }
  body
}

///|
// Consume [i32, i64] and combine both results with the accumulator.
fn smith_pair_result(out : Array[Instr]) -> Unit {
  out.append([
    NumOp(b'\xa7'),
    NumOp(b'\x73'),
    GlobalGet(0U),
    NumOp(b'\x6a'),
    LocalSet(1U),
  ])
}

///|
fn smith_pair_value(random : SmithRandom, depth : Int32) -> Array[Instr] {
  let body = smith_branch_value(random, depth)
  smith_i32_expr(random, body, 1, 4)
  body.append([
    NumOp(b'\xad'),
    I64Const(random.next().reinterpret_as_int64()),
    NumOp(b'\x85'),
  ])
  body
}

///|
fn smith_control(
  random : SmithRandom,
  out : Array[Instr],
  depth : Int32,
  pair_type : UInt32?,
) -> Unit {
  if depth == 0 {
    return
  }
  let loop_body = smith_branch_value(random, depth - 1)
  loop_body.append([
    LocalGet(1U),
    NumOp(b'\x6a'),
    LocalSet(1U),
    LocalGet(2U),
    I32Const(1),
    NumOp(b'\x6b'),
    LocalTee(2U),
    BrIf(0U),
  ])
  // Backedges are reachable only after the private fuel local is decremented.
  out.append([I32Const(random.pick(8) + 1), LocalSet(2U)])
  if pair_type is Some(pair) {
    loop_body.append(smith_pair_value(random, 0))
    out.push(Loop(TypeIdx(pair), loop_body))
    smith_pair_result(out)
    out.push(Block(TypeIdx(pair), smith_pair_value(random, depth - 1)))
    smith_pair_result(out)
    out.push(LocalGet(0U))
    out.push(
      If(
        TypeIdx(pair),
        smith_pair_value(random, depth - 1),
        smith_pair_value(random, depth - 1),
      ),
    )
    smith_pair_result(out)
  } else {
    out.push(Loop(Empty, loop_body))
    out.push(LocalGet(0U))
    out.push(
      If(
        Val(I32),
        smith_branch_value(random, depth - 1),
        smith_branch_value(random, depth - 1),
      ),
    )
    out.push(LocalSet(1U))
  }
  if depth >= 2 {
    let next = smith_branch_value(random, depth - 2)
    let labels : Array[UInt32] = Array::makei(2 + random.pick(5), _ => {
      random.pick(2).reinterpret_as_uint()
    })
    let inner : Array[Instr] = [
      LocalGet(0U),
      I32Const(random.pick(7)),
      NumOp(b'\x71'),
      BrTable(labels, random.pick(2).reinterpret_as_uint()),
    ]
    let outer : Array[Instr] = [Block(Empty, inner)]
    outer.append(next)
    outer.push(LocalSet(1U))
    out.push(Block(Empty, outer))
  }
}

///|
fn smith_gc_expr(
  random : SmithRandom,
  out : Array[Instr],
  types : SmithGcTypes,
  depth : Int32,
) -> Unit {
  let { parent, child, array, storage, recursive, } = types
  out.append([LocalGet(1U), random.i32(), LocalGet(0U)])
  if recursive {
    out.push(RefNull(Concrete(child)))
  }
  out.append([
    StructNew(child),
    LocalSet(4U),
    LocalGet(4U),
    LocalGet(0U),
    StructSet(parent, 0U),
    LocalGet(4U),
    RefTest(Concrete(child)),
    LocalGet(4U),
    RefCast(Concrete(child)),
    StructGetS(child, 2U),
    NumOp(b'\x73'),
    LocalGet(4U),
    StructGet(parent, random.pick(2).reinterpret_as_uint()),
    NumOp(b'\x6a'),
    LocalSet(1U),
  ])
  let len = 2 + random.pick(5)
  if random.pick(2) == 0 {
    out.append([LocalGet(1U), I32Const(len), ArrayNew(array)])
  } else {
    for _ in 0..<len {
      smith_i32_expr(random, out, 1, 4)
    }
    out.push(ArrayNewFixed(array, len.reinterpret_as_uint()))
  }
  let index = random.pick(len)
  out.append([
    LocalSet(5U),
    LocalGet(5U),
    I32Const(index),
    LocalGet(0U),
    ArraySet(array),
    LocalGet(5U),
    I32Const(random.pick(len)),
  ])
  out.push(
    match storage {
      Val(_) => ArrayGet(array)
      _ => if random.pick(2) == 0 { ArrayGetS(array) } else { ArrayGetU(array) }
    },
  )
  out.append([
    LocalGet(5U),
    ArrayLen,
    NumOp(b'\x6a'),
    RefI31,
    if random.pick(2) == 0 {
      I31GetS
    } else {
      I31GetU
    },
    LocalGet(1U),
    NumOp(b'\x73'),
    LocalSet(1U),
  ])
  if depth >= 2 {
    let ref_type : ValType = RefNull(Concrete(parent))
    let receiver : Instr = If(Val(ref_type), [RefNull(Concrete(parent))], [
      LocalGet(4U),
    ])
    out.push(
      Block(Empty, [
        LocalGet(0U),
        I32Const(1),
        NumOp(b'\x71'),
        receiver,
        BrOnNull(0U),
        StructGet(parent, 1U),
        LocalGet(1U),
        NumOp(b'\x6a'),
        LocalSet(1U),
      ]),
    )
  }
}

///|
fn smith_simd_const(random : SmithRandom) -> Instr {
  SimdV128Const(Bytes::makei(16, _ => random.pick(256).to_byte()))
}

///|
fn smith_simd_expr(random : SmithRandom, out : Array[Instr]) -> Unit {
  out.append([LocalGet(1U), SimdSimpleOp(17U), smith_simd_const(random)])
  let bitwise = [78U, 80U, 81U]
  out.append([
    SimdSimpleOp(bitwise[random.pick(bitwise.length())]),
    smith_simd_const(random),
  ])
  let numeric = [0xAEU, 0xB1U, 0xB5U]
  out.push(SimdSimpleOp(numeric[random.pick(numeric.length())]))
  if random.pick(2) == 0 {
    out.push(smith_simd_const(random))
    out.push(SimdShuffle(Bytes::makei(16, _ => random.pick(32).to_byte())))
  }
  out.append([
    SimdLaneOp(27U, random.pick(4).to_byte()),
    LocalGet(1U),
    NumOp(b'\x73'),
    LocalSet(1U),
  ])
}

///|
fn smith_result(
  random : SmithRandom,
  out : Array[Instr],
  result : ValType,
  depth : Int32,
) -> Unit {
  out.push(LocalGet(1U))
  if random.pick(5) == 0 {
    out.append([LocalGet(0U), I32Const(7), NumOp(b'\x71'), NumOp(b'\x6d')])
  }
  match result {
    I64 =>
      out.append([
        NumOp(b'\xad'),
        I64Const(random.next().reinterpret_as_int64()),
        NumOp(b'\x85'),
      ])
    F32 | F64 => {
      out.push(NumOp(if result == F32 { b'\xb2' } else { b'\xb7' }))
      if depth > 0 {
        let special : Instr = match (result, random.pick(2)) {
          (F32, 0) => F32Const(0x80000000U)
          (F32, _) =>
            F32Const(0x7fc00000U | random.pick(256).reinterpret_as_uint())
          (F64, 0) => F64Const(0x8000000000000000UL)
          _ => F64Const(0x7ff8000000000000UL | random.pick(256).to_uint64())
        }
        out.append([special, LocalGet(0U), Select])
      }
    }
    _ => ()
  }
}
