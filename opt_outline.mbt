///|
/// Pass 23: Similar-Function Parameterized Merging (`pass_merge_similar_funcs`)
/// supporting both `i32.const` (Linear Wasm) and immutable `global.get` (WasmGC string/closure literals),
/// plus Cold-Block / Trap-Sequence Outlining (`pass_outline`).
fn has_self_ref_instrs(instrs : Array[Instr], self_idx : UInt32) -> Bool {
  for ins in instrs {
    match ins {
      Call(f) | ReturnCall(f) | RefFunc(f) if f == self_idx => return true
      Block(_, b) | Loop(_, b) | TryTable(_, _, b) =>
        if has_self_ref_instrs(b, self_idx) {
          return true
        }
      If(_, t, e) =>
        if has_self_ref_instrs(t, self_idx) || has_self_ref_instrs(e, self_idx) {
          return true
        }
      _ => ()
    }
  }
  false
}

///|
#derive(Eq)
priv enum ParamSlotVal {
  SI32(Int32)
  SI64(Int64)
  SF32(UInt32)
  SF64(UInt64)
  SGlobal(UInt32, ValType)
  SVector(Bytes)
  SCall(UInt32, UInt32)
  SFuncRef(UInt32, UInt32)
}

///|
fn collect_imm_global_types(mod : WasmModule) -> Map[UInt32, ValType] {
  let out : Map[UInt32, ValType] = Map([])
  let mut gidx = 0U
  for imp in mod.imports {
    match imp.desc {
      Global(gt) => {
        if !gt.mutable {
          out[gidx] = gt.val_type
        }
        gidx += 1U
      }
      _ => ()
    }
  }
  for g in mod.globals {
    if !g.global_type.mutable {
      out[gidx] = g.global_type.val_type
    }
    gidx += 1U
  }
  out
}

///|
fn similar_slot(
  instr : Instr,
  globals : Map[UInt32, ValType],
  call_types : Array[UInt32],
) -> ParamSlotVal? {
  match instr {
    I32Const(v) => Some(SI32(v))
    I64Const(v) => Some(SI64(v))
    F32Const(v) => Some(SF32(v))
    F64Const(v) => Some(SF64(v))
    SimdV128Const(v) => Some(SVector(v))
    GlobalGet(g) => globals.get(g).map(ty => SGlobal(g, ty))
    Call(f) if f < call_types.length().reinterpret_as_uint() =>
      Some(SCall(f, call_types[f.reinterpret_as_int()]))
    RefFunc(f) if f < call_types.length().reinterpret_as_uint() =>
      Some(SFuncRef(f, call_types[f.reinterpret_as_int()]))
    _ => None
  }
}

///|
fn skeletonize_slots(
  instrs : Array[Instr],
  globals : Map[UInt32, ValType],
  call_types : Array[UInt32],
  slots : Array[ParamSlotVal],
) -> Array[Instr] {
  instrs.map(ins => {
    if similar_slot(ins, globals, call_types) is Some(slot) {
      slots.push(slot)
      match slot {
        SI32(_) => I32Const(0)
        SI64(_) => I64Const(0L)
        SF32(_) => F32Const(0U)
        SF64(_) => F64Const(0UL)
        SVector(_) =>
          SimdV128Const(
            b"\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00",
          )
        SGlobal(_, _) => GlobalGet(0xffffffffU)
        SCall(_, _) => Call(0xffffffffU)
        SFuncRef(_, _) => RefFunc(0xffffffffU)
      }
    } else {
      match ins {
        Block(bt, b) =>
          Block(bt, skeletonize_slots(b, globals, call_types, slots))
        Loop(bt, b) =>
          Loop(bt, skeletonize_slots(b, globals, call_types, slots))
        If(bt, t, e) => {
          let yes = skeletonize_slots(t, globals, call_types, slots)
          If(bt, yes, skeletonize_slots(e, globals, call_types, slots))
        }
        TryTable(bt, cs, b) =>
          TryTable(bt, cs, skeletonize_slots(b, globals, call_types, slots))
        _ => ins
      }
    }
  })
}

///|
fn materialize_param_helper_body(
  instrs : Array[Instr],
  globals : Map[UInt32, ValType],
  call_types : Array[UInt32],
  num_params : UInt32,
  shift : UInt32,
  replacements : Map[Int32, Array[Instr]],
  cursor : Ref[Int32],
) -> Array[Instr] {
  let out : Array[Instr] = []
  fn nested(body : Array[Instr]) -> Array[Instr] {
    materialize_param_helper_body(
      body, globals, call_types, num_params, shift, replacements, cursor,
    )
  }
  fn shifted_local(idx : UInt32) -> UInt32 {
    if idx >= num_params {
      idx + shift
    } else {
      idx
    }
  }
  for ins in instrs {
    if similar_slot(ins, globals, call_types) is Some(_) {
      let pos = cursor.val
      cursor.val += 1
      if replacements.get(pos) is Some(body) {
        for instr in body {
          out.push(instr)
        }
        continue
      }
    }
    out.push(
      match ins {
        LocalGet(l) => LocalGet(shifted_local(l))
        LocalSet(l) => LocalSet(shifted_local(l))
        LocalTee(l) => LocalTee(shifted_local(l))
        Block(bt, b) => Block(bt, nested(b))
        Loop(bt, b) => Loop(bt, nested(b))
        If(bt, t, e) => {
          let yes = nested(t)
          If(bt, yes, nested(e))
        }
        TryTable(bt, cs, b) => TryTable(bt, cs, nested(b))
        _ => ins
      },
    )
  }
  out
}

///|
fn slot_val_type(s : ParamSlotVal) -> ValType {
  match s {
    SI32(_) | SCall(_, _) => I32
    SI64(_) => I64
    SF32(_) => F32
    SF64(_) => F64
    SGlobal(_, vt) => vt
    SVector(_) => V128
    SFuncRef(_, t) => Ref(Concrete(t))
  }
}

///|
fn slot_argument(anchor : ParamSlotVal, slot : ParamSlotVal) -> Instr {
  match slot {
    SI32(v) => I32Const(v)
    SI64(v) => I64Const(v)
    SF32(v) => F32Const(v)
    SF64(v) => F64Const(v)
    SGlobal(g, _) => GlobalGet(g)
    SVector(v) => SimdV128Const(v)
    SFuncRef(f, _) => RefFunc(f)
    SCall(_, _) => I32Const(if slot == anchor { 0 } else { 1 })
  }
}

///|
priv struct SimilarFuncEntry {
  def_idx : Int32
  body_bytes : Int32
  slots : Array[ParamSlotVal]
}

///|
fn has_tail_call(instrs : Array[Instr]) -> Bool {
  instrs
  .iter()
  .any(ins => {
    match ins {
      ReturnCall(_) | ReturnCallIndirect(_, _) | ReturnCallRef(_) => true
      Block(_, b) | Loop(_, b) | TryTable(_, _, b) => has_tail_call(b)
      If(_, t, e) => has_tail_call(t) || has_tail_call(e)
      _ => false
    }
  })
}

///|
/// Share similar bodies while preserving observable function identities.
pub fn pass_merge_similar_funcs(mod : WasmModule) -> WasmModule {
  merge_similar_slots(mod, false)
}

///|
fn pass_merge_similar_calls(mod : WasmModule) -> WasmModule {
  merge_similar_slots(mod, true)
}

///|
fn merge_similar_slots(mod : WasmModule, merge_calls : Bool) -> WasmModule {
  if mod.codes.length() < 2 {
    return mod
  }
  let flat_types = mod.flat_types()
  let imp_funcs = mod.imported_func_count()
  let imm_globals = collect_imm_global_types(mod)
  let call_types : Array[UInt32] = []
  if merge_calls {
    for imp in mod.imports {
      if imp.desc is Func(tid) {
        call_types.push(tid)
      }
    }
    for tid in mod.func_types {
      call_types.push(tid)
    }
  }

  let buckets : Map[(UInt32, Bytes), Array[SimilarFuncEntry]] = Map([])
  for i, fb in mod.codes {
    let fidx = imp_funcs + i.reinterpret_as_uint()
    if has_self_ref_instrs(fb.body, fidx) {
      continue
    }
    let raw_len = func_body_len(fb)
    if raw_len < 22 {
      continue
    }
    let tidx = mod.func_types[i]
    let slots : Array[ParamSlotVal] = []
    let skel_body = skeletonize_slots(fb.body, imm_globals, call_types, slots)
    if slots.is_empty() {
      continue
    }
    let skel_bytes = encode_func_body({ locals: fb.locals, body: skel_body, })
    let key = (tidx, skel_bytes)
    let entry : SimilarFuncEntry = { def_idx: i, body_bytes: raw_len, slots, }
    match buckets.get(key) {
      Some(arr) => arr.push(entry)
      None => buckets[key] = [entry]
    }
  }

  let new_groups = mod.type_groups.copy()
  let new_func_types = mod.func_types.copy()
  let new_codes = mod.codes.copy()
  let mut any_merged = false
  let bypass : Map[UInt32, (Array[Instr], UInt32)] = Map([])
  let retained = collect_escaped_funcs(mod)
  let call_counts : Map[UInt32, Int32] = Map([])
  for fb in mod.codes {
    count_function_calls(fb.body, call_counts)
  }

  for _, bucket in buckets {
    if bucket.length() < 2 {
      continue
    }
    let used = Array::make(bucket.length(), false)
    for a in 0..<bucket.length() {
      if used[a] {
        continue
      }
      let anchor = bucket[a]
      let ti = mod.func_types[anchor.def_idx].reinterpret_as_int()
      if ti < 0 || ti >= flat_types.length() {
        continue
      }
      let (ps, rs) = match flat_types[ti].comp {
        Func(p, r) => (p, r)
        _ => continue
      }

      let group_idxs : Array[Int32] = [a]
      let varying : Map[Int32, ParamSlotVal] = Map([])
      for b in (a + 1)..<bucket.length() {
        if used[b] {
          continue
        }
        let cand = bucket[b]
        if cand.slots.length() != anchor.slots.length() {
          continue
        }
        let differences : Array[Int32] = []
        let mut ok = true
        for pos, slot in cand.slots {
          let original = anchor.slots[pos]
          if slot == original {
            continue
          }
          if slot_val_type(slot) != slot_val_type(original) {
            ok = false
            break
          }
          if original is SCall(_, original_type) {
            guard slot is SCall(_, other_type) && original_type == other_type else {
              ok = false
              break
            }
            if varying.get(pos) is Some(alternate) && alternate != slot {
              ok = false
              break
            }
          }
          if !varying.contains(pos) {
            differences.push(pos)
          }
          if differences.length() + varying.length() > 32 {
            ok = false
            break
          }
        }
        if ok {
          for pos in differences {
            varying[pos] = cand.slots[pos]
          }
          group_idxs.push(b)
        }
      }
      if group_idxs.length() < 2 ||
        varying.is_empty() ||
        (
          merge_calls &&
          !varying
          .iter()
          .any(entry => entry.1 is (SCall(_, _) | SFuncRef(_, _)))
        ) {
        continue
      }

      let num_p = ps.length().reinterpret_as_uint()
      let replacements : Map[Int32, Array[Instr]] = Map([])
      let helper_ps = ps.copy()
      let argument_vectors : Array[Array[Instr]] = []
      let positions = varying.keys().collect()
      positions.sort()
      for pos in positions {
        let slot = anchor.slots[pos]
        let ty = slot_val_type(slot)
        let values = group_idxs.map(i => {
          slot_argument(slot, bucket[i].slots[pos])
        })
        let mut column = argument_vectors.length()
        for j, args in argument_vectors {
          if helper_ps[ps.length() + j] == ty && args == values {
            column = j
            break
          }
        }
        if column == argument_vectors.length() {
          argument_vectors.push(values)
          helper_ps.push(ty)
        }
        let get : Instr = LocalGet(num_p + column.reinterpret_as_uint())
        if slot is SCall(original, tid) && varying[pos] is SCall(alternate, _) {
          replacements[pos] = [
            get,
            If(TypeIdx(tid), [Call(alternate)], [Call(original)]),
          ]
        } else {
          replacements[pos] = [get]
        }
      }
      if argument_vectors.length() > 16 {
        continue
      }

      let anchor_fb = mod.codes[anchor.def_idx]
      let helper_body = materialize_param_helper_body(
        anchor_fb.body,
        imm_globals,
        call_types,
        num_p,
        argument_vectors.length().reinterpret_as_uint(),
        replacements,
        { val: 0, },
      )
      let helper = { locals: anchor_fb.locals, body: helper_body, }
      let helper_fidx = imp_funcs + new_codes.length().reinterpret_as_uint()
      // Preserve tail-call cycles and keep all observable thunks at their indices.
      let helper_call : Instr = if has_tail_call(anchor_fb.body) {
        ReturnCall(helper_fidx)
      } else {
        Call(helper_fidx)
      }
      let old_type_count = new_groups.length()
      let helper_tid = find_or_add_func_type(new_groups, helper_ps, rs)
      let type_size = BinWriter::sizer()
      if old_type_count != new_groups.length() {
        write_comp_type(type_size, Func(helper_ps, rs))
      }
      let helper_len = func_body_len(helper)
      let mut saved = -helper_len -
        uleb128_u32_len(helper_len.reinterpret_as_uint()) -
        uleb128_u32_len(helper_tid) -
        type_size.length()
      let thunks : Array[(FuncBody, Array[Instr])] = []
      for j, gi in group_idxs {
        let ent = bucket[gi]
        let actuals = argument_vectors.map(values => values[j])
        let thunk_body = ps.mapi((i, _) => LocalGet(i.reinterpret_as_uint()))
        for arg in actuals {
          thunk_body.push(arg)
        }
        thunk_body.push(helper_call)
        let thunk = { locals: [], body: thunk_body, }
        let thunk_len = func_body_len(thunk)
        saved += ent.body_bytes +
          uleb128_u32_len(ent.body_bytes.reinterpret_as_uint()) -
          thunk_len -
          uleb128_u32_len(thunk_len.reinterpret_as_uint())
        thunks.push((thunk, actuals))
      }
      if saved <= 6 {
        if old_type_count != new_groups.length() {
          ignore(new_groups.pop())
        }
        continue
      }
      new_codes.push(helper)
      new_func_types.push(helper_tid)
      for j, gi in group_idxs {
        used[gi] = true
        let ent = bucket[gi]
        let (thunk, actuals) = thunks[j]
        let f = imp_funcs + ent.def_idx.reinterpret_as_uint()
        if !retained.contains(f) && call_counts.get(f) == Some(1) {
          let old_call_bytes = instr_encoded_size(Call(f))
          let bypass_bytes = instr_encoded_size(helper_call) +
            actuals.fold(init=0, (size, ins) => size + instr_encoded_size(ins))
          if bypass_bytes - old_call_bytes < func_body_len(thunk) {
            bypass[f] = (actuals, helper_fidx)
          }
        }
        new_codes[ent.def_idx] = thunk
      }
      any_merged = true
    }
  }

  if !any_merged {
    mod
  } else {
    if !bypass.is_empty() {
      for i, fb in new_codes {
        let body = bypass_similar_thunks(fb.body, bypass)
        if !physical_equal(body, fb.body) {
          new_codes[i] = { ..fb, body, }
        }
      }
    }
    {
      ..mod,
      type_groups: new_groups,
      func_types: new_func_types,
      codes: new_codes,
    }
  }
}

///|
fn count_function_calls(
  seq : Array[Instr],
  counts : Map[UInt32, Int32],
) -> Unit {
  for ins in seq {
    match ins {
      Call(f) | ReturnCall(f) => counts[f] = counts.get(f).unwrap_or(0) + 1
      Block(_, b) | Loop(_, b) | TryTable(_, _, b) =>
        count_function_calls(b, counts)
      If(_, t, e) => {
        count_function_calls(t, counts)
        count_function_calls(e, counts)
      }
      _ => ()
    }
  }
}

///|
fn bypass_similar_thunks(
  seq : Array[Instr],
  bypass : Map[UInt32, (Array[Instr], UInt32)],
) -> Array[Instr] {
  let out : Array[Instr] = []
  let mut changed = false
  fn nested(b : Array[Instr]) -> Array[Instr] {
    let next = bypass_similar_thunks(b, bypass)
    if !physical_equal(next, b) {
      changed = true
    }
    next
  }
  for ins in seq {
    let next : Instr = match ins {
      Call(f) | ReturnCall(f) =>
        match bypass.get(f) {
          Some((args, helper)) => {
            changed = true
            for arg in args {
              out.push(arg)
            }
            if ins is Call(_) {
              Call(helper)
            } else {
              ReturnCall(helper)
            }
          }
          None => ins
        }
      Block(bt, b) => Block(bt, nested(b))
      Loop(bt, b) => Loop(bt, nested(b))
      If(bt, t, e) => If(bt, nested(t), nested(e))
      TryTable(bt, cs, b) => TryTable(bt, cs, nested(b))
      _ => ins
    }
    out.push(next)
  }
  if changed {
    out
  } else {
    seq
  }
}

///|
fn func_sig_arity(
  mod : WasmModule,
  flat_types : Array[SubType],
  fidx : UInt32,
) -> (Int32, Int32)? {
  let mut cur = 0U
  for imp in mod.imports {
    match imp.desc {
      Func(tid) => {
        if cur == fidx {
          let ti = tid.reinterpret_as_int()
          if ti >= 0 && ti < flat_types.length() {
            match flat_types[ti].comp {
              Func(ps, rs) => return Some((ps.length(), rs.length()))
              _ => return None
            }
          }
          return None
        }
        cur += 1U
      }
      _ => ()
    }
  }
  let di = (fidx - cur).reinterpret_as_int()
  if di >= 0 && di < mod.func_types.length() {
    let ti = mod.func_types[di].reinterpret_as_int()
    if ti >= 0 && ti < flat_types.length() {
      match flat_types[ti].comp {
        Func(ps, rs) => return Some((ps.length(), rs.length()))
        _ => return None
      }
    }
  }
  None
}

///|
fn outline_trap_instr_delta(
  ins : Instr,
  mod : WasmModule,
  flat_types : Array[SubType],
) -> (Int32, Int32)? {
  match ins {
    I32Const(_)
    | I64Const(_)
    | F32Const(_)
    | F64Const(_)
    | GlobalGet(_)
    | RefNull(_)
    | RefFunc(_) => Some((0, 1))
    Drop => Some((1, 0))
    Nop => Some((0, 0))
    Call(f) => func_sig_arity(mod, flat_types, f)
    StructNew(t) => {
      let ti = t.reinterpret_as_int()
      if ti >= 0 && ti < flat_types.length() {
        match flat_types[ti].comp {
          Struct(fs) => Some((fs.length(), 1))
          _ => None
        }
      } else {
        None
      }
    }
    StructNewDefault(_) => Some((0, 1))
    ArrayNewFixed(_, n) => Some((n.reinterpret_as_int(), 1))
    ArrayNewData(_, _) | ArrayNewElem(_, _) => Some((2, 1))
    ArrayNew(_) => Some((2, 1))
    ArrayNewDefault(_) => Some((1, 1))
    _ => None
  }
}

///|
fn find_trap_suffix_start(
  instrs : Array[Instr],
  end_idx : Int32,
  mod : WasmModule,
  flat_types : Array[SubType],
) -> Int32 {
  let mut best_start = end_idx
  let mut need = 0
  let mut k = end_idx - 1
  while k >= 0 {
    match outline_trap_instr_delta(instrs[k], mod, flat_types) {
      None => break
      Some((pops, pushes)) => {
        need = pops + (need - pushes).max(0)
        if need == 0 {
          best_start = k
        }
        k -= 1
      }
    }
  }
  best_start
}

///|
fn collect_trap_candidates(
  instrs : Array[Instr],
  mod : WasmModule,
  flat_types : Array[SubType],
  counts : Map[String, (Int32, Int32, Array[Instr])],
) -> Unit {
  for idx, ins in instrs {
    match ins {
      Unreachable => {
        let start = find_trap_suffix_start(instrs, idx, mod, flat_types)
        let len = idx - start + 1
        if len >= 3 {
          let seq : Array[Instr] = []
          for p in start..<=idx {
            seq.push(instrs[p])
          }
          let enc = encode_func_body({ locals: [], body: seq, })
          let seq_bytes = enc.length() - 2
          if seq_bytes >= 8 {
            let key = bytes_hex_fingerprint(0U, enc)
            match counts.get(key) {
              Some((cnt, sz, s)) => counts[key] = (cnt + 1, sz, s)
              None => counts[key] = (1, seq_bytes, seq)
            }
          }
        }
      }
      Block(_, b) | Loop(_, b) | TryTable(_, _, b) =>
        collect_trap_candidates(b, mod, flat_types, counts)
      If(_, t, e) => {
        collect_trap_candidates(t, mod, flat_types, counts)
        collect_trap_candidates(e, mod, flat_types, counts)
      }
      _ => ()
    }
  }
}

///|
fn rewrite_outlined_traps(
  instrs : Array[Instr],
  mod : WasmModule,
  flat_types : Array[SubType],
  outlined_map : Map[String, (Array[Instr], UInt32)],
) -> Array[Instr] {
  let n = instrs.length()
  let mut changed = false
  let work : Array[Instr] = Array::makei(n, i => {
    match instrs[i] {
      Block(bt, b) => {
        let nb = rewrite_outlined_traps(b, mod, flat_types, outlined_map)
        if !physical_equal(nb, b) {
          changed = true
        }
        Block(bt, nb)
      }
      Loop(bt, b) => {
        let nb = rewrite_outlined_traps(b, mod, flat_types, outlined_map)
        if !physical_equal(nb, b) {
          changed = true
        }
        Loop(bt, nb)
      }
      If(bt, t, e) => {
        let nt = rewrite_outlined_traps(t, mod, flat_types, outlined_map)
        let ne = rewrite_outlined_traps(e, mod, flat_types, outlined_map)
        if !physical_equal(nt, t) || !physical_equal(ne, e) {
          changed = true
        }
        If(bt, nt, ne)
      }
      TryTable(bt, cs, b) => {
        let nb = rewrite_outlined_traps(b, mod, flat_types, outlined_map)
        if !physical_equal(nb, b) {
          changed = true
        }
        TryTable(bt, cs, nb)
      }
      other => other
    }
  })

  let replace_at : Map[Int32, (Int32, UInt32)] = Map([])
  for idx, ins in work {
    if ins == Unreachable {
      let start = find_trap_suffix_start(work, idx, mod, flat_types)
      if idx - start + 1 >= 3 {
        let seq : Array[Instr] = []
        for p in start..<=idx {
          seq.push(work[p])
        }
        let enc = encode_func_body({ locals: [], body: seq, })
        let key = bytes_hex_fingerprint(0U, enc)
        match outlined_map.get(key) {
          Some((expected, hfidx)) if expected == seq => {
            replace_at[start] = (idx, hfidx)
            changed = true
          }
          _ => ()
        }
      }
    }
  }

  if !changed {
    return instrs
  }
  let out : Array[Instr] = []
  let mut i = 0
  while i < n {
    match replace_at.get(i) {
      Some((end_idx, hfidx)) => {
        out.push(Call(hfidx))
        out.push(Unreachable)
        i = end_idx + 1
      }
      None => {
        out.push(work[i])
        i += 1
      }
    }
  }
  out
}

///|
/// Pass 23b: Cold-block / repeated trap-sequence outlining (`() -> ()` helpers).
pub fn pass_outline(mod : WasmModule) -> WasmModule {
  if mod.codes.is_empty() {
    return mod
  }
  let flat_types = mod.flat_types()
  let counts : Map[String, (Int32, Int32, Array[Instr])] = Map([])
  for fb in mod.codes {
    collect_trap_candidates(fb.body, mod, flat_types, counts)
  }

  let profitable : Array[(String, Array[Instr])] = []
  for key, entry in counts {
    let (cnt, seq_bytes, seq) = entry
    let net_saved = (cnt - 1) * seq_bytes - cnt * 4 - 12
    if cnt >= 2 && net_saved >= 8 {
      profitable.push((key, seq))
    }
  }
  if profitable.is_empty() {
    return mod
  }

  let mut void_tid : UInt32? = None
  for i, st in flat_types {
    if st.is_final && st.supers.is_empty() {
      match st.comp {
        Func(ps, rs) if ps.is_empty() && rs.is_empty() => {
          void_tid = Some(i.reinterpret_as_uint())
          break
        }
        _ => ()
      }
    }
  }
  let new_groups = mod.type_groups.copy()
  let helper_tid = match void_tid {
    Some(t) => t
    None => {
      let t = flat_types.length().reinterpret_as_uint()
      new_groups.push({
        explicit_rec: false,
        subtypes: [
          {
            is_final: true,
            explicit_sub: false,
            supers: [],
            comp: Func([], []),
          },
        ],
      })
      t
    }
  }

  let imp_funcs = mod.imported_func_count()
  let new_func_types = mod.func_types.copy()
  let outlined_map : Map[String, (Array[Instr], UInt32)] = Map([])
  let appended_helpers : Array[FuncBody] = []
  for item in profitable {
    let (key, seq) = item
    let hfidx = imp_funcs +
      (mod.codes.length() + appended_helpers.length()).reinterpret_as_uint()
    outlined_map[key] = (seq, hfidx)
    new_func_types.push(helper_tid)
    appended_helpers.push({ locals: [], body: seq, })
  }

  let new_codes : Array[FuncBody] = []
  for fb in mod.codes {
    let nb = rewrite_outlined_traps(fb.body, mod, flat_types, outlined_map)
    new_codes.push({ locals: fb.locals, body: nb, })
  }
  for h in appended_helpers {
    new_codes.push(h)
  }

  {
    ..mod,
    type_groups: new_groups,
    func_types: new_func_types,
    codes: new_codes,
  }
}
