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
  SGlobal(UInt32, ValType)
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
fn skeletonize_slots(
  instrs : Array[Instr],
  imm_globals : Map[UInt32, ValType],
  slots : Array[ParamSlotVal],
) -> Array[Instr] {
  let out : Array[Instr] = []
  for ins in instrs {
    match ins {
      I32Const(v) => {
        slots.push(SI32(v))
        out.push(I32Const(0))
      }
      GlobalGet(g) =>
        match imm_globals.get(g) {
          Some(vt) => {
            slots.push(SGlobal(g, vt))
            // This sentinel is only encoded in the fingerprint. No valid
            // global index can equal the maximum u32 (the vector count limit).
            out.push(GlobalGet(0xffffffffU))
          }
          None => out.push(ins)
        }
      Block(bt, b) =>
        out.push(Block(bt, skeletonize_slots(b, imm_globals, slots)))
      Loop(bt, b) =>
        out.push(Loop(bt, skeletonize_slots(b, imm_globals, slots)))
      If(bt, t, e) =>
        out.push(
          If(
            bt,
            skeletonize_slots(t, imm_globals, slots),
            skeletonize_slots(e, imm_globals, slots),
          ),
        )
      TryTable(bt, cs, b) =>
        out.push(TryTable(bt, cs, skeletonize_slots(b, imm_globals, slots)))
      other => out.push(other)
    }
  }
  out
}

///|
fn materialize_param_helper_body(
  instrs : Array[Instr],
  imm_globals : Map[UInt32, ValType],
  num_params : UInt32,
  shift : UInt32,
  pos_to_param : Map[Int32, UInt32],
  cursor : Ref[Int32],
) -> Array[Instr] {
  let out : Array[Instr] = []
  for ins in instrs {
    match ins {
      I32Const(_) => {
        let idx = cursor.val
        cursor.val = idx + 1
        match pos_to_param.get(idx) {
          Some(pidx) => out.push(LocalGet(pidx))
          None => out.push(ins)
        }
      }
      GlobalGet(g) if imm_globals.contains(g) => {
        let idx = cursor.val
        cursor.val = idx + 1
        match pos_to_param.get(idx) {
          Some(pidx) => out.push(LocalGet(pidx))
          None => out.push(ins)
        }
      }
      LocalGet(l) =>
        out.push(LocalGet(if l >= num_params { l + shift } else { l }))
      LocalSet(l) =>
        out.push(LocalSet(if l >= num_params { l + shift } else { l }))
      LocalTee(l) =>
        out.push(LocalTee(if l >= num_params { l + shift } else { l }))
      Block(bt, b) =>
        out.push(
          Block(
            bt,
            materialize_param_helper_body(
              b, imm_globals, num_params, shift, pos_to_param, cursor,
            ),
          ),
        )
      Loop(bt, b) =>
        out.push(
          Loop(
            bt,
            materialize_param_helper_body(
              b, imm_globals, num_params, shift, pos_to_param, cursor,
            ),
          ),
        )
      If(bt, t, e) =>
        out.push(
          If(
            bt,
            materialize_param_helper_body(
              t, imm_globals, num_params, shift, pos_to_param, cursor,
            ),
            materialize_param_helper_body(
              e, imm_globals, num_params, shift, pos_to_param, cursor,
            ),
          ),
        )
      TryTable(bt, cs, b) =>
        out.push(
          TryTable(
            bt,
            cs,
            materialize_param_helper_body(
              b, imm_globals, num_params, shift, pos_to_param, cursor,
            ),
          ),
        )
      other => out.push(other)
    }
  }
  out
}

///|
fn slot_val_type(s : ParamSlotVal) -> ValType {
  match s {
    SI32(_) => I32
    SGlobal(_, vt) => vt
  }
}

///|
fn slot_push_instr(s : ParamSlotVal) -> Instr {
  match s {
    SI32(v) => I32Const(v)
    SGlobal(g, _) => GlobalGet(g)
  }
}

///|
priv struct SimilarFuncEntry {
  def_idx : Int32
  type_idx : UInt32
  body_bytes : Int32
  skel_bytes : Bytes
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
/// Pass 23a: Merge similar functions whose bodies are structurally identical
/// except for 1 to 3 `i32.const` / immutable `global.get` immediates into 1 shared helper + tiny thunks.
pub fn pass_merge_similar_funcs(mod : WasmModule) -> WasmModule {
  if mod.codes.length() < 2 {
    return mod
  }
  let flat_types = mod.flat_types()
  let imp_funcs = mod.imported_func_count()
  let imm_globals = collect_imm_global_types(mod)

  let buckets : Map[String, Array[SimilarFuncEntry]] = Map([])
  for i, fb in mod.codes {
    let fidx = imp_funcs + i.reinterpret_as_uint()
    if has_self_ref_instrs(fb.body, fidx) {
      continue
    }
    let raw_len = encode_func_body(fb).length()
    if raw_len < 22 {
      continue
    }
    let tidx = mod.func_types[i]
    let slots : Array[ParamSlotVal] = []
    let skel_body = skeletonize_slots(fb.body, imm_globals, slots)
    if slots.is_empty() {
      continue
    }
    let skel_bytes = encode_func_body({ locals: fb.locals, body: skel_body, })
    let fp = bytes_hex_fingerprint(tidx, skel_bytes)
    let entry : SimilarFuncEntry = {
      def_idx: i,
      type_idx: tidx,
      body_bytes: raw_len,
      skel_bytes,
      slots,
    }
    match buckets.get(fp) {
      Some(arr) => arr.push(entry)
      None => buckets[fp] = [entry]
    }
  }

  let new_groups = mod.type_groups.copy()
  let new_func_types = mod.func_types.copy()
  let new_codes = mod.codes.copy()
  let mut next_tid = flat_types.length().reinterpret_as_uint()
  let mut any_merged = false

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
      let ti = anchor.type_idx.reinterpret_as_int()
      if ti < 0 || ti >= flat_types.length() {
        continue
      }
      let (ps, rs) = match flat_types[ti].comp {
        Func(p, r) => (p, r)
        _ => continue
      }

      let peers : Array[Int32] = [a]
      for b in (a + 1)..<bucket.length() {
        if used[b] {
          continue
        }
        let cand = bucket[b]
        if cand.type_idx == anchor.type_idx &&
          cand.slots.length() == anchor.slots.length() &&
          cand.skel_bytes == anchor.skel_bytes {
          let mut diffs = 0
          let mut type_ok = true
          for ci in 0..<anchor.slots.length() {
            if cand.slots[ci] != anchor.slots[ci] {
              if slot_val_type(cand.slots[ci]) !=
                slot_val_type(anchor.slots[ci]) {
                type_ok = false
                break
              }
              diffs += 1
              if diffs > 3 {
                break
              }
            }
          }
          if type_ok && diffs >= 1 && diffs <= 3 {
            peers.push(b)
          }
        }
      }
      if peers.length() < 2 {
        continue
      }

      let diff_pos : Array[Int32] = []
      let first_peer = bucket[peers[1]]
      for ci in 0..<anchor.slots.length() {
        if first_peer.slots[ci] != anchor.slots[ci] {
          diff_pos.push(ci)
        }
      }
      if diff_pos.is_empty() || diff_pos.length() > 3 {
        continue
      }
      let group_idxs : Array[Int32] = [a]
      for pi in 1..<peers.length() {
        let cand = bucket[peers[pi]]
        let mut ok = true
        for ci in 0..<anchor.slots.length() {
          if cand.slots[ci] != anchor.slots[ci] {
            if !diff_pos.contains(ci) ||
              slot_val_type(cand.slots[ci]) != slot_val_type(anchor.slots[ci]) {
              ok = false
              break
            }
          }
        }
        if ok {
          group_idxs.push(peers[pi])
        }
      }
      let k = group_idxs.length()
      if k < 2 {
        continue
      }
      let d = diff_pos.length()
      let thunk_est = 2 * ps.length() + 4 * d + 5
      let net_saved = (k - 1) * anchor.body_bytes - k * thunk_est - 18
      if net_saved < 12 {
        continue
      }

      let helper_ps = ps.copy()
      for pos in diff_pos {
        helper_ps.push(slot_val_type(anchor.slots[pos]))
      }
      let helper_tid = next_tid
      next_tid += 1U
      new_groups.push({
        explicit_rec: false,
        subtypes: [
          {
            is_final: true,
            explicit_sub: false,
            supers: [],
            comp: Func(helper_ps, rs),
          },
        ],
      })

      let helper_fidx = imp_funcs + new_codes.length().reinterpret_as_uint()
      let num_p = ps.length().reinterpret_as_uint()
      let pos_to_param : Map[Int32, UInt32] = Map([])
      for di, pos in diff_pos {
        pos_to_param[pos] = num_p + di.reinterpret_as_uint()
      }
      let anchor_fb = mod.codes[anchor.def_idx]
      let cursor : Ref[Int32] = { val: 0, }
      let helper_body = materialize_param_helper_body(
        anchor_fb.body,
        imm_globals,
        num_p,
        d.reinterpret_as_uint(),
        pos_to_param,
        cursor,
      )
      new_func_types.push(helper_tid)
      new_codes.push({ locals: anchor_fb.locals, body: helper_body, })

      // Keep the thunk out of tail-call cycles originally executed in
      // constant stack space. These bodies already require tail-call support.
      let helper_call : Instr = if has_tail_call(anchor_fb.body) {
        ReturnCall(helper_fidx)
      } else {
        Call(helper_fidx)
      }
      for gi in group_idxs {
        used[gi] = true
        let ent = bucket[gi]
        let thunk_body : Array[Instr] = []
        for pi in 0..<ps.length() {
          thunk_body.push(LocalGet(pi.reinterpret_as_uint()))
        }
        for pos in diff_pos {
          thunk_body.push(slot_push_instr(ent.slots[pos]))
        }
        thunk_body.push(helper_call)
        new_codes[ent.def_idx] = { locals: [], body: thunk_body, }
      }
      any_merged = true
    }
  }

  if !any_merged {
    mod
  } else {
    {
      ..mod,
      type_groups: new_groups,
      func_types: new_func_types,
      codes: new_codes,
    }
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
  let mut k = end_idx - 1
  while k >= 0 {
    match outline_trap_instr_delta(instrs[k], mod, flat_types) {
      None => break
      Some(_) => {
        let mut depth = 0
        let mut ok = true
        for p in k..<end_idx {
          match outline_trap_instr_delta(instrs[p], mod, flat_types) {
            Some((pops, pushes)) => {
              if depth < pops {
                ok = false
                break
              }
              depth = depth - pops + pushes
            }
            None => {
              ok = false
              break
            }
          }
        }
        if ok {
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
