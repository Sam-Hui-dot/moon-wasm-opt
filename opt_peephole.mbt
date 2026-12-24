///|
fn is_unconditional_terminator(ins : Instr) -> Bool {
  match ins {
    Unreachable
    | Return
    | Br(_)
    | BrTable(_, _)
    | ReturnCall(_)
    | ReturnCallIndirect(_, _)
    | ReturnCallRef(_)
    | Throw(_)
    | ThrowRef => true
    _ => false
  }
}

///|
fn is_pure_single_push(ins : Instr) -> Bool {
  match ins {
    I32Const(_)
    | I64Const(_)
    | F32Const(_)
    | F64Const(_)
    | LocalGet(_)
    | GlobalGet(_)
    | RefNull(_)
    | RefFunc(_)
    | MemorySize(_)
    | TableSize(_)
    | SimdV128Const(_) => true
    _ => false
  }
}

///|
fn instrs_branch_to_depth(instrs : Array[Instr], target : UInt32) -> Bool {
  for ins in instrs {
    match ins {
      Br(l) | BrIf(l) | BrOnNull(l) | BrOnNonNull(l) =>
        if l == target {
          return true
        }
      BrOnCast(_, l, _, _) | BrOnCastFail(_, l, _, _) =>
        if l == target {
          return true
        }
      BrTable(ts, d) => {
        if d == target {
          return true
        }
        for t in ts {
          if t == target {
            return true
          }
        }
      }
      Block(_, body) | Loop(_, body) =>
        if instrs_branch_to_depth(body, target + 1U) {
          return true
        }
      If(_, t, e) =>
        if instrs_branch_to_depth(t, target + 1U) ||
          instrs_branch_to_depth(e, target + 1U) {
          return true
        }
      TryTable(_, catches, body) => {
        for c in catches {
          let lbl = match c {
            Catch(_, l) | CatchRef(_, l) | CatchAll(l) | CatchAllRef(l) => l
          }
          if lbl == target {
            return true
          }
        }
        if instrs_branch_to_depth(body, target + 1U) {
          return true
        }
      }
      _ => ()
    }
  }
  false
}

///|
fn dec_branch_depths(instrs : Array[Instr], min_depth : UInt32) -> Array[Instr] {
  let out : Array[Instr] = []
  fn adj(l : UInt32) -> UInt32 {
    if l >= min_depth {
      l - 1U
    } else {
      l
    }
  }
  for ins in instrs {
    let rewritten : Instr = match ins {
      Br(l) => Br(adj(l))
      BrIf(l) => BrIf(adj(l))
      BrOnNull(l) => BrOnNull(adj(l))
      BrOnNonNull(l) => BrOnNonNull(adj(l))
      BrOnCast(f, l, h1, h2) => BrOnCast(f, adj(l), h1, h2)
      BrOnCastFail(f, l, h1, h2) => BrOnCastFail(f, adj(l), h1, h2)
      BrTable(ts, d) => BrTable(ts.map(adj), adj(d))
      Block(bt, body) => Block(bt, dec_branch_depths(body, min_depth + 1U))
      Loop(bt, body) => Loop(bt, dec_branch_depths(body, min_depth + 1U))
      If(bt, t, e) =>
        If(
          bt,
          dec_branch_depths(t, min_depth + 1U),
          dec_branch_depths(e, min_depth + 1U),
        )
      TryTable(bt, catches, body) => {
        let nc : Array[CatchClause] = []
        for c in catches {
          nc.push(
            match c {
              Catch(tg, l) => Catch(tg, adj(l))
              CatchRef(tg, l) => CatchRef(tg, adj(l))
              CatchAll(l) => CatchAll(adj(l))
              CatchAllRef(l) => CatchAllRef(adj(l))
            },
          )
        }
        TryTable(bt, nc, dec_branch_depths(body, min_depth + 1U))
      }
      other => other
    }
    out.push(rewritten)
  }
  out
}

///|
fn dce_instr_seq(instrs : Array[Instr]) -> Array[Instr] {
  let out : Array[Instr] = Array(capacity=instrs.length())
  let mut changed = false
  for ins in instrs {
    match ins {
      Nop => {
        changed = true
        continue
      }
      Block(bt, body) => {
        let nb = dce_instr_seq(body)
        if !physical_equal(nb, body) {
          changed = true
        }
        if nb.is_empty() && bt == Empty {
          changed = true
          continue
        }
        if !instrs_branch_to_depth(nb, 0U) {
          changed = true
          let unwrapped = dec_branch_depths(nb, 1U)
          for u in unwrapped {
            out.push(u)
            if is_unconditional_terminator(u) {
              return out
            }
          }
          continue
        }
        out.push(Block(bt, nb))
      }
      Loop(bt, body) => {
        let nb = dce_instr_seq(body)
        if !physical_equal(nb, body) {
          changed = true
        }
        if nb.is_empty() && bt == Empty {
          changed = true
          continue
        }
        if !instrs_branch_to_depth(nb, 0U) {
          changed = true
          let unwrapped = dec_branch_depths(nb, 1U)
          for u in unwrapped {
            out.push(u)
            if is_unconditional_terminator(u) {
              return out
            }
          }
          continue
        }
        out.push(Loop(bt, nb))
      }
      If(bt, then_b, else_b) => {
        let nt = dce_instr_seq(then_b)
        let ne = dce_instr_seq(else_b)
        if !physical_equal(nt, then_b) || !physical_equal(ne, else_b) {
          changed = true
        }
        if nt.is_empty() && ne.is_empty() && bt == Empty {
          changed = true
          out.push(Drop)
        } else {
          out.push(If(bt, nt, ne))
        }
      }
      TryTable(bt, catches, body) => {
        let nb = dce_instr_seq(body)
        if !physical_equal(nb, body) {
          changed = true
        }
        out.push(TryTable(bt, catches, nb))
      }
      other => {
        out.push(other)
        if is_unconditional_terminator(other) {
          if out.length() < instrs.length() {
            return out
          }
          return if changed { out } else { instrs }
        }
      }
    }
  }
  if !changed {
    instrs
  } else {
    out
  }
}

///|
fn pass_dce_instr_dirty(
  mod : WasmModule,
  dirty : Array[Bool]?,
) -> (WasmModule, Array[Bool]) {
  let out_changed : Array[Bool] = Array::make(mod.codes.length(), false)
  let new_codes : Array[FuncBody] = []
  let mut any = false
  for i, fb in mod.codes {
    let run = match dirty {
      Some(d) => d[i]
      None => true
    }
    if run {
      let nb = dce_instr_seq(fb.body)
      if !physical_equal(nb, fb.body) && nb != fb.body {
        any = true
        out_changed[i] = true
        new_codes.push({ locals: fb.locals, body: nb, })
        continue
      }
    }
    new_codes.push(fb)
  }
  if !any {
    (mod, out_changed)
  } else {
    ({ ..mod, codes: new_codes, }, out_changed)
  }
}

///|
/// Pass 2: Eliminate nops, unreachable trailing instructions, and redundant single-entry blocks.
pub fn pass_dce_instr(mod : WasmModule) -> WasmModule {
  let (next, _) = pass_dce_instr_dirty(mod, None)
  next
}

///|
fn fold_i32_unary(a : Int32, op : Byte) -> Instr? {
  match op {
    b'\x45' => Some(I32Const(if a == 0 { 1 } else { 0 }))
    b'\xAC' => Some(I64Const(a.to_int64()))
    b'\xAD' =>
      Some(I64Const(a.reinterpret_as_uint().to_uint64().reinterpret_as_int64()))
    b'\xC0' => Some(I32Const(a << 24 >> 24))
    b'\xC1' => Some(I32Const(a << 16 >> 16))
    _ => None
  }
}

///|
fn fold_i64_unary(a : Int64, op : Byte) -> Instr? {
  match op {
    b'\x50' => Some(I32Const(if a == 0L { 1 } else { 0 }))
    b'\xA7' => Some(I32Const(a.to_int()))
    b'\xC2' => Some(I64Const(a << 56 >> 56))
    b'\xC3' => Some(I64Const(a << 48 >> 48))
    b'\xC4' => Some(I64Const(a << 32 >> 32))
    _ => None
  }
}

///|
fn fold_i32_binary(a : Int32, b : Int32, op : Byte) -> Instr? {
  let ua = a.reinterpret_as_uint()
  let ub = b.reinterpret_as_uint()
  let sh = (ub & 31U).reinterpret_as_int()
  match op {
    b'\x46' => Some(I32Const(if a == b { 1 } else { 0 }))
    b'\x47' => Some(I32Const(if a != b { 1 } else { 0 }))
    b'\x48' => Some(I32Const(if a < b { 1 } else { 0 }))
    b'\x49' => Some(I32Const(if ua < ub { 1 } else { 0 }))
    b'\x4A' => Some(I32Const(if a > b { 1 } else { 0 }))
    b'\x4B' => Some(I32Const(if ua > ub { 1 } else { 0 }))
    b'\x4C' => Some(I32Const(if a <= b { 1 } else { 0 }))
    b'\x4D' => Some(I32Const(if ua <= ub { 1 } else { 0 }))
    b'\x4E' => Some(I32Const(if a >= b { 1 } else { 0 }))
    b'\x4F' => Some(I32Const(if ua >= ub { 1 } else { 0 }))
    b'\x6A' => Some(I32Const((ua + ub).reinterpret_as_int()))
    b'\x6B' => Some(I32Const((ua - ub).reinterpret_as_int()))
    b'\x6C' => Some(I32Const((ua * ub).reinterpret_as_int()))
    b'\x6D' =>
      if b != 0 && !(a == -2147483648 && b == -1) {
        Some(I32Const(a / b))
      } else {
        None
      }
    b'\x6E' =>
      if ub != 0U {
        Some(I32Const((ua / ub).reinterpret_as_int()))
      } else {
        None
      }
    b'\x6F' =>
      if b != 0 && !(a == -2147483648 && b == -1) {
        Some(I32Const(a % b))
      } else {
        None
      }
    b'\x70' =>
      if ub != 0U {
        Some(I32Const((ua % ub).reinterpret_as_int()))
      } else {
        None
      }
    b'\x71' => Some(I32Const(a & b))
    b'\x72' => Some(I32Const(a | b))
    b'\x73' => Some(I32Const(a ^ b))
    b'\x74' => Some(I32Const((ua << sh).reinterpret_as_int()))
    b'\x75' => Some(I32Const(a >> sh))
    b'\x76' => Some(I32Const((ua >> sh).reinterpret_as_int()))
    _ => None
  }
}

///|
fn fold_i64_binary(a : Int64, b : Int64, op : Byte) -> Instr? {
  let ua = a.reinterpret_as_uint64()
  let ub = b.reinterpret_as_uint64()
  let sh = (ub & 63UL).to_int()
  match op {
    b'\x51' => Some(I32Const(if a == b { 1 } else { 0 }))
    b'\x52' => Some(I32Const(if a != b { 1 } else { 0 }))
    b'\x53' => Some(I32Const(if a < b { 1 } else { 0 }))
    b'\x54' => Some(I32Const(if ua < ub { 1 } else { 0 }))
    b'\x55' => Some(I32Const(if a > b { 1 } else { 0 }))
    b'\x56' => Some(I32Const(if ua > ub { 1 } else { 0 }))
    b'\x57' => Some(I32Const(if a <= b { 1 } else { 0 }))
    b'\x58' => Some(I32Const(if ua <= ub { 1 } else { 0 }))
    b'\x59' => Some(I32Const(if a >= b { 1 } else { 0 }))
    b'\x5A' => Some(I32Const(if ua >= ub { 1 } else { 0 }))
    b'\x7C' => Some(I64Const((ua + ub).reinterpret_as_int64()))
    b'\x7D' => Some(I64Const((ua - ub).reinterpret_as_int64()))
    b'\x7E' => Some(I64Const((ua * ub).reinterpret_as_int64()))
    b'\x83' => Some(I64Const(a & b))
    b'\x84' => Some(I64Const(a | b))
    b'\x85' => Some(I64Const(a ^ b))
    b'\x86' => Some(I64Const((ua << sh).reinterpret_as_int64()))
    b'\x87' => Some(I64Const(a >> sh))
    b'\x88' => Some(I64Const((ua >> sh).reinterpret_as_int64()))
    _ => None
  }
}

///|
fn is_i32_zero_identity(op : Byte) -> Bool {
  op == b'\x6A' ||
  op == b'\x6B' ||
  op == b'\x72' ||
  op == b'\x73' ||
  op == b'\x74' ||
  op == b'\x75' ||
  op == b'\x76'
}

///|
fn is_i64_zero_identity(op : Byte) -> Bool {
  op == b'\x7C' ||
  op == b'\x7D' ||
  op == b'\x84' ||
  op == b'\x85' ||
  op == b'\x86' ||
  op == b'\x87' ||
  op == b'\x88'
}

///|
/// Invert integer comparisons (`i32` / `i64`) when followed by `i32.eqz`.
/// Deliberately returns `None` for float comparisons (`f32` / `f64`) to preserve `NaN` semantics.
fn invert_int_cmp(op : Byte) -> Byte? {
  match op {
    // i32: eq<->ne, lt_s<->ge_s, lt_u<->ge_u, gt_s<->le_s, gt_u<->le_u
    b'\x46' => Some(b'\x47')
    b'\x47' => Some(b'\x46')
    b'\x48' => Some(b'\x4E')
    b'\x4E' => Some(b'\x48')
    b'\x49' => Some(b'\x4F')
    b'\x4F' => Some(b'\x49')
    b'\x4A' => Some(b'\x4C')
    b'\x4C' => Some(b'\x4A')
    b'\x4B' => Some(b'\x4D')
    b'\x4D' => Some(b'\x4B')
    // i64: eq<->ne, lt_s<->ge_s, lt_u<->ge_u, gt_s<->le_s, gt_u<->le_u
    b'\x51' => Some(b'\x52')
    b'\x52' => Some(b'\x51')
    b'\x53' => Some(b'\x59')
    b'\x59' => Some(b'\x53')
    b'\x54' => Some(b'\x5A')
    b'\x5A' => Some(b'\x54')
    b'\x55' => Some(b'\x57')
    b'\x57' => Some(b'\x55')
    b'\x56' => Some(b'\x58')
    b'\x58' => Some(b'\x56')
    _ => None
  }
}

///|
fn is_bool_result_op(op : Byte) -> Bool {
  let v = op.to_int()
  v >= 0x45 && v <= 0x66
}

///|
fn without_pure_result(body : Array[Instr]) -> Array[Instr]? {
  if body.last() is Some(last) && is_unconditional_terminator(last) {
    return Some(body)
  }
  let start = pure_stack_value_start(body, body.length())
  if start < 0 {
    return None
  }
  let next = body.copy()
  next.truncate(start)
  Some(next)
}

///|
// Only unsigned division and remainder have the shift/mask semantics.
// Use the unsigned bit pattern so the top-bit powers are included.
fn reduce_integer_power(
  out : Array[Instr],
  op : Byte,
  context : (WasmModule, Array[SubType])?,
) -> Bool {
  let n = out.length()
  let wide = op >= b'\x7e'
  let mul = op == b'\x6c' || op == b'\x7e'
  let mut pos = n - 2
  if mul && !(out[pos] is (I32Const(_) | I64Const(_))) {
    // A left constant can move past the right expression. Only discard a
    // proven non-trapping expression, even for multiplication by zero.
    let start = match context {
      Some((mod, types)) => stack_value_start(out, n - 1, mod, types)
      None => pure_stack_value_start(out, n - 1)
    }
    pos = start - 1
    if pos < 0 {
      return false
    }
  }
  let bits = match out[pos] {
    I32Const(x) if !wide => x.reinterpret_as_uint().to_uint64()
    I64Const(x) if wide => x.reinterpret_as_uint64()
    _ => return false
  }
  if bits == 0UL {
    if !mul {
      return false
    }
    let start = if pos == n - 2 {
      pure_stack_value_start(out, pos)
    } else if pure_stack_value_start(out, n - 1) != pos + 1 {
      return false
    } else {
      pos
    }
    if start < 0 {
      return false
    }
    let zero = out[pos]
    out.truncate(start)
    out.push(zero)
    return true
  }
  if (bits & (bits - 1UL)) != 0UL {
    return false
  }
  for i in pos..<(n - 2) {
    out[i] = out[i + 1]
  }
  out.truncate(n - 2)
  let rem = op == b'\x70' || op == b'\x82'
  if bits == 1UL && !rem {
    return true
  }
  let value = if rem { bits - 1UL } else { bits.ctz().to_uint64() }
  out.push(
    if wide {
      I64Const(value.reinterpret_as_int64())
    } else {
      I32Const(value.to_int())
    },
  )
  let code : Byte = match op {
    b'\x6c' => b'\x74'
    b'\x7e' => b'\x86'
    b'\x6e' => b'\x76'
    b'\x80' => b'\x88'
    b'\x70' => b'\x71'
    _ => b'\x83'
  }
  out.push(NumOp(code))
  true
}

///|
fn peephole_seq(
  instrs : Array[Instr],
  context~ : (WasmModule, Array[SubType])? = None,
) -> Array[Instr] {
  // Process children just before their parent enters the sliding window.
  let out : Array[Instr] = Array(capacity=instrs.length())
  let mut child_changed = false
  let mut local_changed = false
  for ins in instrs {
    let raw_ins = match ins {
      Block(bt, b) => {
        let nb = peephole_seq(b, context~)
        if !physical_equal(nb, b) {
          child_changed = true
        }
        Block(bt, nb)
      }
      Loop(bt, b) => {
        let nb = peephole_seq(b, context~)
        if !physical_equal(nb, b) {
          child_changed = true
        }
        Loop(bt, nb)
      }
      If(bt, t, e) => {
        let nt = peephole_seq(t, context~)
        let ne = peephole_seq(e, context~)
        if !physical_equal(nt, t) || !physical_equal(ne, e) {
          child_changed = true
        }
        If(bt, nt, ne)
      }
      TryTable(bt, c, b) => {
        let nb = peephole_seq(b, context~)
        if !physical_equal(nb, b) {
          child_changed = true
        }
        TryTable(bt, c, nb)
      }
      other => other
    }
    out.push(raw_ins)
    if raw_ins is LocalTee(x) {
      let n = out.length()
      if n >= 2 && (out[n - 2] == LocalGet(x) || out[n - 2] == LocalTee(x)) {
        ignore(out.pop())
        local_changed = true
      }
      continue
    }
    // These suffixes cannot finish any rewrite in the window.
    if raw_ins
      is (I32Const(_)
      | I64Const(_)
      | F32Const(_)
      | F64Const(_)
      | GlobalGet(_)
      | GlobalSet(_)
      | Call(_)
      | MemOp(_, _)
      | StructGet(_, _)
      | StructNew(_)
      | Block(_, _)
      | Loop(_, _)
      | Return) {
      continue
    }
    let mut reduced = true
    while reduced && !out.is_empty() {
      reduced = false
      let n = out.length()
      // 7-instruction window: bit rotation idioms -> i32.rotl/rotr, i64.rotl/rotr
      if n >= 7 {
        match
          (
            out[n - 7],
            out[n - 6],
            out[n - 5],
            out[n - 4],
            out[n - 3],
            out[n - 2],
            out[n - 1],
          ) {
          (
            LocalGet(x)
            | LocalTee(x) as first,
            I32Const(s1),
            NumOp(op1),
            LocalGet(y),
            I32Const(s2),
            NumOp(op2),
            NumOp(comb),
          ) if x == y && (comb == b'\x72' || comb == b'\x6A') => {
            let k1 = s1 & 31
            let k2 = s2 & 31
            if k1 > 0 && k2 > 0 && k1 + k2 == 32 {
              if op1 == b'\x74' && op2 == b'\x76' {
                out.truncate(n - 7)
                out.push(first)
                out.push(I32Const(k1))
                out.push(NumOp(b'\x77'))
                local_changed = true
                reduced = true
                continue
              } else if op1 == b'\x76' && op2 == b'\x74' {
                out.truncate(n - 7)
                out.push(first)
                out.push(I32Const(k1))
                out.push(NumOp(b'\x78'))
                local_changed = true
                reduced = true
                continue
              }
            }
          }
          (
            LocalGet(x)
            | LocalTee(x) as first,
            I64Const(s1),
            NumOp(op1),
            LocalGet(y),
            I64Const(s2),
            NumOp(op2),
            NumOp(comb),
          ) if x == y && (comb == b'\x84' || comb == b'\x7C') => {
            let k1 = s1 & 63L
            let k2 = s2 & 63L
            if k1 > 0L && k2 > 0L && k1 + k2 == 64L {
              if op1 == b'\x86' && op2 == b'\x88' {
                out.truncate(n - 7)
                out.push(first)
                out.push(I64Const(k1))
                out.push(NumOp(b'\x89'))
                local_changed = true
                reduced = true
                continue
              } else if op1 == b'\x88' && op2 == b'\x86' {
                out.truncate(n - 7)
                out.push(first)
                out.push(I64Const(k1))
                out.push(NumOp(b'\x8A'))
                local_changed = true
                reduced = true
                continue
              }
            }
          }
          _ => ()
        }
      }
      // Boolean select folding: [0, 1, cond..., select] -> [cond..., i32.eqz],
      // [1, 0, bool_cond..., select] -> [bool_cond...]
      if n >= 4 && out[n - 1] == Select {
        let c_start = match context {
          Some((mod, types)) => stack_value_start(out, n - 1, mod, types)
          None => pure_stack_value_start(out, n - 1)
        }
        if c_start >= 2 {
          match (out[c_start - 2], out[c_start - 1]) {
            (I32Const(0), I32Const(1)) => {
              for k in c_start..<(n - 1) {
                out[k - 2] = out[k]
              }
              out.truncate(n - 3)
              out.push(NumOp(b'\x45'))
              local_changed = true
              reduced = true
              continue
            }
            (I32Const(1), I32Const(0)) if is_guaranteed_bool_producer(
                out[n - 2],
              ) => {
              for k in c_start..<(n - 1) {
                out[k - 2] = out[k]
              }
              out.truncate(n - 3)
              local_changed = true
              reduced = true
              continue
            }
            _ => ()
          }
        }
      }
      // 4-instruction window: [pure v1, pure v2, i32.const c, select] -> [v1 or v2]
      if n >= 4 {
        match (out[n - 4], out[n - 3], out[n - 2], out[n - 1]) {
          (v1, v2, I32Const(c), Select)
          | (v1, v2, I32Const(c), SelectTyped(_)) =>
            if is_pure_single_push(v1) && is_pure_single_push(v2) {
              ignore(out.pop())
              ignore(out.pop())
              ignore(out.pop())
              ignore(out.pop())
              out.push(if c != 0 { v1 } else { v2 })
              local_changed = true
              reduced = true
              continue
            }
          _ => ()
        }
      }
      // 3-instruction window: binary constant folding
      if n >= 3 {
        match (out[n - 3], out[n - 2], out[n - 1]) {
          (I32Const(a), I32Const(b), NumOp(op)) =>
            match fold_i32_binary(a, b, op) {
              Some(folded) => {
                ignore(out.pop())
                ignore(out.pop())
                ignore(out.pop())
                out.push(folded)
                local_changed = true
                reduced = true
                continue
              }
              None => ()
            }
          (I64Const(a), I64Const(b), NumOp(op)) =>
            match fold_i64_binary(a, b, op) {
              Some(folded) => {
                ignore(out.pop())
                ignore(out.pop())
                ignore(out.pop())
                out.push(folded)
                local_changed = true
                reduced = true
                continue
              }
              None => ()
            }
          (NumOp(op), NumOp(b'\x45'), NumOp(b'\x45')) if is_bool_result_op(op) => {
            ignore(out.pop())
            ignore(out.pop())
            local_changed = true
            reduced = true
            continue
          }
          (
            I32Const(0),
            NumOp(b'\x47'),
            If(_, _, _)
            | BrIf(_)
            | Select
            | SelectTyped(_) as consumer,
          ) => {
            ignore(out.pop())
            ignore(out.pop())
            ignore(out.pop())
            out.push(consumer)
            local_changed = true
            reduced = true
            continue
          }
          _ => ()
        }
      }
      // 2-instruction window: unary folds, algebraic identities, local/branch/WasmGC peepholes
      if n >= 2 {
        if out[n - 1] is NumOp(op) &&
          op is (b'\x6c' | b'\x6e' | b'\x70' | b'\x7e' | b'\x80' | b'\x82') &&
          reduce_integer_power(out, op, context) {
          local_changed = true
          reduced = true
          continue
        }
        match (out[n - 2], out[n - 1]) {
          (I32Const(a), NumOp(op)) =>
            match fold_i32_unary(a, op) {
              Some(folded) => {
                ignore(out.pop())
                ignore(out.pop())
                out.push(folded)
                local_changed = true
                reduced = true
                continue
              }
              None =>
                if a == 0 && is_i32_zero_identity(op) {
                  ignore(out.pop())
                  ignore(out.pop())
                  local_changed = true
                  reduced = true
                  continue
                } else if a == 0 && op == b'\x46' {
                  ignore(out.pop())
                  ignore(out.pop())
                  out.push(NumOp(b'\x45'))
                  local_changed = true
                  reduced = true
                  continue
                } else if a == 1 && op == b'\x6D' {
                  ignore(out.pop())
                  ignore(out.pop())
                  local_changed = true
                  reduced = true
                  continue
                } else if a == -1 && op == b'\x71' {
                  ignore(out.pop())
                  ignore(out.pop())
                  local_changed = true
                  reduced = true
                  continue
                }
            }
          (I64Const(a), NumOp(op)) =>
            match fold_i64_unary(a, op) {
              Some(folded) => {
                ignore(out.pop())
                ignore(out.pop())
                out.push(folded)
                local_changed = true
                reduced = true
                continue
              }
              None =>
                if a == 0L && is_i64_zero_identity(op) {
                  ignore(out.pop())
                  ignore(out.pop())
                  local_changed = true
                  reduced = true
                  continue
                } else if a == 0L && op == b'\x51' {
                  ignore(out.pop())
                  ignore(out.pop())
                  out.push(NumOp(b'\x50'))
                  local_changed = true
                  reduced = true
                  continue
                } else if a == 1L && op == b'\x7F' {
                  ignore(out.pop())
                  ignore(out.pop())
                  local_changed = true
                  reduced = true
                  continue
                } else if a == -1L && op == b'\x83' {
                  ignore(out.pop())
                  ignore(out.pop())
                  local_changed = true
                  reduced = true
                  continue
                }
            }
          // Local peepholes
          (LocalSet(x), LocalGet(y)) if x == y => {
            ignore(out.pop())
            ignore(out.pop())
            out.push(LocalTee(x))
            local_changed = true
            reduced = true
            continue
          }
          (LocalTee(x), Drop) => {
            ignore(out.pop())
            ignore(out.pop())
            out.push(LocalSet(x))
            local_changed = true
            reduced = true
            continue
          }
          (LocalGet(x), LocalSet(y)) if x == y => {
            ignore(out.pop())
            ignore(out.pop())
            local_changed = true
            reduced = true
            continue
          }
          (LocalTee(x), LocalSet(y)) if x == y => {
            ignore(out.pop())
            ignore(out.pop())
            out.push(LocalSet(x))
            local_changed = true
            reduced = true
            continue
          }
          (prev, Drop) if prev is NumOp(_) ||
            prev is Select ||
            prev is SelectTyped(_) ||
            prev is MiscSatTrunc(_) ||
            prev is RefIsNull ||
            prev is RefI31 ||
            prev is RefEq ||
            is_pure_single_push(prev) => {
            let start = pure_stack_value_start(out, n - 1)
            if start >= 0 {
              out.truncate(start)
              local_changed = true
              reduced = true
              continue
            }
          }
          (If(Val(_), t, e), Drop) if without_pure_result(t) is Some(nt) &&
            without_pure_result(e) is Some(ne) &&
            !instrs_branch_to_depth(t, 0U) &&
            !instrs_branch_to_depth(e, 0U) => {
            ignore(out.pop())
            ignore(out.pop())
            out.push(If(Empty, nt, ne))
            local_changed = true
            reduced = true
            continue
          }
          (Block(Val(_), b), Drop) if without_pure_result(b) is Some(nb) &&
            !instrs_branch_to_depth(b, 0U) => {
            ignore(out.pop())
            ignore(out.pop())
            out.push(Block(Empty, nb))
            local_changed = true
            reduced = true
            continue
          }
          (BrIf(label), Br(same)) if label == same => {
            ignore(out.pop())
            ignore(out.pop())
            out.push(Drop)
            out.push(Br(label))
            local_changed = true
            reduced = true
            continue
          }
          // Integer comparison followed by i32.eqz -> inverted comparison (saves 1 byte, excludes float NaN ops)
          (NumOp(cmp_op), NumOp(b'\x45')) =>
            match invert_int_cmp(cmp_op) {
              Some(inv) => {
                ignore(out.pop())
                ignore(out.pop())
                out.push(NumOp(inv))
                local_changed = true
                reduced = true
                continue
              }
              None => ()
            }
          // Constant condition branches, br_table, & if-folding
          (I32Const(c), BrIf(lbl)) => {
            ignore(out.pop())
            ignore(out.pop())
            if c != 0 {
              out.push(Br(lbl))
            }
            local_changed = true
            reduced = true
            continue
          }
          (I32Const(idx), BrTable(targets, def_lbl)) => {
            ignore(out.pop())
            ignore(out.pop())
            let chosen = if idx >= 0 && idx < targets.length() {
              targets[idx]
            } else {
              def_lbl
            }
            out.push(Br(chosen))
            local_changed = true
            reduced = true
            continue
          }
          (I32Const(c), If(bt, then_b, else_b)) => {
            ignore(out.pop())
            ignore(out.pop())
            let chosen = if c != 0 { then_b } else { else_b }
            out.push(Block(bt, chosen))
            local_changed = true
            reduced = true
            continue
          }
          // WasmGC non-null peepholes
          (
            RefAsNonNull
            | RefCast(_)
            | RefFunc(_)
            | StructNew(_)
            | StructNewDefault(_)
            | ArrayNew(_)
            | ArrayNewDefault(_)
            | ArrayNewFixed(_, _)
            | ArrayNewData(_, _)
            | ArrayNewElem(_, _)
            | RefI31,
            RefAsNonNull,
          ) => {
            ignore(out.pop())
            local_changed = true
            reduced = true
            continue
          }
          _ => ()
        }
      }
      // A table whose entries all target the default only consumes its selector.
      if out.last() is Some(BrTable(targets, label)) &&
        targets.iter().all(target => target == label) {
        ignore(out.pop())
        out.push(Drop)
        out.push(Br(label))
        local_changed = true
        reduced = true
      }
    }
  }
  if !child_changed && !local_changed {
    instrs
  } else {
    out
  }
}

///|
fn pass_peephole_dirty(
  mod : WasmModule,
  dirty : Array[Bool]?,
) -> (WasmModule, Array[Bool]) {
  let out_changed : Array[Bool] = Array::make(mod.codes.length(), false)
  let context = Some((mod, mod.flat_types()))
  let new_codes : Array[FuncBody] = []
  let mut any = false
  for i, fb in mod.codes {
    let run = match dirty {
      Some(d) => d[i]
      None => true
    }
    if run {
      let nb = peephole_seq(fb.body, context~)
      if !physical_equal(nb, fb.body) && nb != fb.body {
        any = true
        out_changed[i] = true
        new_codes.push({ locals: fb.locals, body: nb, })
        continue
      }
    }
    new_codes.push(fb)
  }
  if !any {
    (mod, out_changed)
  } else {
    ({ ..mod, codes: new_codes, }, out_changed)
  }
}

///|
/// Pass 3: Constant folding, algebraic identities, local.tee fusion, constant branch folding, and WasmGC peepholes.
pub fn pass_peephole(mod : WasmModule) -> WasmModule {
  let (next, _) = pass_peephole_dirty(mod, None)
  next
}
