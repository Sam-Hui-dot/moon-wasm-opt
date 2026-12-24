///|
/// Compact fixed-word bitset for zero-allocation backward local liveness & dense interference matrices.
priv struct LocalBitSet {
  words : FixedArray[UInt64]
}

///|
fn LocalBitSet::new(num_words : Int32) -> LocalBitSet {
  { words: FixedArray::make(num_words, 0UL), }
}

///|
fn LocalBitSet::clone(self : LocalBitSet) -> LocalBitSet {
  let n = self.words.length()
  { words: FixedArray::makei(n, i => self.words[i]), }
}

///|
fn LocalBitSet::add(self : LocalBitSet, idx : UInt32) -> Unit {
  let k = idx.reinterpret_as_int()
  let w = k >> 6
  if w >= 0 && w < self.words.length() {
    self.words[w] = self.words[w] | (1UL << (k & 63))
  }
}

///|
fn LocalBitSet::remove(self : LocalBitSet, idx : UInt32) -> Unit {
  let k = idx.reinterpret_as_int()
  let w = k >> 6
  if w >= 0 && w < self.words.length() {
    self.words[w] = self.words[w] & (1UL << (k & 63)).lnot()
  }
}

///|
fn LocalBitSet::contains(self : LocalBitSet, idx : UInt32) -> Bool {
  let k = idx.reinterpret_as_int()
  let w = k >> 6
  if w >= 0 && w < self.words.length() {
    (self.words[w] & (1UL << (k & 63))) != 0UL
  } else {
    false
  }
}

///|
fn LocalBitSet::is_zero(self : LocalBitSet) -> Bool {
  for i in 0..<self.words.length() {
    if self.words[i] != 0UL {
      return false
    }
  }
  true
}

///|
fn LocalBitSet::clear_all(self : LocalBitSet) -> Unit {
  for i in 0..<self.words.length() {
    self.words[i] = 0UL
  }
}

///|
fn LocalBitSet::copy_from(self : LocalBitSet, src : LocalBitSet) -> Unit {
  for i in 0..<self.words.length() {
    self.words[i] = src.words[i]
  }
}

///|
fn LocalBitSet::union_into(self : LocalBitSet, src : LocalBitSet) -> Unit {
  for i in 0..<self.words.length() {
    self.words[i] = self.words[i] | src.words[i]
  }
}

///|
fn LocalBitSet::intersects(self : LocalBitSet, other : LocalBitSet) -> Bool {
  for i in 0..<self.words.length() {
    if (self.words[i] & other.words[i]) != 0UL {
      return true
    }
  }
  false
}

///|
fn label_bitset_at(
  label_stack : Array[LocalBitSet],
  depth : UInt32,
  empty : LocalBitSet,
) -> LocalBitSet {
  let n = label_stack.length()
  let d = depth.reinterpret_as_int()
  if d >= 0 && d < n {
    label_stack[n - 1 - d]
  } else {
    empty
  }
}

///|
fn is_non_null_valtype(vt : ValType) -> Bool {
  match vt {
    Ref(_) => true
    _ => false
  }
}

///|
fn build_func_local_types(
  mod : WasmModule,
  def_i : Int32,
  flat_types : Array[SubType],
) -> (UInt32, Array[ValType])? {
  let tidx = mod.func_types[def_i].reinterpret_as_int()
  if tidx < 0 || tidx >= flat_types.length() {
    return None
  }
  let params = match flat_types[tidx].comp {
    Func(ps, _) => ps
    _ => return None
  }
  let all_types : Array[ValType] = []
  for p in params {
    all_types.push(p)
  }
  let fb = mod.codes[def_i]
  for lg in fb.locals {
    let cnt = lg.count.reinterpret_as_int()
    for _ in 0..<cnt {
      all_types.push(lg.val_type)
    }
  }
  Some((params.length().reinterpret_as_uint(), all_types))
}

///|
fn collect_all_local_reads_bs(
  instrs : Array[Instr],
  reads : LocalBitSet,
) -> Unit {
  for ins in instrs {
    match ins {
      LocalGet(l) => reads.add(l)
      Block(_, b) | Loop(_, b) | TryTable(_, _, b) =>
        collect_all_local_reads_bs(b, reads)
      If(_, t, e) => {
        collect_all_local_reads_bs(t, reads)
        collect_all_local_reads_bs(e, reads)
      }
      _ => ()
    }
  }
}

///|
/// Straight-line local alias copy propagation and size-neutral small-constant propagation.
/// Conservatively resets at structured control-flow boundaries and requires exact `ValType` match.
fn prop_copies_seq(
  instrs : Array[Instr],
  local_types : Array[ValType],
  aliases~ : Map[UInt32, UInt32] = Map([]),
  consts~ : Map[UInt32, Instr] = Map([]),
  descend~ : Bool = false,
  write_log~ : Array[UInt32] = [],
) -> Array[Instr] {
  // A block and both arms have one entry. Never carry facts across a
  // backedge, exception handler or join. Bound the cost of copying state.
  fn child(body : Array[Instr]) -> Array[Instr] {
    if descend &&
      !body.is_empty() &&
      (!aliases.is_empty() || !consts.is_empty()) &&
      aliases.length() + consts.length() <= 16 {
      prop_copies_seq(
        body,
        local_types,
        aliases=if aliases.is_empty() { Map([]) } else { aliases.copy() },
        consts=if consts.is_empty() { Map([]) } else { consts.copy() },
        descend~,
        write_log~,
      )
    } else {
      prop_copies_seq(body, local_types, descend~, write_log~)
    }
  }

  fn invalidate(x : UInt32) -> Unit {
    aliases.remove(x)
    consts.remove(x)
    if aliases.is_empty() {
      return
    }
    let to_drop : Array[UInt32] = []
    for k, v in aliases {
      if v == x {
        to_drop.push(k)
      }
    }
    for k in to_drop {
      aliases.remove(k)
    }
  }

  fn invalidate_written(seq : Array[Instr]) -> Unit {
    if aliases.is_empty() && consts.is_empty() {
      return
    }
    for ins in seq {
      match ins {
        LocalSet(l) | LocalTee(l) => {
          invalidate(l)
          write_log.push(l)
        }
        Block(_, b) | Loop(_, b) | TryTable(_, _, b) => invalidate_written(b)
        If(_, t, e) => {
          invalidate_written(t)
          invalidate_written(e)
        }
        _ => ()
      }
    }
  }

  fn clear_state() -> Unit {
    if !aliases.is_empty() {
      aliases.clear()
    }
    if !consts.is_empty() {
      consts.clear()
    }
  }

  fn resolve_alias(x : UInt32) -> UInt32 {
    let mut cur = x
    for _ in 0..<8 {
      match aliases.get(cur) {
        Some(next) => if next == cur { break } else { cur = next }
        None => break
      }
    }
    cur
  }

  fn type_of(idx : UInt32) -> ValType? {
    let i = idx.reinterpret_as_int()
    if i >= 0 && i < local_types.length() {
      Some(local_types[i])
    } else {
      None
    }
  }

  let out : Array[Instr] = Array(capacity=instrs.length())
  let mut changed = false
  for raw_ins in instrs {
    match raw_ins {
      Block(bt, b) => {
        let mark = write_log.length()
        let nb = child(b)
        if descend {
          if !aliases.is_empty() || !consts.is_empty() {
            for k in mark..<write_log.length() {
              invalidate(write_log[k])
            }
          }
        } else {
          clear_state()
        }
        if !physical_equal(nb, b) {
          changed = true
        }
        out.push(Block(bt, nb))
      }
      Loop(bt, b) =>
        if descend {
          if !aliases.is_empty() || !consts.is_empty() {
            invalidate_written(b)
            let nb = child(b)
            if !physical_equal(nb, b) {
              changed = true
            }
            out.push(Loop(bt, nb))
          } else {
            let nb = prop_copies_seq(b, local_types, descend~, write_log~)
            if !physical_equal(nb, b) {
              changed = true
            }
            out.push(Loop(bt, nb))
          }
        } else {
          clear_state()
          let nb = prop_copies_seq(b, local_types, descend~, write_log~)
          if !physical_equal(nb, b) {
            changed = true
          }
          out.push(Loop(bt, nb))
        }
      If(bt, t, e) => {
        let mark = write_log.length()
        let nt = child(t)
        let ne = child(e)
        if descend {
          if !aliases.is_empty() || !consts.is_empty() {
            for k in mark..<write_log.length() {
              invalidate(write_log[k])
            }
          }
        } else {
          clear_state()
        }
        if !physical_equal(nt, t) || !physical_equal(ne, e) {
          changed = true
        }
        out.push(If(bt, nt, ne))
      }
      TryTable(bt, cs, b) => {
        clear_state()
        let nb = prop_copies_seq(b, local_types, descend~, write_log~)
        if !physical_equal(nb, b) {
          changed = true
        }
        out.push(TryTable(bt, cs, nb))
      }
      LocalGet(_) if aliases.is_empty() && consts.is_empty() =>
        out.push(raw_ins)
      LocalGet(x) =>
        match consts.get(x) {
          Some(c_ins) =>
            if atom_encoded_len(c_ins) <= 1 + uleb128_u32_len(x) {
              changed = true
              out.push(c_ins)
            } else {
              let r = resolve_alias(x)
              if r != x {
                changed = true
              }
              out.push(LocalGet(r))
            }
          None => {
            let r = resolve_alias(x)
            if r != x {
              changed = true
            }
            out.push(LocalGet(r))
          }
        }
      LocalSet(dst) | LocalTee(dst) => {
        if descend {
          write_log.push(dst)
        }
        let prev = if out.is_empty() {
          None
        } else {
          Some(out[out.length() - 1])
        }
        invalidate(dst)
        match prev {
          Some(LocalGet(src)) =>
            if src != dst {
              match (type_of(src), type_of(dst)) {
                (Some(ts), Some(td)) if ts == td =>
                  aliases[dst] = resolve_alias(src)
                _ => ()
              }
            }
          Some(I32Const(v)) =>
            if type_of(dst) == Some(I32) {
              consts[dst] = I32Const(v)
            }
          Some(I64Const(v)) =>
            if type_of(dst) == Some(I64) {
              consts[dst] = I64Const(v)
            }
          _ => ()
        }
        out.push(raw_ins)
      }
      Br(_) | BrTable(_, _) | Return | Unreachable | Throw(_) | ThrowRef => {
        clear_state()
        out.push(raw_ins)
      }
      other => out.push(other)
    }
  }
  if !changed {
    instrs
  } else {
    out
  }
}

///|
/// Backward structured liveness analysis with optional dead-store rewriting (`rewrite=true`).
/// Uses fixed-word `LocalBitSet` for zero-hash inner loops.
fn backward_liveness_dse(
  instrs : Array[Instr],
  live_after_exit : LocalBitSet,
  label_stack : Array[LocalBitSet],
  catch_live : LocalBitSet,
  catch_active : Bool,
  empty_bs : LocalBitSet,
  local_types : Array[ValType],
  all_reads : LocalBitSet,
  rewrite : Bool,
) -> (LocalBitSet, Array[Instr]) {
  let n = instrs.length()
  let rev_out : Array[Instr] = Array(capacity=if rewrite { n } else { 0 })
  let mut body_changed = false
  let live = live_after_exit.clone()
  if catch_active {
    live.union_into(catch_live)
  }

  let mut idx = n - 1
  while idx >= 0 {
    let ins = instrs[idx]
    match ins {
      Unreachable | Return | Throw(_) | ThrowRef => {
        if catch_active {
          live.copy_from(catch_live)
        } else {
          live.clear_all()
        }
        if rewrite {
          rev_out.push(ins)
        }
      }
      ReturnCall(_) | ReturnCallIndirect(_, _) | ReturnCallRef(_) => {
        if catch_active {
          live.copy_from(catch_live)
        } else {
          live.clear_all()
        }
        if rewrite {
          rev_out.push(ins)
        }
      }
      Br(l) => {
        live.copy_from(label_bitset_at(label_stack, l, empty_bs))
        if catch_active {
          live.union_into(catch_live)
        }
        if rewrite {
          rev_out.push(ins)
        }
      }
      BrTable(ts, d) => {
        live.copy_from(label_bitset_at(label_stack, d, empty_bs))
        for t in ts {
          live.union_into(label_bitset_at(label_stack, t, empty_bs))
        }
        if catch_active {
          live.union_into(catch_live)
        }
        if rewrite {
          rev_out.push(ins)
        }
      }
      BrIf(l)
      | BrOnNull(l)
      | BrOnNonNull(l)
      | BrOnCast(_, l, _, _)
      | BrOnCastFail(_, l, _, _) => {
        live.union_into(label_bitset_at(label_stack, l, empty_bs))
        if catch_active {
          live.union_into(catch_live)
        }
        if rewrite {
          rev_out.push(ins)
        }
      }
      LocalGet(x) => {
        live.add(x)
        if rewrite {
          rev_out.push(ins)
        }
      }
      LocalSet(x) => {
        let is_live = live.contains(x)
        live.remove(x)
        if catch_active {
          live.union_into(catch_live)
        }
        if rewrite {
          let i = x.reinterpret_as_int()
          let non_null_read_elsewhere = i >= 0 &&
            i < local_types.length() &&
            is_non_null_valtype(local_types[i]) &&
            all_reads.contains(x)
          if !is_live && !non_null_read_elsewhere {
            body_changed = true
            rev_out.push(Drop)
          } else {
            rev_out.push(ins)
          }
        }
      }
      LocalTee(x) => {
        let is_live = live.contains(x)
        live.remove(x)
        if catch_active {
          live.union_into(catch_live)
        }
        if rewrite {
          let i = x.reinterpret_as_int()
          let non_null_read_elsewhere = i >= 0 &&
            i < local_types.length() &&
            is_non_null_valtype(local_types[i]) &&
            all_reads.contains(x)
          if is_live || non_null_read_elsewhere {
            rev_out.push(ins)
          } else {
            body_changed = true
          }
        }
      }
      Block(bt, body) => {
        let exit_live = live
        label_stack.push(exit_live)
        let (lb, new_body) = backward_liveness_dse(
          body, exit_live, label_stack, catch_live, catch_active, empty_bs, local_types,
          all_reads, rewrite,
        )
        ignore(label_stack.pop())
        live.copy_from(lb)
        if catch_active {
          live.union_into(catch_live)
        }
        if rewrite {
          if !physical_equal(new_body, body) {
            body_changed = true
          }
          rev_out.push(Block(bt, new_body))
        }
      }
      If(bt, then_b, else_b) => {
        let exit_live = live
        label_stack.push(exit_live)
        let (lt, new_t) = backward_liveness_dse(
          then_b, exit_live, label_stack, catch_live, catch_active, empty_bs, local_types,
          all_reads, rewrite,
        )
        let (le, new_e) = if else_b.is_empty() {
          (exit_live, else_b)
        } else {
          backward_liveness_dse(
            else_b, exit_live, label_stack, catch_live, catch_active, empty_bs, local_types,
            all_reads, rewrite,
          )
        }
        ignore(label_stack.pop())
        if else_b.is_empty() {
          live.union_into(lt)
        } else {
          live.copy_from(lt)
          live.union_into(le)
        }
        if catch_active {
          live.union_into(catch_live)
        }
        if rewrite {
          if !physical_equal(new_t, then_b) || !physical_equal(new_e, else_b) {
            body_changed = true
          }
          rev_out.push(If(bt, new_t, new_e))
        }
      }
      Loop(bt, body) => {
        let exit_live = live
        // Each local flows independently: the loop transfer is
        // F(H) = gen union (H intersect pass). F(empty) is already
        // its least fixed point, including nested loops and catch edges.
        label_stack.push(empty_bs)
        let (head_live, _) = backward_liveness_dse(
          body, exit_live, label_stack, catch_live, catch_active, empty_bs, local_types,
          all_reads, false,
        )
        ignore(label_stack.pop())
        if !rewrite {
          live.copy_from(head_live)
          idx -= 1
          continue
        }
        label_stack.push(head_live)
        let (lb, new_body) = backward_liveness_dse(
          body, exit_live, label_stack, catch_live, catch_active, empty_bs, local_types,
          all_reads, rewrite,
        )
        ignore(label_stack.pop())
        live.copy_from(lb)
        if catch_active {
          live.union_into(catch_live)
        }
        if rewrite {
          if !physical_equal(new_body, body) {
            body_changed = true
          }
          rev_out.push(Loop(bt, new_body))
        }
      }
      TryTable(bt, catches, body) => {
        let exit_live = live
        let inner_catch = catch_live.clone()
        for c in catches {
          let lbl = match c {
            Catch(_, l) | CatchRef(_, l) | CatchAll(l) | CatchAllRef(l) => l
          }
          inner_catch.union_into(label_bitset_at(label_stack, lbl, empty_bs))
        }
        let inner_active = catch_active || !inner_catch.is_zero()
        label_stack.push(exit_live)
        let (lb, new_body) = backward_liveness_dse(
          body, exit_live, label_stack, inner_catch, inner_active, empty_bs, local_types,
          all_reads, rewrite,
        )
        ignore(label_stack.pop())
        live.copy_from(lb)
        if catch_active {
          live.union_into(catch_live)
        }
        if rewrite {
          if !physical_equal(new_body, body) {
            body_changed = true
          }
          rev_out.push(TryTable(bt, catches, new_body))
        }
      }
      other => {
        if catch_active {
          live.union_into(catch_live)
        }
        if rewrite {
          rev_out.push(other)
        }
      }
    }
    idx -= 1
  }

  if !rewrite || !body_changed {
    (live, instrs)
  } else {
    rev_out.rev_in_place()
    (live, rev_out)
  }
}

///|
fn has_local_write(seq : Array[Instr]) -> Bool {
  for op in seq {
    match op {
      LocalSet(_) | LocalTee(_) => return true
      Block(_, body) | Loop(_, body) | TryTable(_, _, body) =>
        if has_local_write(body) {
          return true
        }
      If(_, yes, no) =>
        if has_local_write(yes) || has_local_write(no) {
          return true
        }
      _ => ()
    }
  }
  false
}

///|
fn pass_local_dse_fast_dirty(
  mod : WasmModule,
  dirty : Array[Bool]?,
) -> (WasmModule, Array[Bool]) {
  local_dse_impl(mod, dirty, false)
}

///|
fn pass_local_dse_dirty(
  mod : WasmModule,
  dirty : Array[Bool]?,
) -> (WasmModule, Array[Bool]) {
  local_dse_impl(mod, dirty, true)
}

///|
fn eliminate_dead_local_writes(
  body : Array[Instr],
  local_types : Array[ValType],
) -> Array[Instr] {
  let num_words = (local_types.length() + 63) / 64
  let all_reads = LocalBitSet::new(num_words)
  if local_types.any(is_non_null_valtype) {
    collect_all_local_reads_bs(body, all_reads)
  }
  let empty = LocalBitSet::new(num_words)
  backward_liveness_dse(
    body,
    empty,
    [empty],
    empty,
    false,
    empty,
    local_types,
    all_reads,
    true,
  ).1
}

///|
fn local_dse_impl(
  mod : WasmModule,
  dirty : Array[Bool]?,
  late : Bool,
) -> (WasmModule, Array[Bool]) {
  let out_changed : Array[Bool] = Array::make(mod.codes.length(), false)
  if mod.codes.is_empty() {
    return (mod, out_changed)
  }
  let flat_types = mod.flat_types()
  let new_codes : Array[FuncBody] = []
  let mut changed = false

  for i, fb in mod.codes {
    let run = match dirty {
      Some(d) => d[i]
      None => true
    }
    if run && has_local_write(fb.body) {
      match build_func_local_types(mod, i, flat_types) {
        None => new_codes.push(fb)
        Some((_, local_types)) => {
          let total = local_types.length()
          if total == 0 {
            new_codes.push(fb)
            continue
          }
          let body1 = prop_copies_seq(fb.body, local_types, descend=late)
          let body2 = eliminate_dead_local_writes(body1, local_types)
          if physical_equal(body2, fb.body) {
            new_codes.push(fb)
          } else {
            let cand : FuncBody = { locals: fb.locals, body: body2, }
            if cand != fb && func_body_len(cand) <= func_body_len(fb) {
              changed = true
              out_changed[i] = true
              new_codes.push(cand)
            } else {
              new_codes.push(fb)
            }
          }
        }
      }
    } else {
      new_codes.push(fb)
    }
  }

  if !changed {
    (mod, out_changed)
  } else {
    ({ ..mod, codes: new_codes, }, out_changed)
  }
}

///|
/// Pass 11: Straight-line copy/const propagation + exact backward structured Dead Local Store Elimination (DSE).
pub fn pass_local_dse(mod : WasmModule) -> WasmModule {
  let (next, _) = pass_local_dse_dirty(mod, None)
  next
}

///|
fn add_interf_edge_matrix(
  interf : FixedArray[LocalBitSet],
  a : UInt32,
  b : UInt32,
) -> Unit {
  if a == b {
    return
  }
  let ai = a.reinterpret_as_int()
  let bi = b.reinterpret_as_int()
  if ai >= 0 && ai < interf.length() && bi >= 0 && bi < interf.length() {
    interf[ai].add(b)
    interf[bi].add(a)
  }
}

///|
fn add_move_affinity(
  aff : Map[UInt32, Map[UInt32, Int32]],
  a : UInt32,
  b : UInt32,
) -> Unit {
  if a == b {
    return
  }
  match aff.get(a) {
    Some(m) => m[b] = m.get(b).unwrap_or(0) + 1
    None => aff[a] = Map([(b, 1)])
  }
  match aff.get(b) {
    Some(m) => m[a] = m.get(a).unwrap_or(0) + 1
    None => aff[b] = Map([(a, 1)])
  }
}

///|
/// Record interference between `x` (excluding `move_src`) and all bits currently set in `live`.
fn record_interf_against_live(
  interf : FixedArray[LocalBitSet],
  x : Int32,
  move_src : Int32,
  live : LocalBitSet,
  total_locals : Int32,
) -> Unit {
  if x < 0 || x >= total_locals {
    return
  }
  let row = interf[x]
  let nwords = live.words.length()
  for wi in 0..<nwords {
    let mut w = live.words[wi]
    if wi == x >> 6 {
      w = w & (1UL << (x & 63)).lnot()
    }
    if move_src >= 0 && wi == move_src >> 6 {
      w = w & (1UL << (move_src & 63)).lnot()
    }
    if w == 0UL {
      continue
    }
    // Reverse edges already exist for previously recorded bits.
    w = w & row.words[wi].lnot()
    row.words[wi] = row.words[wi] | w
    let base = wi << 6
    while w != 0UL {
      let v = base + w.ctz()
      if v < total_locals {
        interf[v].words[x >> 6] = interf[v].words[x >> 6] | (1UL << (x & 63))
      }
      w = w & (w - 1UL)
    }
  }
}

///|
/// Backward structured liveness that records dense bit-matrix interference edges and move affinities.
fn backward_liveness_interf(
  instrs : Array[Instr],
  live_after_exit : LocalBitSet,
  label_stack : Array[LocalBitSet],
  catch_live : LocalBitSet,
  catch_active : Bool,
  empty_bs : LocalBitSet,
  record : Bool,
  total_locals : Int32,
  interf : FixedArray[LocalBitSet],
  aff : Map[UInt32, Map[UInt32, Int32]],
) -> LocalBitSet {
  let n = instrs.length()
  let live = live_after_exit.clone()
  if catch_active {
    live.union_into(catch_live)
  }

  let mut idx = n - 1
  while idx >= 0 {
    let ins = instrs[idx]
    match ins {
      Unreachable
      | Return
      | Throw(_)
      | ThrowRef
      | ReturnCall(_)
      | ReturnCallIndirect(_, _)
      | ReturnCallRef(_) =>
        if catch_active {
          live.copy_from(catch_live)
        } else {
          live.clear_all()
        }
      Br(l) => {
        live.copy_from(label_bitset_at(label_stack, l, empty_bs))
        if catch_active {
          live.union_into(catch_live)
        }
      }
      BrTable(ts, d) => {
        live.copy_from(label_bitset_at(label_stack, d, empty_bs))
        for t in ts {
          live.union_into(label_bitset_at(label_stack, t, empty_bs))
        }
        if catch_active {
          live.union_into(catch_live)
        }
      }
      BrIf(l)
      | BrOnNull(l)
      | BrOnNonNull(l)
      | BrOnCast(_, l, _, _)
      | BrOnCastFail(_, l, _, _) => {
        live.union_into(label_bitset_at(label_stack, l, empty_bs))
        if catch_active {
          live.union_into(catch_live)
        }
      }
      LocalGet(x) => live.add(x)
      LocalSet(x) | LocalTee(x) => {
        if record {
          let move_src : Int32 = if idx > 0 {
            match instrs[idx - 1] {
              LocalGet(s) => {
                add_move_affinity(aff, x, s)
                s.reinterpret_as_int()
              }
              _ => -1
            }
          } else {
            -1
          }
          record_interf_against_live(
            interf,
            x.reinterpret_as_int(),
            move_src,
            live,
            total_locals,
          )
        }
        live.remove(x)
        if catch_active {
          live.union_into(catch_live)
        }
      }
      Block(_, body) => {
        let exit_live = live
        label_stack.push(exit_live)
        live.copy_from(
          backward_liveness_interf(
            body, exit_live, label_stack, catch_live, catch_active, empty_bs, record,
            total_locals, interf, aff,
          ),
        )
        ignore(label_stack.pop())
        if catch_active {
          live.union_into(catch_live)
        }
      }
      If(_, then_b, else_b) => {
        let exit_live = live
        label_stack.push(exit_live)
        let lt = backward_liveness_interf(
          then_b, exit_live, label_stack, catch_live, catch_active, empty_bs, record,
          total_locals, interf, aff,
        )
        let le = if else_b.is_empty() {
          exit_live
        } else {
          backward_liveness_interf(
            else_b, exit_live, label_stack, catch_live, catch_active, empty_bs, record,
            total_locals, interf, aff,
          )
        }
        ignore(label_stack.pop())
        if else_b.is_empty() {
          live.union_into(lt)
        } else {
          live.copy_from(lt)
          live.union_into(le)
        }
        if catch_active {
          live.union_into(catch_live)
        }
      }
      Loop(_, body) => {
        let exit_live = live
        // Each local flows independently: the loop transfer is
        // F(H) = gen union (H intersect pass). F(empty) is already
        // its least fixed point, including nested loops and catch edges.
        label_stack.push(empty_bs)
        let head_live = backward_liveness_interf(
          body, exit_live, label_stack, catch_live, catch_active, empty_bs, false,
          total_locals, interf, aff,
        )
        ignore(label_stack.pop())
        if !record {
          live.copy_from(head_live)
          idx -= 1
          continue
        }
        label_stack.push(head_live)
        live.copy_from(
          backward_liveness_interf(
            body, exit_live, label_stack, catch_live, catch_active, empty_bs, record,
            total_locals, interf, aff,
          ),
        )
        ignore(label_stack.pop())
        if catch_active {
          live.union_into(catch_live)
        }
      }
      TryTable(_, catches, body) => {
        let exit_live = live
        let inner_catch = catch_live.clone()
        for c in catches {
          let lbl = match c {
            Catch(_, l) | CatchRef(_, l) | CatchAll(l) | CatchAllRef(l) => l
          }
          inner_catch.union_into(label_bitset_at(label_stack, lbl, empty_bs))
        }
        let inner_active = catch_active || !inner_catch.is_zero()
        label_stack.push(exit_live)
        live.copy_from(
          backward_liveness_interf(
            body, exit_live, label_stack, inner_catch, inner_active, empty_bs, record,
            total_locals, interf, aff,
          ),
        )
        ignore(label_stack.pop())
        if catch_active {
          live.union_into(catch_live)
        }
      }
      _ => if catch_active { live.union_into(catch_live) }
    }
    idx -= 1
  }
  live
}

///|
fn coalesce_func_locals(
  fb : FuncBody,
  param_count : UInt32,
  local_types : Array[ValType],
  reuse_entry~ : Bool = false,
  limit~ : Int32 = 512,
) -> FuncBody {
  let total = local_types.length()
  let p_len = param_count.reinterpret_as_int()
  if total <= p_len || total > limit {
    return fb
  }

  let uses = FixedArray::make(total, 0)
  count_local_uses(fb.body, uses)
  let num_words = (total + 63) / 64
  let interf = FixedArray::makei(total, _ => LocalBitSet::new(num_words))
  let aff : Map[UInt32, Map[UInt32, Int32]] = Map([])
  let empty_bs = LocalBitSet::new(num_words)
  let label_stack : Array[LocalBitSet] = [empty_bs]
  let entry_live = backward_liveness_interf(
    fb.body,
    empty_bs,
    label_stack,
    empty_bs,
    false,
    empty_bs,
    true,
    total,
    interf,
    aff,
  )

  // All locals live at function entry (including parameters) mutually interfere
  let entry_list : Array[UInt32] = []
  for p in 0..<p_len {
    entry_list.push(p.reinterpret_as_uint())
  }
  for idx in p_len..<total {
    let v = idx.reinterpret_as_uint()
    if entry_live.contains(v) {
      entry_list.push(v)
    }
  }
  for i in 0..<entry_list.length() {
    for j in (i + 1)..<entry_list.length() {
      add_interf_edge_matrix(interf, entry_list[i], entry_list[j])
    }
  }

  // Color slots: 0..<p_len are fixed parameter slots; colors >= p_len are newly allocated non-param slots
  let color_type : Array[ValType] = []
  let pinned : Array[Bool] = []
  let color_bitsets : Array[LocalBitSet] = []
  let assigned = FixedArray::make(total, -1)

  for p in 0..<p_len {
    let pu = p.reinterpret_as_uint()
    color_type.push(local_types[p])
    pinned.push(false)
    let cbs = LocalBitSet::new(num_words)
    cbs.add(pu)
    color_bitsets.push(cbs)
    assigned[p] = p
  }

  // Reserve distinct colors for locals live on entry. Later definitions can
  // share those colors once the zero-initialized value is dead.
  let candidates : Array[(UInt32, Int32)] = []
  for idx in p_len..<total {
    let l = idx.reinterpret_as_uint()
    let u = uses[idx]
    if u == 0 {
      continue
    }
    if entry_live.contains(l) {
      let c = color_type.length()
      color_type.push(local_types[idx])
      pinned.push(true)
      let cbs = LocalBitSet::new(num_words)
      cbs.add(l)
      color_bitsets.push(cbs)
      assigned[idx] = c
    } else {
      candidates.push((l, u))
    }
  }

  if candidates.is_empty() {
    return fb
  }

  // Sort non-pinned used locals by use frequency descending for optimal 1-byte LEB128 slot allocation
  candidates.sort_by((a, b) => {
    let cmp = b.1.compare(a.1)
    if cmp != 0 {
      cmp
    } else {
      a.0.compare(b.0)
    }
  })

  let weights = FixedArray::make(total, 0)
  for item in candidates {
    let (l, _) = item
    let li = l.reinterpret_as_int()
    let vt = local_types[li]
    let row = interf[li]
    let mut best_color = -1
    let mut best_score = -1

    // Sum affinities by assigned color once, even for very large slots.
    let mut weighted = false
    if aff.get(l) is Some(neighbors) {
      for neighbor, weight in neighbors {
        if assigned.get(neighbor.reinterpret_as_int()) is Some(c) && c >= 0 {
          weighted = true
          weights[c] += weight
        }
      }
    }
    for c in 0..<color_type.length() {
      if color_type[c] != vt {
        continue
      }
      if !reuse_entry && pinned[c] {
        continue
      }
      if row.intersects(color_bitsets[c]) {
        continue
      }
      let mut score = weights[c] * 100
      if c < p_len {
        score += 10
      } else if c < 128 {
        score += 5
      }
      if best_color < 0 || score > best_score {
        best_color = c
        best_score = score
        // Without affinities, the first compatible color is optimal.
        if !weighted {
          break
        }
      }
    }

    if weighted {
      for c in 0..<color_type.length() {
        weights[c] = 0
      }
    }
    if best_color >= 0 {
      color_bitsets[best_color].add(l)
      assigned[li] = best_color
    } else {
      let c = color_type.length()
      color_type.push(vt)
      pinned.push(false)
      let cbs = LocalBitSet::new(num_words)
      cbs.add(l)
      color_bitsets.push(cbs)
      assigned[li] = c
    }
  }

  let new_non_param_count = color_type.length() - p_len
  let old_non_param_count = total - p_len

  let mut any_remapped = false
  let mut delta = 0
  let remap = FixedArray::makei(total, i => {
    let old = i.reinterpret_as_uint()
    let c = assigned[i]
    if c < 0 || c == i {
      return old
    }
    any_remapped = true
    let target = c.reinterpret_as_uint()
    delta += uses[i] * (uleb128_u32_len(target) - uleb128_u32_len(old))
    target
  })
  if !any_remapped && new_non_param_count == old_non_param_count {
    return fb
  }

  let new_non_param_types : Array[ValType] = []
  for c in p_len..<color_type.length() {
    new_non_param_types.push(color_type[c])
  }
  let locals = compress_local_types(new_non_param_types)
  delta += local_decl_size(locals) - local_decl_size(fb.locals)
  if delta < 0 || (delta == 0 && new_non_param_count < old_non_param_count) {
    { locals, body: remap_locals_in_instrs(fb.body, remap), }
  } else {
    fb
  }
}

///|
fn pass_coalesce_locals_dirty(
  mod : WasmModule,
  dirty : Array[Bool]?,
) -> (WasmModule, Array[Bool]) {
  coalesce_locals_impl(mod, dirty, false)
}

///|
fn coalesce_locals_impl(
  mod : WasmModule,
  dirty : Array[Bool]?,
  late : Bool,
) -> (WasmModule, Array[Bool]) {
  let out_changed : Array[Bool] = Array::make(mod.codes.length(), false)
  if mod.codes.is_empty() {
    return (mod, out_changed)
  }
  let flat_types = mod.flat_types()
  let new_codes : Array[FuncBody] = []
  let mut changed = false

  for i, fb in mod.codes {
    let run = match dirty {
      Some(d) => d[i]
      None => true
    }
    if run && !fb.locals.is_empty() {
      match build_func_local_types(mod, i, flat_types) {
        None => new_codes.push(fb)
        Some((pcnt, local_types)) => {
          let opt_fb = coalesce_func_locals(
            fb,
            pcnt,
            local_types,
            reuse_entry=late,
          )
          if !physical_equal(opt_fb, fb) && opt_fb != fb {
            changed = true
            out_changed[i] = true
            new_codes.push(opt_fb)
          } else {
            new_codes.push(fb)
          }
        }
      }
    } else {
      new_codes.push(fb)
    }
  }

  if !changed {
    (mod, out_changed)
  } else {
    ({ ..mod, codes: new_codes, }, out_changed)
  }
}

///|
/// Pass 12: BitSet interference-graph & copy-affinity greedy graph-coloring local slot coalescing.
/// Safely pins zero-init entry-live locals, preserves parameter ABI indices, and enforces exact ValType & size profitability.
pub fn pass_coalesce_locals(mod : WasmModule) -> WasmModule {
  let (next, _) = pass_coalesce_locals_dirty(mod, None)
  next
}

///|
// Run once after inlining and outlining. Bound the dense matrix to 512 KiB
// per function and avoid repeating this work in the convergence loop.
fn pass_wide_locals(mod : WasmModule, threshold : UInt32) -> WasmModule {
  let types = mod.flat_types()
  let mut changed = false
  let codes = mod.codes.mapi((i, fb) => {
    let mut count = def_param_count(mod, i, types)
    for group in fb.locals {
      count += group.count
    }
    guard count > threshold &&
      count <= 2048U &&
      build_func_local_types(mod, i, types) is Some((params, locals)) else {
      return fb
    }
    let next = coalesce_func_locals(fb, params, locals, limit=2048)
    if physical_equal(next, fb) {
      return fb
    }
    let compact = optimize_func_locals(
      { ..next, body: peephole_seq(next.body), },
      params,
    )
    if func_body_len(compact) >= func_body_len(fb) {
      return fb
    }
    changed = true
    compact
  })
  if !changed {
    return mod
  }
  let candidate = { ..mod, codes, }
  validate_decoded(candidate, None, unchanged_from=mod.codes) catch {
    _ => return mod
  }
  candidate
}
