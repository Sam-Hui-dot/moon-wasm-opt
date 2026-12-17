///|
// A comparison over simple reads is safe to compute even on the skipped
// path. For a field read, the receiver must be statically non-null.
fn eager_predicate(seq : Array[Instr], locals : Array[ValType]) -> Bool {
  guard seq.last() is Some(last) && is_guaranteed_bool_producer(last) else {
    return false
  }
  for i in 0..<(seq.length() - 1) {
    match seq[i] {
      StructGet(_, _) | StructGetS(_, _) | StructGetU(_, _) | ArrayLen =>
        if !(i > 0 &&
          seq[i - 1] is LocalGet(x) &&
          locals.get(x.reinterpret_as_int()) is Some(Ref(_))) {
          return false
        }
      op => if !is_select_reorder_safe(op) { return false }
    }
  }
  true
}

///|
// Both results must be canonical booleans: an arbitrary nonzero i32
// condition would otherwise leak high bits through the bitwise operation.
fn combine_predicates(
  out : Array[Instr],
  yes : Array[Instr],
  no : Array[Instr],
  locals : Array[ValType],
) -> Bool {
  guard out.last() is Some(cond) && is_guaranteed_bool_producer(cond) else {
    return false
  }
  if yes is [I32Const(1)] && eager_predicate(no, locals) {
    out.append(no)
    out.push(NumOp(b'\x72'))
    return true
  }
  if no is [I32Const(0)] && eager_predicate(yes, locals) {
    out.append(yes)
    out.push(NumOp(b'\x71'))
    return true
  }
  false
}

///|
priv struct BranchTemplate {
  body : FuncBody
  params : Array[ValType]
  mut count : Int32
  mut target : UInt32?
}

///|
// A void if has just one input and no live stack output. Capture local
// reads after the condition, leaving all effects and traps inside the
// original arms. The flat whitelist excludes writes to locals, jumps,
// tail calls and exception control. Bound work even on deeply nested code.
fn branch_template(
  ins : Instr,
  locals : Array[ValType],
) -> (Bytes, BranchTemplate, Array[Instr])? {
  let params : Array[ValType] = [I32]
  let args : Array[Instr] = []
  let mut budget = 48
  fn capture(seq : Array[Instr]) -> Array[Instr]? {
    let out = []
    for op in seq {
      budget -= 1
      if budget < 0 {
        return None
      }
      match op {
        If(bt, t, e) => {
          guard capture(t) is Some(a) && capture(e) is Some(b) else {
            return None
          }
          out.push(If(bt, a, b))
        }
        LocalGet(x) => {
          let slot = match args.search(op) {
            Some(i) => i + 1
            None => {
              guard locals.get(x.reinterpret_as_int()) is Some(ty) else {
                return None
              }
              args.push(op)
              params.push(ty)
              args.length()
            }
          }
          out.push(LocalGet(slot.reinterpret_as_uint()))
        }
        _ => {
          if outline_token(op) == 0UL {
            return None
          }
          out.push(op)
        }
      }
    }
    Some(out)
  }
  guard capture([ins]) is Some([branch]) else { return None }
  let size = instr_encoded_size(branch)
  if size <= args.length() * 2 + 3 {
    return None
  }
  let key = BinWriter::new()
  write_comp_type(key, Func(params, []))
  write_instr(key, branch)
  let body : FuncBody = { locals: [], body: [LocalGet(0U), branch], }
  Some((key.to_bytes(), { body, params, count: 0, target: None, }, args))
}

///|
fn pass_outline_branches(mod : WasmModule) -> WasmModule {
  if !can_renumber(mod, false) {
    return mod
  }
  let groups = mod.type_groups.copy()
  let funcs = mod.func_types.copy()
  let codes = mod.codes.copy()
  let patterns : Map[Bytes, BranchTemplate] = Map([])
  let types = mod.flat_types()
  let imports = mod.imported_func_count()
  for emit in [false, true] {
    for i, fb in mod.codes {
      guard build_func_local_types(mod, i, types) is Some((_, locals)) else {
        continue
      }
      let mut replaced = false
      fn visit(seq : Array[Instr]) -> Array[Instr] {
        let out = []
        for ins in seq {
          if ins is If(Empty, _, _) &&
            branch_template(ins, locals) is Some((key, candidate, args)) {
            // Claim maximal non-overlapping regions on both traversals.
            if !emit {
              let pattern = patterns.get(key).unwrap_or(candidate)
              pattern.count += 1
              patterns[key] = pattern
              continue
            }
            let pattern = patterns[key]
            let gain = instr_encoded_size(ins) -
              3 -
              args.fold(init=0, (sum, op) => sum + instr_encoded_size(op))
            if pattern.count >= 2 && gain * pattern.count > key.length() + 12 {
              if pattern.target is None {
                pattern.target = Some(
                  imports + funcs.length().reinterpret_as_uint(),
                )
                funcs.push(find_or_add_func_type(groups, pattern.params, []))
                codes.push(pattern.body)
              }
              replaced = true
              out.append(args)
              out.push(Call(pattern.target.unwrap()))
            } else {
              out.push(ins)
            }
            continue
          }
          match ins {
            If(bt, t, e) => out.push(If(bt, visit(t), visit(e)))
            Block(bt, b) => out.push(Block(bt, visit(b)))
            Loop(bt, b) => out.push(Loop(bt, visit(b)))
            TryTable(bt, c, b) => out.push(TryTable(bt, c, visit(b)))
            _ => out.push(ins)
          }
        }
        out
      }
      let body = visit(fb.body)
      if replaced {
        codes[i] = { ..fb, body, }
      }
    }
  }
  if codes.length() == mod.codes.length() {
    return mod
  }
  let result = { ..mod, type_groups: groups, func_types: funcs, codes, }
  validate_decoded(result, None, unchanged_from=mod.codes) catch {
    _ => return mod
  }
  result
}
