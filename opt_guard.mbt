///|
// Share a cold trap exit without speculating either condition. A branch
// to the outer void block discards the same stack as unreachable. The
// original function label must have no incoming branches (including EH).
fn compact_guard_exits(
  fb : FuncBody,
  result : ValType?,
  params : Array[ValType],
) -> FuncBody {
  let mut count = 0
  let mut returns = false
  fn scan(seq : Array[Instr]) -> Unit {
    for ins in seq {
      match ins {
        If(Empty, [Unreachable], []) => count += 1
        If(Empty, [LocalGet(_), Return], []) => returns = true
        Block(_, b) | Loop(_, b) | TryTable(_, _, b) => scan(b)
        If(_, t, e) => {
          scan(t)
          scan(e)
        }
        _ => ()
      }
    }
  }
  scan(fb.body)
  let share = count >= 3 && !instrs_branch_to_depth(fb.body, 0U)
  if !share && !(returns && result is Some(_)) {
    return fb
  }
  fn local_type(x : UInt32) -> ValType? {
    let n = params.length().reinterpret_as_uint()
    if x < n {
      return Some(params[x.reinterpret_as_int()])
    }
    let mut slot = x - n
    for group in fb.locals {
      if slot < group.count {
        return Some(group.val_type)
      }
      slot -= group.count
    }
    None
  }
  fn rewrite(seq : Array[Instr], depth : UInt32) -> Array[Instr] {
    let out : Array[Instr] = Array(capacity=seq.length())
    for i = 0; i < seq.length(); {
      match seq[i] {
        If(Empty, [Unreachable], []) if share => out.push(BrIf(depth))
        // A tee leaves x on the stack. Duplicate it for the field test,
        // then use the original both as branch argument and fallthrough.
        // br_if types the latter as the label result, so require equality.
        If(Empty, [LocalGet(x), Return], []) if result is Some(_) &&
          seq.get(i + 1) == Some(LocalGet(x)) &&
          i >= 4 &&
          seq[i - 4] == LocalTee(x) &&
          seq[i - 3] is (StructGet(_, _) | StructGetS(_, _) | StructGetU(_, _)) &&
          seq[i - 2] is I32Const(_) &&
          seq[i - 1] is NumOp(op) &&
          op >= b'\x46' &&
          op <= b'\x4f' &&
          local_type(x) == result => {
          out.truncate(out.length() - 3)
          out.push(LocalGet(x))
          for k in (i - 3)..<i {
            out.push(seq[k])
          }
          out.push(BrIf(if share { depth + 1U } else { depth }))
          continue i + 2
        }
        Block(bt, b) => out.push(Block(bt, rewrite(b, depth + 1U)))
        Loop(bt, b) => out.push(Loop(bt, rewrite(b, depth + 1U)))
        TryTable(bt, cs, b) =>
          out.push(TryTable(bt, cs, rewrite(b, depth + 1U)))
        If(bt, t, e) =>
          out.push(If(bt, rewrite(t, depth + 1U), rewrite(e, depth + 1U)))
        ins => out.push(ins)
      }
      continue i + 1
    }
    out
  }
  let body = rewrite(fb.body, 0U)
  let next = if share {
    if !(body.last() is Some(last) && is_unconditional_terminator(last)) {
      body.push(Return)
    }
    { ..fb, body: [Block(Empty, body), Unreachable], }
  } else {
    { ..fb, body, }
  }
  if func_body_len(next) < func_body_len(fb) {
    next
  } else {
    fb
  }
}

///|
fn pass_guard_exits(mod : WasmModule) -> WasmModule {
  let mut changed = false
  let types = mod.flat_types()
  let codes = mod.codes.mapi((i, fb) => {
    let (result, params) = if mod.func_types.get(i) is Some(tid) &&
      types.get(tid.reinterpret_as_int()) is Some(st) &&
      st.comp is Func(ps, [r]) {
      (Some(r), ps)
    } else {
      (None, [])
    }
    let next = compact_guard_exits(fb, result, params)
    if !physical_equal(next, fb) {
      changed = true
    }
    next
  })
  if changed {
    { ..mod, codes, }
  } else {
    mod
  }
}
