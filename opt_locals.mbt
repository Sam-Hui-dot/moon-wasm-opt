///|
fn count_local_uses(instrs : Array[Instr], counts : FixedArray[Int32]) -> Unit {
  for ins in instrs {
    match ins {
      LocalGet(l) | LocalSet(l) | LocalTee(l) =>
        if l < counts.length().reinterpret_as_uint() {
          counts[l.reinterpret_as_int()] += 1
        }
      Block(_, b) | Loop(_, b) | TryTable(_, _, b) =>
        count_local_uses(b, counts)
      If(_, t, e) => {
        count_local_uses(t, counts)
        count_local_uses(e, counts)
      }
      _ => ()
    }
  }
}

///|
fn remap_locals_in_instrs(
  instrs : Array[Instr],
  remap : FixedArray[UInt32],
) -> Array[Instr] {
  let out : Array[Instr] = Array(capacity=instrs.length())
  for ins in instrs {
    let rw : Instr = match ins {
      LocalGet(l) => LocalGet(remap.get(l.reinterpret_as_int()).unwrap_or(l))
      LocalSet(l) => LocalSet(remap.get(l.reinterpret_as_int()).unwrap_or(l))
      LocalTee(l) => LocalTee(remap.get(l.reinterpret_as_int()).unwrap_or(l))
      Block(bt, b) => Block(bt, remap_locals_in_instrs(b, remap))
      Loop(bt, b) => Loop(bt, remap_locals_in_instrs(b, remap))
      If(bt, t, e) =>
        If(
          bt,
          remap_locals_in_instrs(t, remap),
          remap_locals_in_instrs(e, remap),
        )
      TryTable(bt, c, b) => TryTable(bt, c, remap_locals_in_instrs(b, remap))
      other => other
    }
    out.push(rw)
  }
  out
}

///|
fn val_type_order_key(vt : ValType) -> String {
  format_val_type(vt)
}

///|
fn lex_cmp_str(a : String, b : String) -> Int32 {
  let n = if a.length() < b.length() { a.length() } else { b.length() }
  for i in 0..<n {
    let ca = a.code_unit_at(i)
    let cb = b.code_unit_at(i)
    if ca != cb {
      return ca.compare(cb)
    }
  }
  a.length().compare(b.length())
}

///|
fn def_param_count(
  mod : WasmModule,
  def_i : Int32,
  flat_types : Array[SubType],
) -> UInt32 {
  let tidx = mod.func_types[def_i].reinterpret_as_int()
  if tidx >= 0 && tidx < flat_types.length() {
    match flat_types[tidx].comp {
      Func(params, _) => params.length().reinterpret_as_uint()
      _ => 0U
    }
  } else {
    0U
  }
}

///|
fn optimize_func_locals(fb : FuncBody, param_count : UInt32) -> FuncBody {
  if fb.locals.is_empty() {
    return fb
  }
  let mut total = param_count.to_uint64()
  for g in fb.locals {
    total += g.count.to_uint64()
  }
  // Avoid allocating a dense table for pathological declaration runs.
  if total > 50000UL {
    return fb
  }
  let counts = FixedArray::make(total.to_int(), 0)
  count_local_uses(fb.body, counts)

  // Below the first index LEB boundary, reordering fully used locals
  // cannot save bytes if every type already has a single declaration.
  if fb.locals.length() <= 16 {
    let mut next = param_count
    let mut packed = true
    for i, group in fb.locals {
      if next + group.count > 128U || group.count == 0U {
        packed = false
        break
      }
      for j in 0..<i {
        if fb.locals[j].val_type == group.val_type {
          packed = false
          break
        }
      }
      for _ in 0U..<group.count {
        if counts[next.reinterpret_as_int()] == 0 {
          packed = false
          break
        }
        next += 1U
      }
      if !packed {
        break
      }
    }
    if packed {
      return fb
    }
  }
  // Format the sort key once per declaration group.
  let used : Array[(UInt32, ValType, Int32, String)] = []
  let mut idx = param_count
  for lg in fb.locals {
    let n = lg.count.reinterpret_as_int()
    let key = val_type_order_key(lg.val_type)
    for _ in 0..<n {
      let c = counts[idx.reinterpret_as_int()]
      if c > 0 {
        used.push((idx, lg.val_type, c, key))
      }
      idx += 1U
    }
  }

  if used.is_empty() {
    return { locals: [], body: fb.body, }
  }

  // Partition into hot (<128 index budget for 1-byte LEB128) and cold, then group by ValType
  // to minimize BOTH LEB128 operand bytes AND LocalGroup declaration header entries!
  used.sort_by((a, b) => {
    let cc = b.2.compare(a.2)
    if cc != 0 {
      cc
    } else {
      a.0.compare(b.0)
    }
  })

  let budget = 128 - param_count.reinterpret_as_int()
  let hot_cut = if budget > 0 && used.length() > budget {
    budget
  } else {
    used.length()
  }
  let hot : Array[(UInt32, ValType, Int32, String)] = []
  let cold : Array[(UInt32, ValType, Int32, String)] = []
  for i, item in used {
    if i < hot_cut {
      hot.push(item)
    } else {
      cold.push(item)
    }
  }
  // Within hot and cold tiers, group identical ValTypes together for minimal LocalGroup encoding
  hot.sort_by((a, b) => {
    let tc = lex_cmp_str(a.3, b.3)
    if tc != 0 {
      tc
    } else {
      b.2.compare(a.2)
    }
  })
  cold.sort_by((a, b) => {
    let tc = lex_cmp_str(a.3, b.3)
    if tc != 0 {
      tc
    } else {
      b.2.compare(a.2)
    }
  })

  let ordered : Array[(UInt32, ValType, Int32, String)] = []
  for x in hot {
    ordered.push(x)
  }
  for x in cold {
    ordered.push(x)
  }

  let remap = FixedArray::makei(counts.length(), i => i.reinterpret_as_uint())
  let new_groups : Array[LocalGroup] = []
  let mut next_idx = param_count
  let mut changed = false
  for item in ordered {
    let (old_idx, vt, _, _) = item
    remap[old_idx.reinterpret_as_int()] = next_idx
    if old_idx != next_idx {
      changed = true
    }
    next_idx += 1U
    if !new_groups.is_empty() &&
      new_groups[new_groups.length() - 1].val_type == vt {
      let last = new_groups[new_groups.length() - 1]
      new_groups[new_groups.length() - 1] = {
        count: last.count + 1U,
        val_type: vt,
      }
    } else {
      new_groups.push({ count: 1U, val_type: vt, })
    }
  }

  if !changed && new_groups == fb.locals {
    return fb
  }
  // Only the local declaration and index widths can change. Reject
  // neutral permutations before rebuilding any instruction arrays.
  let mut delta = local_decl_size(new_groups) - local_decl_size(fb.locals)
  if counts.length() > 128 {
    for item in ordered {
      let old = item.0
      delta += item.2 *
        (
          uleb128_u32_len(remap[old.reinterpret_as_int()]) -
          uleb128_u32_len(old)
        )
    }
  }
  if delta >= 0 {
    return fb
  }
  let new_body = if changed {
    remap_locals_in_instrs(fb.body, remap)
  } else {
    fb.body
  }
  { locals: new_groups, body: new_body, }
}

///|
fn pass_local_opt_dirty(
  mod : WasmModule,
  dirty : Array[Bool]?,
) -> (WasmModule, Array[Bool]) {
  let out_changed : Array[Bool] = Array::make(mod.codes.length(), false)
  let flat_types = mod.flat_types()
  let new_codes : Array[FuncBody] = []
  let mut changed = false
  for i, fb in mod.codes {
    let run = match dirty {
      Some(d) => d[i]
      None => true
    }
    if run {
      let pcnt = def_param_count(mod, i, flat_types)
      let opt = optimize_func_locals(fb, pcnt)
      if !physical_equal(opt, fb) && opt != fb {
        changed = true
        out_changed[i] = true
        new_codes.push(opt)
        continue
      }
    }
    new_codes.push(fb)
  }
  if !changed {
    (mod, out_changed)
  } else {
    ({ ..mod, codes: new_codes, }, out_changed)
  }
}

///|
/// Pass 4: Remove unused locals, prioritize hot locals into 1-byte LEB128 slots, and coalesce LocalGroups by type.
pub fn pass_local_opt(mod : WasmModule) -> WasmModule {
  let (next, _) = pass_local_opt_dirty(mod, None)
  next
}
