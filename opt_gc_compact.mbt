///|
// Only flat instructions with known effects. A barrier or a pop below
// the starting height would expose a value we are trying to leave stacked.
fn compact_stack_effect(
  op : Instr,
  mod : WasmModule,
  types : Array[SubType],
) -> (Int32, Int32)? {
  match op {
    op if is_pure_single_push(op) => Some((0, 1))
    LocalSet(_) | GlobalSet(_) | Drop => Some((1, 0))
    LocalTee(_)
    | RefAsNonNull
    | RefIsNull
    | RefCast(_)
    | RefCastNull(_)
    | StructGet(_, _)
    | StructGetS(_, _)
    | StructGetU(_, _)
    | ArrayLen => Some((1, 1))
    StructSet(_, _) => Some((2, 0))
    ArraySet(_) => Some((3, 0))
    ArrayGet(_) | ArrayGetS(_) | ArrayGetU(_) | RefEq => Some((2, 1))
    // Only model the stack. Keep each access, its trap and its order
    // relative to other effects. Neither opcode is safe to speculate.
    MemOp(op, _) if op >= b'\x28' && op <= b'\x35' => Some((1, 1))
    MemOp(op, _) if op >= b'\x36' && op <= b'\x3e' => Some((2, 0))
    NumOp(code) => Some((numeric_arity(code), 1))
    Select | SelectTyped([_]) => Some((3, 1))
    _ => outline_trap_instr_delta(op, mod, types)
  }
}

///|
// Keep the producer exactly where it was, including traps and calls.
// With other reads (including exceptional exits) preserve the write too.
fn stackify_local(
  seq : Array[Instr],
  i : Int32,
  x : UInt32,
  mod : WasmModule,
  types : Array[SubType],
) -> Int32 {
  let mut height = 0
  for j in (i + 1)..<seq.length().min(i + 33) {
    match seq[j] {
      LocalGet(l) if l == x => return if height == 0 { j } else { -1 }
      LocalSet(l) | LocalTee(l) if l == x => return -1
      op => {
        guard compact_stack_effect(op, mod, types) is Some((take, give)) &&
          take >= 0 &&
          height >= take else {
          return -1
        }
        height += give - take
      }
    }
  }
  -1
}

///|
// A shared statement may run before a single local condition only if
// it leaves that local alone. Calls cannot mutate their caller's locals.
fn common_statement(
  yes : Array[Instr],
  no : Array[Instr],
  cond : UInt32,
  mod : WasmModule,
  types : Array[SubType],
) -> Int32 {
  let mut height = 0
  let mut cut = 0
  for i in 0..<yes.length().min(no.length()).min(32) {
    let op = yes[i]
    if op != no[i] || (op is (LocalSet(l) | LocalTee(l)) && l == cond) {
      break
    }
    guard compact_stack_effect(op, mod, types) is Some((take, give)) &&
      take >= 0 &&
      height >= take else {
      break
    }
    height += give - take
    if height == 0 {
      cut = i + 1
    }
  }
  cut
}

///|
// A shared memory may grow concurrently. Its size is discardable, but
// reading it at a different point is not a safe speculation.
fn speculative_start(seq : Array[Instr], end : Int32) -> Int32 {
  let pos = pure_stack_value_start(seq, end)
  if pos >= 0 {
    for i in pos..<end {
      if seq[i] is (MemorySize(_) | TableSize(_)) {
        return -1
      }
    }
  }
  pos
}

///|
fn compact_if(
  out : Array[Instr],
  bt : BlockType,
  yes : Array[Instr],
  no : Array[Instr],
  mod : WasmModule,
  types : Array[SubType],
  locals : Array[ValType],
) -> Unit {
  if bt is TypeIdx(_) {
    out.push(If(bt, yes, no))
    return
  }
  if bt == Empty &&
    no.is_empty() &&
    yes.last() is Some(If(Empty, body, [])) &&
    out.last() is Some(a) &&
    is_guaranteed_bool_producer(a) &&
    yes.length() >= 2 &&
    is_guaranteed_bool_producer(yes[yes.length() - 2]) &&
    speculative_start(yes, yes.length() - 1) == 0 {
    // Both operands are canonical 0/1. Branches to either of the
    // original if labels now target the same continuation.
    for i in 0..<(yes.length() - 1) {
      out.push(yes[i])
    }
    out.push(NumOp(b'\x71'))
    out.push(If(Empty, dec_branch_depths(body, 1U), []))
    return
  }
  if yes.is_empty() || no.is_empty() {
    out.push(If(bt, yes, no))
    return
  }
  if out.last() is Some(LocalGet(cond)) && yes[0] == no[0] {
    let cut = common_statement(yes, no, cond, mod, types)
    if cut > 0 {
      ignore(out.pop())
      for i in 0..<cut {
        out.push(yes[i])
      }
      out.push(LocalGet(cond))
      out.push(If(bt, yes[cut:].to_owned(), no[cut:].to_owned()))
      return
    }
  }
  let t = yes[yes.length() - 1]
  let e = no[no.length() - 1]
  if (
      t == e || is_unconditional_terminator(t) || is_unconditional_terminator(e)
    ) &&
    !instrs_branch_to_depth(yes, 0U) &&
    !instrs_branch_to_depth(no, 0U) {
    // A bare branch from a parameterless arm cannot carry values.
    if t is Br(d) && yes.length() == 1 {
      out.push(BrIf(d - 1U))
      out.append(dec_branch_depths(no, 1U))
      return
    }
    if e is Br(d) && no.length() == 1 {
      if out.last() is Some(NumOp(op)) && invert_int_cmp(op) is Some(inv) {
        ignore(out.pop())
        out.push(NumOp(inv))
      } else if out.last() == Some(NumOp(b'\x45')) {
        ignore(out.pop())
      } else {
        out.push(NumOp(b'\x45'))
      }
      out.push(BrIf(d - 1U))
      out.append(dec_branch_depths(yes, 1U))
      return
    }
    if is_unconditional_terminator(t) {
      out.push(If(Empty, yes, []))
      out.append(dec_branch_depths(no, 1U))
      return
    }
    if is_unconditional_terminator(e) {
      if out.last() is Some(NumOp(op)) && invert_int_cmp(op) is Some(inv) {
        ignore(out.pop())
        out.push(NumOp(inv))
        out.push(If(Empty, no, []))
        out.append(dec_branch_depths(yes, 1U))
        return
      }
      if out.last() == Some(NumOp(b'\x45')) {
        ignore(out.pop())
        out.push(If(Empty, no, []))
        out.append(dec_branch_depths(yes, 1U))
        return
      }
      if bt is Val(Ref(_) | RefNull(_)) {
        out.push(NumOp(b'\x45'))
        out.push(If(Empty, no, []))
        out.append(dec_branch_depths(yes, 1U))
        return
      }
    }
    if t == e {
      let input = match t {
        LocalSet(x) if bt == Empty => locals.get(x.reinterpret_as_int())
        StructGet(idx, field)
        | StructGetS(idx, field)
        | StructGetU(idx, field) if bt is Val(result) &&
          types.get(idx.reinterpret_as_int()) is Some(st) &&
          st.comp is Struct(fields) &&
          fields.get(field.reinterpret_as_int()) is Some(ft) &&
          (t is StructGet(_, _)) == (ft.storage is Val(_)) &&
          validation_unpack(ft.storage) == result =>
          Some(RefNull(Concrete(idx)))
        Call(f) if mod.func_type_index(f) is Some(idx) &&
          types.get(idx.reinterpret_as_int()) is Some(st) &&
          st.comp is Func([param], results) &&
          (
            (bt == Empty && results.is_empty()) ||
            (bt is Val(result) && results is [r] && r == result)
          ) => Some(param)
        _ => None
      }
      if input is Some(vt) {
        out.push(If(Val(vt), pop_last_n(yes, 1), pop_last_n(no, 1)))
        out.push(t)
        return
      }
    }
  }
  if bt is Val(vt) &&
    speculative_start(yes, yes.length()) == 0 &&
    speculative_start(no, no.length()) == 0 {
    let pos = speculative_start(out, out.length())
    if pos >= 0 {
      let condition = out[pos:].to_owned()
      out.truncate(pos)
      out.append(yes)
      out.append(no)
      out.append(condition)
      out.push(
        if is_scalar_select_valtype(vt) || vt == V128 {
          Select
        } else {
          SelectTyped([vt])
        },
      )
      return
    }
  }
  out.push(If(bt, yes, no))
}

///|
fn pass_gc_compact(mod : WasmModule, predicates~ : Bool = false) -> WasmModule {
  let types = mod.flat_types()
  let codes = mod.codes.copy()
  let mut changed = false
  for i, fb in mod.codes {
    guard build_func_local_types(mod, i, types) is Some((params, locals)) else {
      continue
    }
    let reads = FixedArray::make(locals.length(), 0)
    count_local_rw_v2(fb.body, reads, FixedArray::make(0, 0))
    fn rewrite(seq : Array[Instr]) -> Array[Instr] {
      let out : Array[Instr] = Array(capacity=seq.length())
      for j = 0; j < seq.length(); {
        match seq[j] {
          Block(bt, b) => out.push(Block(bt, rewrite(b)))
          Loop(bt, b) => out.push(Loop(bt, rewrite(b)))
          TryTable(bt, cs, b) => out.push(TryTable(bt, cs, rewrite(b)))
          If(bt, t, e) => {
            let yes = rewrite(t)
            let no = rewrite(e)
            if !(predicates &&
              bt == Val(I32) &&
              combine_predicates(out, yes, no, locals)) {
              // Split short-circuit trap guard without i32.or:
              // `c1; if (result i32) [1] else [c2] end; if [unreachable] end`
              // -> `c1; if [unreachable] end; c2; if [unreachable] end`
              // Preserves short-circuiting and fused branch comparison in V8 while
              // removing the value-producing if/else phi and `i32.const 1`.
              if bt == Val(I32) &&
                yes is [I32Const(1)] &&
                !no.is_empty() &&
                !instrs_branch_to_depth(no, 0U) &&
                seq.get(j + 1) == Some(If(Empty, [Unreachable], [])) {
                out.push(If(Empty, [Unreachable], []))
                out.append(dec_branch_depths(no, 1U))
              } else {
                compact_if(out, bt, yes, no, mod, types, locals)
              }
            }
          }
          LocalSet(x) => {
            let end = stackify_local(seq, j, x, mod, types)
            if end >= 0 {
              if reads.get(x.reinterpret_as_int()) != Some(1) {
                out.push(LocalTee(x))
              }
              for k in (j + 1)..<end {
                out.push(seq[k])
              }
              continue end + 1
            }
            out.push(seq[j])
          }
          op => out.push(op)
        }
        continue j + 1
      }
      out
    }
    let body = rewrite(fb.body)
    if body != fb.body {
      let next = optimize_func_locals(
        { ..fb, body: peephole_seq(body), },
        params,
      )
      if func_body_len(next) < func_body_len(fb) {
        codes[i] = next
        changed = true
      }
    }
  }
  if !changed {
    return mod
  }
  let candidate = { ..mod, codes, }
  validate_decoded(candidate, None, unchanged_from=mod.codes) catch {
    _ => return mod
  }
  candidate
}

///|
/// In "producer; set x; args; get x", put the independent arguments
/// below the producer instead. Move constants, caller-local reads and
/// optionally non-trapping integer expressions built from those values.
/// The producer itself can trap or call, but must leave exactly one value.
fn forward_operand(
  out : Array[Instr],
  seq : Array[Instr],
  pos : Int32,
  x : UInt32,
  mod : WasmModule,
  types : Array[SubType],
  structured : Bool,
  arithmetic : Bool,
) -> Int32 {
  let mut height = 0
  for j in (pos + 1)..<seq.length().min(pos + 9) {
    match seq[j] {
      LocalGet(y) if y == x => {
        if j > pos + 1 {
          // A single-result, parameterless block cannot consume an
          // argument below it. Include the condition in an if producer.
          let start = match out.last() {
            Some(Block(Val(_), _) | Loop(Val(_), _)) if structured =>
              out.length() - 1
            Some(If(Val(_), _, _)) if structured =>
              stack_value_start(out, out.length() - 1, mod, types)
            _ => stack_value_start(out, out.length(), mod, types)
          }
          if start < 0 {
            return -1
          }
          // Check writes inside both arms as well as condition tees. Calls cannot
          // change caller locals, even when they reenter the module.
          for k in start..<out.length() {
            if out[k] is (LocalTee(_) | Block(_, _) | Loop(_, _) | If(_, _, _)) {
              for a in (pos + 1)..<j {
                if seq[a] is LocalGet(src) && instr_writes_local(out[k], src) {
                  return -1
                }
              }
            }
          }
          let producer = out[start:].to_owned()
          out.truncate(start)
          for k in (pos + 1)..<j {
            out.push(seq[k])
          }
          out.append(producer)
        }
        // Keep the write until liveness has checked all exits and backedges.
        out.push(LocalTee(x))
        return j
      }
      LocalGet(_)
      | I32Const(_)
      | I64Const(_)
      | F32Const(_)
      | F64Const(_)
      | RefNull(_)
      | RefFunc(_) => height += 1
      NumOp(op) if arithmetic &&
        height >= 2 &&
        (
          (op >= b'\x6a' && op <= b'\x6c') ||
          (op >= b'\x71' && op <= b'\x78') ||
          (op >= b'\x7c' && op <= b'\x7e') ||
          (op >= b'\x83' && op <= b'\x8a')
        ) => height -= 1
      _ => break
    }
  }
  -1
}

///|
fn pass_forward_operands(
  mod : WasmModule,
  structured~ : Bool = false,
  arithmetic~ : Bool = false,
  before_dse~ : Bool = false,
) -> WasmModule {
  let types = mod.flat_types()
  let codes = mod.codes.copy()
  let mut changed = false
  for i, fb in mod.codes {
    let mut forwarded = false
    let local_info = if before_dse {
      build_func_local_types(mod, i, types)
    } else {
      None
    }
    fn rewrite(seq : Array[Instr]) -> Array[Instr] {
      let out : Array[Instr] = Array(capacity=seq.length())
      for j = 0; j < seq.length(); {
        match seq[j] {
          Block(bt, b) => out.push(Block(bt, rewrite(b)))
          Loop(bt, b) => out.push(Loop(bt, rewrite(b)))
          TryTable(bt, cs, b) => out.push(TryTable(bt, cs, rewrite(b)))
          If(bt, t, e) => {
            let yes = rewrite(t)
            let no = rewrite(e)
            if local_info is Some((_, locals)) {
              compact_if(out, bt, yes, no, mod, types, locals)
            } else {
              out.push(If(bt, yes, no))
            }
          }
          LocalSet(x) => {
            let end = forward_operand(
              out, seq, j, x, mod, types, structured, arithmetic,
            )
            if end >= 0 {
              forwarded = true
              continue end + 1
            }
            if before_dse {
              let next = stackify_local(seq, j, x, mod, types)
              if next >= 0 {
                out.push(LocalTee(x))
                for k in (j + 1)..<next {
                  out.push(seq[k])
                }
                continue next + 1
              }
            }
            out.push(seq[j])
          }
          op => out.push(op)
        }
        continue j + 1
      }
      out
    }
    let body = rewrite(fb.body)
    // O1 already runs liveness and local packing next. Leave the tees in
    // place until that sweep can account for exceptional exits and loops.
    if before_dse {
      if body != fb.body {
        codes[i] = { ..fb, body, }
        changed = true
      }
      continue
    }
    guard forwarded &&
      build_func_local_types(mod, i, types) is Some((params, locals)) else {
      continue
    }
    let live = peephole_seq(
      eliminate_dead_local_writes(body, locals),
      context=Some((mod, types)),
    )
    let next = optimize_func_locals({ ..fb, body: live, }, params)
    if func_body_len(next) < func_body_len(fb) {
      codes[i] = next
      changed = true
    }
  }
  if !changed {
    return mod
  }
  let candidate = { ..mod, codes, }
  validate_decoded(candidate, None, unchanged_from=mod.codes) catch {
    _ => return mod
  }
  candidate
}
