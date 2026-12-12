///|
/// Pass 22: Single-Use Pure Local Sinking, Intra-Block Small-Const/Copy Forwarding,
/// and Cost-Gated Multi-Occurrence Pure Expression Hoisting.
fn count_local_rw_v2(
  instrs : Array[Instr],
  reads : Map[UInt32, Int32],
  writes : Map[UInt32, Int32],
) -> Unit {
  for ins in instrs {
    match ins {
      LocalGet(l) => reads[l] = reads.get(l).unwrap_or(0) + 1
      LocalSet(l) | LocalTee(l) => writes[l] = writes.get(l).unwrap_or(0) + 1
      Block(_, b) | Loop(_, b) | TryTable(_, _, b) =>
        count_local_rw_v2(b, reads, writes)
      If(_, t, e) => {
        count_local_rw_v2(t, reads, writes)
        count_local_rw_v2(e, reads, writes)
      }
      _ => ()
    }
  }
}

///|
fn instr_writes_local(ins : Instr, target : UInt32) -> Bool {
  match ins {
    LocalSet(l) | LocalTee(l) => l == target
    Block(_, b) | Loop(_, b) | TryTable(_, _, b) =>
      b.iter().any(x => instr_writes_local(x, target))
    If(_, t, e) =>
      t.iter().any(x => instr_writes_local(x, target)) ||
      e.iter().any(x => instr_writes_local(x, target))
    _ => false
  }
}

///|
fn instr_mentions_local(ins : Instr, target : UInt32) -> Bool {
  match ins {
    LocalGet(l) | LocalSet(l) | LocalTee(l) => l == target
    Block(_, b) | Loop(_, b) | TryTable(_, _, b) =>
      b.iter().any(x => instr_mentions_local(x, target))
    If(_, t, e) =>
      t.iter().any(x => instr_mentions_local(x, target)) ||
      e.iter().any(x => instr_mentions_local(x, target))
    _ => false
  }
}

///|
fn is_sinkable_pure_atom(
  ins : Instr,
  mut_globals : Set[UInt32],
) -> (Bool, Int32) {
  match ins {
    I32Const(_)
    | I64Const(_)
    | F32Const(_)
    | F64Const(_)
    | RefNull(_)
    | RefFunc(_) => (true, -1)
    LocalGet(y) => (true, y.reinterpret_as_int())
    GlobalGet(g) => (!mut_globals.contains(g), -1)
    _ => (false, -1)
  }
}

///|
fn sink_and_forward_seq(
  instrs : Array[Instr],
  num_params : UInt32,
  reads : Map[UInt32, Int32],
  writes : Map[UInt32, Int32],
  mut_globals : Set[UInt32],
) -> Array[Instr] {
  let n = instrs.length()
  let mut changed = false

  // First recursively process nested blocks
  let work : Array[Instr] = Array::makei(n, i => {
    match instrs[i] {
      Block(bt, b) => {
        let nb = sink_and_forward_seq(b, num_params, reads, writes, mut_globals)
        if !physical_equal(nb, b) {
          changed = true
        }
        Block(bt, nb)
      }
      Loop(bt, b) => {
        let nb = sink_and_forward_seq(b, num_params, reads, writes, mut_globals)
        if !physical_equal(nb, b) {
          changed = true
        }
        Loop(bt, nb)
      }
      If(bt, t, e) => {
        let nt = sink_and_forward_seq(t, num_params, reads, writes, mut_globals)
        let ne = sink_and_forward_seq(e, num_params, reads, writes, mut_globals)
        if !physical_equal(nt, t) || !physical_equal(ne, e) {
          changed = true
        }
        If(bt, nt, ne)
      }
      TryTable(bt, cs, b) => {
        let nb = sink_and_forward_seq(b, num_params, reads, writes, mut_globals)
        if !physical_equal(nb, b) {
          changed = true
        }
        TryTable(bt, cs, nb)
      }
      other => other
    }
  })

  if !work.iter().any(op => op is (LocalSet(_) | LocalTee(_))) {
    return if changed { work } else { instrs }
  }
  // Phase A: Single-use pure local sinking (`A; LocalSet(x); ...; LocalGet(x)` -> `...; A`)
  let deleted = Array::make(n, false)
  let replaced : FixedArray[Instr?] = FixedArray::make(n, None)
  let mut i = 0
  while i + 1 < n {
    // A prior sink may have replaced this producer. Its original LocalGet
    // can no longer be moved because its defining store may have been removed.
    if !deleted[i] && !deleted[i + 1] && replaced[i] is None {
      match work[i + 1] {
        LocalSet(x) if x >= num_params &&
          reads.get(x).unwrap_or(0) == 1 &&
          writes.get(x).unwrap_or(0) == 1 => {
          let (ok, dep_y) = is_sinkable_pure_atom(work[i], mut_globals)
          if ok && dep_y != x.reinterpret_as_int() {
            // Scan forward in this flat sequence for the unique LocalGet(x)
            let mut found = -1
            let mut safe = true
            let mut j = i + 2
            while j < n {
              match work[j] {
                LocalGet(l) if l == x => {
                  found = j
                  break
                }
                ins => {
                  if instr_mentions_local(ins, x) {
                    safe = false
                    break
                  }
                  if dep_y >= 0 &&
                    instr_writes_local(ins, dep_y.reinterpret_as_uint()) {
                    safe = false
                    break
                  }
                }
              }
              j += 1
            }
            if safe && found >= 0 {
              deleted[i] = true
              deleted[i + 1] = true
              replaced[found] = Some(work[i])
              changed = true
              i += 2
              continue
            }
          }
        }
        _ => ()
      }
    }
    i += 1
  }

  // Phase B: Intra-block small constant & local copy forwarding
  // Track `x -> (replacement_instr, dep_local_or_neg1)`
  let env : Map[UInt32, (Instr, Int32)] = Map([])
  let out : Array[Instr] = Array(capacity=n)
  for idx, original in work {
    if deleted[idx] {
      continue
    }
    let ins = replaced[idx].unwrap_or(original)
    match ins {
      LocalGet(x) =>
        match env.get(x) {
          Some((rep, _)) => {
            changed = true
            out.push(rep)
          }
          None => out.push(ins)
        }
      LocalSet(x) | LocalTee(x) => {
        let mut new_val : (Instr, Int32)? = None
        if !out.is_empty() {
          match out[out.length() - 1] {
            LocalGet(y) if y != x =>
              new_val = Some((LocalGet(y), y.reinterpret_as_int()))
            I32Const(v) if v >= -64 && v <= 63 =>
              new_val = Some((I32Const(v), -1))
            I64Const(v) if v >= -64L && v <= 63L =>
              new_val = Some((I64Const(v), -1))
            _ => ()
          }
        }
        // Invalidate any binding whose key or dependency is `x`
        let xi = x.reinterpret_as_int()
        let dead : Array[UInt32] = []
        for k, v in env {
          if k == x || v.1 == xi {
            dead.push(k)
          }
        }
        for k in dead {
          env.remove(k)
        }
        match new_val {
          Some(nv) => env[x] = nv
          None => ()
        }
        out.push(ins)
      }
      Block(_, _) | Loop(_, _) | If(_, _, _) | TryTable(_, _, _) => {
        out.push(ins)
        env.clear()
      }
      _ => out.push(ins)
    }
  }

  if !changed {
    instrs
  } else {
    out
  }
}

///|
fn sleb32_len(v : Int32) -> Int32 {
  let mut n = 1
  let mut cur = v
  while true {
    let byte = cur & 0x7F
    cur = cur >> 7
    let done = (cur == 0 && (byte & 0x40) == 0) ||
      (cur == -1 && (byte & 0x40) != 0)
    if done {
      break
    }
    n += 1
  }
  n
}

///|
fn sleb64_len(v : Int64) -> Int32 {
  let mut n = 1
  let mut cur = v
  while true {
    let byte = (cur & 0x7FL).to_int()
    cur = cur >> 7
    let done = (cur == 0L && (byte & 0x40) == 0) ||
      (cur == -1L && (byte & 0x40) != 0)
    if done {
      break
    }
    n += 1
  }
  n
}

///|
fn uleb32_len(v : UInt32) -> Int32 {
  let mut n = 1
  let mut cur = v >> 7
  while cur != 0U {
    n += 1
    cur = cur >> 7
  }
  n
}

///|
fn atom_encoded_len(ins : Instr) -> Int32 {
  match ins {
    LocalGet(l) => 1 + uleb32_len(l)
    GlobalGet(g) => 1 + uleb32_len(g)
    I32Const(v) => 1 + sleb32_len(v)
    I64Const(v) => 1 + sleb64_len(v)
    _ => 2
  }
}

///|
fn pure_binop_result_type(op : Byte) -> ValType? {
  let b = op.to_int()
  // i32 comparisons (0x46..0x4F), i64 comparisons (0x51..0x5A), f32/f64 comparisons (0x5B..0x66)
  if b >= 0x46 && b <= 0x66 && b != 0x50 {
    return Some(I32)
  }
  // i32 binops: add, sub, mul, and, or, xor, shl, shr_s, shr_u, rotl, rotr
  if b == 0x6A || b == 0x6B || b == 0x6C || (b >= 0x71 && b <= 0x78) {
    return Some(I32)
  }
  // i64 binops: add, sub, mul, and, or, xor, shl, shr_s, shr_u, rotl, rotr
  if b == 0x7C || b == 0x7D || b == 0x7E || (b >= 0x83 && b <= 0x8A) {
    return Some(I64)
  }
  None
}

///|
fn is_control_barrier_for_hoist(ins : Instr) -> Bool {
  match ins {
    Block(_, _)
    | Loop(_, _)
    | If(_, _, _)
    | TryTable(_, _, _)
    | Br(_)
    | BrIf(_)
    | BrTable(_, _)
    | Return
    | ReturnCall(_)
    | ReturnCallIndirect(_, _)
    | ReturnCallRef(_)
    | BrOnNull(_)
    | BrOnNonNull(_)
    | BrOnCast(_, _, _, _)
    | BrOnCastFail(_, _, _, _)
    | Unreachable
    | Throw(_)
    | ThrowRef => true
    _ => false
  }
}

///|
fn hoist_repeated_exprs_seq(
  instrs : Array[Instr],
  mut_globals : Set[UInt32],
  flat_types : Array[SubType],
  next_local : Ref[UInt32],
  new_locals : Array[ValType],
) -> Array[Instr] {
  if next_local.val >= 124U || instrs.is_empty() {
    return instrs
  }
  let mut changed = false
  let work : Array[Instr] = Array(capacity=instrs.length())
  for ins in instrs {
    match ins {
      Block(bt, b) => {
        let nb = hoist_repeated_exprs_seq(
          b, mut_globals, flat_types, next_local, new_locals,
        )
        if !physical_equal(nb, b) {
          changed = true
        }
        work.push(Block(bt, nb))
      }
      Loop(bt, b) => {
        let nb = hoist_repeated_exprs_seq(
          b, mut_globals, flat_types, next_local, new_locals,
        )
        if !physical_equal(nb, b) {
          changed = true
        }
        work.push(Loop(bt, nb))
      }
      If(bt, t, e) => {
        let nt = hoist_repeated_exprs_seq(
          t, mut_globals, flat_types, next_local, new_locals,
        )
        let ne = hoist_repeated_exprs_seq(
          e, mut_globals, flat_types, next_local, new_locals,
        )
        if !physical_equal(nt, t) || !physical_equal(ne, e) {
          changed = true
        }
        work.push(If(bt, nt, ne))
      }
      TryTable(bt, cs, b) => {
        let nb = hoist_repeated_exprs_seq(
          b, mut_globals, flat_types, next_local, new_locals,
        )
        if !physical_equal(nb, b) {
          changed = true
        }
        work.push(TryTable(bt, cs, nb))
      }
      other => work.push(other)
    }
  }

  // Only hoist if total locals stay comfortably small (< 124 so LocalTee/LocalGet stay 2 bytes)
  if work.length() < 6 || next_local.val >= 124U {
    return if !changed { instrs } else { work }
  }

  // Split flat sequence into straight-line segments separated by control barriers
  let out : Array[Instr] = Array(capacity=work.length())
  let mut seg_start = 0
  let total = work.length()
  while seg_start < total {
    let mut seg_end = seg_start
    while seg_end < total && !is_control_barrier_for_hoist(work[seg_end]) {
      seg_end += 1
    }
    let seg_len = seg_end - seg_start
    if seg_len >= 6 && next_local.val < 124U {
      // Collect candidate 3-instr pure binop spans & large const spans within [seg_start, seg_end)
      // For simplicity and zero overlap bugs, hoist at most the best non-overlapping spans in one pass.
      // Track writes to locals inside the segment
      let written_in_seg : Set[UInt32] = Set([])
      for k in seg_start..<seg_end {
        match work[k] {
          LocalSet(l) | LocalTee(l) => written_in_seg.insert(l)
          _ => ()
        }
      }

      // Map key -> (val_type, expr_len_instrs, expr_bytes, start_indices)
      let occs : Map[CseExprKey, (ValType, Int32, Int32, Array[Int32])] = Map([])

      // 1. Scan 3-instr pure binop expressions whose dep locals are NOT written anywhere in this segment
      let mut k = seg_start
      while k + 2 < seg_end {
        match match_cse_expr3(work[k], work[k + 1], work[k + 2], mut_globals) {
          Some((key, dl1, dl2, rmg)) if !rmg => {
            let dep_ok = (
                dl1 < 0 || !written_in_seg.contains(dl1.reinterpret_as_uint())
              ) &&
              (dl2 < 0 || !written_in_seg.contains(dl2.reinterpret_as_uint()))
            if dep_ok {
              match work[k + 2] {
                NumOp(op) =>
                  match pure_binop_result_type(op) {
                    Some(vt) => {
                      let sz = atom_encoded_len(work[k]) +
                        atom_encoded_len(work[k + 1]) +
                        1
                      match occs.get(key) {
                        Some((_, _, _, arr)) =>
                          if arr.is_empty() || k >= arr[arr.length() - 1] + 3 {
                            arr.push(k)
                          }
                        None => occs[key] = (vt, 3, sz, [k])
                      }
                    }
                    None => ()
                  }
                _ => ()
              }
            }
          }
          _ => ()
        }
        k += 1
      }

      // 2. Scan 2-instr immutable WasmGC `LocalGet(l); StructGet(tid, fid)` whose local is unmodified in segment
      let mut s = seg_start
      while s + 1 < seg_end {
        match (work[s], work[s + 1]) {
          (LocalGet(l), StructGet(tid, fid)) if !written_in_seg.contains(l) => {
            let ti = tid.reinterpret_as_int()
            let fi = fid.reinterpret_as_int()
            if ti >= 0 && ti < flat_types.length() {
              match flat_types[ti].comp {
                Struct(fs) if fi >= 0 && fi < fs.length() && !fs[fi].mutable =>
                  match fs[fi].storage {
                    Val(vt) => {
                      // Must be defaultable (not non-null Ref) to declare as a Wasm local
                      let defaultable = match vt {
                        Ref(_) => false
                        _ => true
                      }
                      if defaultable {
                        let sz = 1 +
                          uleb32_len(l) +
                          2 +
                          uleb32_len(tid) +
                          uleb32_len(fid)
                        let key = Field(b'\x02', tid, fid, Local(l))
                        match occs.get(key) {
                          Some((_, _, _, arr)) =>
                            if arr.is_empty() || s >= arr[arr.length() - 1] + 2 {
                              arr.push(s)
                            }
                          None => occs[key] = (vt, 2, sz, [s])
                        }
                      }
                    }
                    _ => ()
                  }
                _ => ()
              }
            }
          }
          _ => ()
        }
        s += 1
      }

      // 3. Scan large constants (>= 4 bytes encoded)
      for idx in seg_start..<seg_end {
        match work[idx] {
          I32Const(v) => {
            let sz = 1 + sleb32_len(v)
            if sz >= 4 {
              let key = Constant(Const32(v))
              match occs.get(key) {
                Some((_, _, _, arr)) => arr.push(idx)
                None => occs[key] = (I32, 1, sz, [idx])
              }
            }
          }
          I64Const(v) => {
            let sz = 1 + sleb64_len(v)
            if sz >= 4 {
              let key = Constant(Const64(v))
              match occs.get(key) {
                Some((_, _, _, arr)) => arr.push(idx)
                None => occs[key] = (I64, 1, sz, [idx])
              }
            }
          }
          _ => ()
        }
      }

      // Select profitable non-overlapping candidates
      let mut claimed : Array[Bool]? = None
      let first_tee : Map[Int32, UInt32] = Map([]) // end_idx (inclusive) -> tmp_local
      let replace_with_get : Map[Int32, (Int32, UInt32)] = Map([]) // start_idx -> (instr_len, tmp_local)
      let mut seg_changed = false

      for _, entry in occs {
        if next_local.val >= 124U {
          break
        }
        let (vt, ilen, sz, arr) = entry
        let cnt = arr.length()
        if cnt < 2 {
          continue
        }
        // Check net byte savings: (cnt - 1) * (sz - 2) - 2 (LocalTee) - 2 (local decl worst-case) >= 2
        let net_saved = (cnt - 1) * (sz - 2) - 4
        if net_saved < 2 {
          continue
        }
        // Filter non-overlapping positions
        let valid_pos : Array[Int32] = []
        for pos in arr {
          let mut overlap = false
          if claimed is Some(slots) {
            for d in 0..<ilen {
              if slots[pos - seg_start + d] {
                overlap = true
                break
              }
            }
          }
          if !overlap {
            valid_pos.push(pos)
          }
        }
        let vcnt = valid_pos.length()
        if vcnt < 2 || (vcnt - 1) * (sz - 2) - 4 < 2 {
          continue
        }
        let slots = match claimed {
          Some(slots) => slots
          None => {
            let slots = Array::make(seg_len, false)
            claimed = Some(slots)
            slots
          }
        }
        let tmp = next_local.val
        next_local.val += 1U
        new_locals.push(vt)
        for pi, pos in valid_pos {
          for d in 0..<ilen {
            slots[pos - seg_start + d] = true
          }
          if pi == 0 {
            first_tee[pos + ilen - 1] = tmp
          } else {
            replace_with_get[pos] = (ilen, tmp)
          }
        }
        seg_changed = true
      }

      if seg_changed {
        changed = true
        let mut idx = seg_start
        while idx < seg_end {
          match replace_with_get.get(idx) {
            Some((ilen, tmp)) => {
              out.push(LocalGet(tmp))
              idx += ilen
            }
            None => {
              out.push(work[idx])
              match first_tee.get(idx) {
                Some(tmp) => out.push(LocalTee(tmp))
                None => ()
              }
              idx += 1
            }
          }
        }
      } else {
        for idx in seg_start..<seg_end {
          out.push(work[idx])
        }
      }
    } else {
      for idx in seg_start..<seg_end {
        out.push(work[idx])
      }
    }

    if seg_end < total {
      out.push(work[seg_end])
      seg_start = seg_end + 1
    } else {
      seg_start = seg_end
    }
  }

  if !changed {
    instrs
  } else {
    out
  }
}

///|
fn append_new_local_decls(
  existing : Array[LocalGroup],
  added : Array[ValType],
) -> Array[LocalGroup] {
  if added.is_empty() {
    return existing
  }
  let out = existing.copy()
  for vt in added {
    if !out.is_empty() && out[out.length() - 1].val_type == vt {
      let last = out[out.length() - 1]
      out[out.length() - 1] = { count: last.count + 1U, val_type: vt, }
    } else {
      out.push({ count: 1U, val_type: vt, })
    }
  }
  out
}

///|
fn cse_v2_func(
  fb : FuncBody,
  num_params : UInt32,
  mut_globals : Set[UInt32],
  flat_types : Array[SubType],
) -> FuncBody {
  let reads : Map[UInt32, Int32] = Map([])
  let writes : Map[UInt32, Int32] = Map([])
  count_local_rw_v2(fb.body, reads, writes)

  let b1 = if writes.is_empty() {
    fb.body
  } else {
    sink_and_forward_seq(fb.body, num_params, reads, writes, mut_globals)
  }

  let mut total_locals = num_params
  for ld in fb.locals {
    total_locals += ld.count
  }
  let next_local : Ref[UInt32] = { val: total_locals, }
  let added_locals : Array[ValType] = []
  let b2 = hoist_repeated_exprs_seq(
    b1, mut_globals, flat_types, next_local, added_locals,
  )

  if physical_equal(b2, fb.body) && added_locals.is_empty() {
    fb
  } else {
    { locals: append_new_local_decls(fb.locals, added_locals), body: b2, }
  }
}

///|
/// Pass 22 (dirty-tracked): Single-use local sinking, small-const/copy forwarding,
/// and cost-gated multi-occurrence pure expression hoisting.
pub fn pass_cse_v2_dirty(
  mod : WasmModule,
  dirty : Array[Bool]?,
) -> (WasmModule, Array[Bool]) {
  let n = mod.codes.length()
  if n == 0 {
    return (mod, [])
  }
  let flat_types = mod.flat_types()
  let mut_globals : Set[UInt32] = Set([])
  let mut gidx = 0U
  for imp in mod.imports {
    match imp.desc {
      Global(gt) => {
        if gt.mutable {
          mut_globals.insert(gidx)
        }
        gidx += 1U
      }
      _ => ()
    }
  }
  for g in mod.globals {
    if g.global_type.mutable {
      mut_globals.insert(gidx)
    }
    gidx += 1U
  }

  let new_codes : Array[FuncBody] = []
  let changed_mask = Array::make(n, false)
  let mut any_changed = false
  for i, fb in mod.codes {
    let should_run = match dirty {
      Some(d) => i < d.length() && d[i]
      None => true
    }
    if !should_run {
      new_codes.push(fb)
      continue
    }
    let tidx = mod.func_types[i].reinterpret_as_int()
    let num_params = if tidx >= 0 && tidx < flat_types.length() {
      match flat_types[tidx].comp {
        Func(ps, _) => ps.length().reinterpret_as_uint()
        _ => 0U
      }
    } else {
      0U
    }
    let nfb = cse_v2_func(fb, num_params, mut_globals, flat_types)
    if !physical_equal(nfb, fb) {
      any_changed = true
      changed_mask[i] = true
    }
    new_codes.push(nfb)
  }
  if !any_changed {
    (mod, changed_mask)
  } else {
    ({ ..mod, codes: new_codes, }, changed_mask)
  }
}

///|
pub fn pass_cse_v2(mod : WasmModule) -> WasmModule {
  pass_cse_v2_dirty(mod, None).0
}
