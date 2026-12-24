///|
fn default_const_for_valtype(vt : ValType) -> Instr? {
  match vt {
    I32 => Some(I32Const(0))
    I64 => Some(I64Const(0L))
    F32 => Some(F32Const(0U))
    F64 => Some(F64Const(0UL))
    RefNull(ht) => Some(RefNull(ht))
    ShortRef(b) =>
      if b == b'\x70' ||
        b == b'\x6F' ||
        b == b'\x6E' ||
        b == b'\x6D' ||
        b == b'\x6C' ||
        b == b'\x6B' ||
        b == b'\x6A' ||
        b == b'\x71' ||
        b == b'\x72' ||
        b == b'\x73' ||
        b == b'\x69' ||
        b == b'\x74' {
        Some(RefNull(Abstract(b)))
      } else {
        None
      }
    _ => None
  }
}

///|
fn expand_local_types(locals : Array[LocalGroup]) -> Array[ValType] {
  let out : Array[ValType] = []
  for lg in locals {
    let n = lg.count.reinterpret_as_int()
    for _ in 0..<n {
      out.push(lg.val_type)
    }
  }
  out
}

///|
fn compress_local_types(types : Array[ValType]) -> Array[LocalGroup] {
  let out : Array[LocalGroup] = []
  for vt in types {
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
fn body_has_return(instrs : Array[Instr]) -> Bool {
  for ins in instrs {
    match ins {
      Return => return true
      Block(_, b) | Loop(_, b) | TryTable(_, _, b) =>
        if body_has_return(b) {
          return true
        }
      If(_, t, e) => if body_has_return(t) || body_has_return(e) { return true }
      _ => ()
    }
  }
  false
}

///|
fn body_has_forbidden_inline_ops(
  instrs : Array[Instr],
  self_fidx : UInt32,
) -> Bool {
  for ins in instrs {
    match ins {
      Call(f) => if f == self_fidx { return true }
      ReturnCall(_)
      | ReturnCallIndirect(_, _)
      | ReturnCallRef(_)
      | TryTable(_, _, _) => return true
      Block(_, b) | Loop(_, b) =>
        if body_has_forbidden_inline_ops(b, self_fidx) {
          return true
        }
      If(_, t, e) =>
        if body_has_forbidden_inline_ops(t, self_fidx) ||
          body_has_forbidden_inline_ops(e, self_fidx) {
          return true
        }
      _ => ()
    }
  }
  false
}

///|
fn collect_direct_calls_and_refs(
  instrs : Array[Instr],
  call_counts : Map[UInt32, Int32],
  direct_edges : Map[UInt32, Bool],
  retained : Map[UInt32, Bool],
) -> Unit {
  for ins in instrs {
    match ins {
      Call(f) => {
        call_counts[f] = call_counts.get(f).unwrap_or(0) + 1
        direct_edges[f] = true
      }
      ReturnCall(f) => {
        retained[f] = true
        direct_edges[f] = true
      }
      RefFunc(f) => retained[f] = true
      Block(_, b) | Loop(_, b) | TryTable(_, _, b) =>
        collect_direct_calls_and_refs(b, call_counts, direct_edges, retained)
      If(_, t, e) => {
        collect_direct_calls_and_refs(t, call_counts, direct_edges, retained)
        collect_direct_calls_and_refs(e, call_counts, direct_edges, retained)
      }
      _ => ()
    }
  }
}

///|
fn collect_init_ref_funcs(
  instrs : Array[Instr],
  retained : Map[UInt32, Bool],
) -> Unit {
  for ins in instrs {
    match ins {
      RefFunc(f) => retained[f] = true
      Block(_, b) | Loop(_, b) | TryTable(_, _, b) =>
        collect_init_ref_funcs(b, retained)
      If(_, t, e) => {
        collect_init_ref_funcs(t, retained)
        collect_init_ref_funcs(e, retained)
      }
      _ => ()
    }
  }
}

///|
fn rewrite_inlined_body(
  instrs : Array[Instr],
  local_remap : Map[UInt32, UInt32],
  depth : UInt32,
  bound~ : Map[UInt32, Instr] = Map([]),
) -> Array[Instr] {
  let out : Array[Instr] = []
  for ins in instrs {
    let rw : Instr = match ins {
      Return => Br(depth)
      LocalGet(l) =>
        bound.get(l).unwrap_or(LocalGet(local_remap.get(l).unwrap_or(l)))
      LocalSet(l) => LocalSet(local_remap.get(l).unwrap_or(l))
      LocalTee(l) => LocalTee(local_remap.get(l).unwrap_or(l))
      Block(bt, b) =>
        Block(bt, rewrite_inlined_body(b, local_remap, depth + 1U, bound~))
      Loop(bt, b) =>
        Loop(bt, rewrite_inlined_body(b, local_remap, depth + 1U, bound~))
      If(bt, t, e) =>
        If(
          bt,
          rewrite_inlined_body(t, local_remap, depth + 1U, bound~),
          rewrite_inlined_body(e, local_remap, depth + 1U, bound~),
        )
      TryTable(bt, cs, b) =>
        TryTable(
          bt,
          cs,
          rewrite_inlined_body(b, local_remap, depth + 1U, bound~),
        )
      other => other
    }
    out.push(rw)
  }
  out
}

///|
fn instrs_encoded_size(instrs : Array[Instr]) -> Int32 {
  let w = BinWriter::sizer()
  for ins in instrs {
    write_instr(w, ins)
  }
  w.length()
}

///|
priv struct InlineCandidate {
  params : Array[ValType]
  result_bt : BlockType
  non_param_locals : Array[ValType]
  body : Array[Instr]
  needs_block_wrap : Bool
  instr_count : Int32
  is_single_internal : Bool
  loop_only : Bool
  loop_candidate : Bool
  reclaimed_bytes : Int32
  reads : FixedArray[Int32]
  writes : FixedArray[Int32]
  stack_prefix : Int32
}

///|
/// Pass 8: Size-aware function inliner for single-use internal helpers and zero-overhead tiny wrappers.
/// Preserves Wasm 2.0 + WasmGC loop local initialization, exact `return`/`br 0` block unwinding, and mutual-recursion safety.
/// The speed preset also gives private loop calls a bounded growth allowance.
pub fn pass_inline(
  mod : WasmModule,
  prefer_speed~ : Bool = false,
  max_multi_instrs~ : Int32 = 6,
  max_single_instrs~ : Int32 = 80,
) -> WasmModule {
  pass_inline_with_budget(
    mod, prefer_speed, max_multi_instrs, max_single_instrs, false, 0,
  )
}

///|
fn pass_inline_with_budget(
  mod : WasmModule,
  prefer_speed : Bool,
  max_multi_instrs : Int32,
  max_single_instrs : Int32,
  signature_credit : Bool,
  cleanup_credit : Int32,
  private_only~ : Bool = false,
) -> WasmModule {
  if mod.codes.length() < 2 {
    return mod
  }
  let type_credit = if signature_credit {
    unique_function_type_sizes(mod)
  } else {
    []
  }
  let imp_funcs = mod.imported_func_count()
  let flat_types = mod.flat_types()
  let mutable_globals = build_mutable_global_set(mod)

  // Collect call-site counts, direct call graph, and externally retained functions
  let call_counts : Map[UInt32, Int32] = Map([])
  let call_graph : Map[UInt32, Map[UInt32, Bool]] = Map([])
  let retained : Map[UInt32, Bool] = Map([])

  for exp in mod.exports {
    if exp.kind == Func {
      retained[exp.idx] = true
    }
  }
  match mod.start_func {
    Some(f) => retained[f] = true
    None => ()
  }
  for tt in mod.tables {
    match tt.init_expr {
      Some(ex) => collect_init_ref_funcs(ex, retained)
      None => ()
    }
  }
  for gd in mod.globals {
    collect_init_ref_funcs(gd.init, retained)
  }
  for el in mod.elements {
    if !is_declarative(el) {
      for f in el.func_indices {
        retained[f] = true
      }
    }
    for ex in el.init_exprs {
      if !(is_declarative(el) && ex is [RefFunc(_)]) {
        collect_init_ref_funcs(ex, retained)
      }
    }
  }
  for i, fb in mod.codes {
    let fidx = imp_funcs + i.reinterpret_as_uint()
    let edges : Map[UInt32, Bool] = Map([])
    collect_direct_calls_and_refs(fb.body, call_counts, edges, retained)
    call_graph[fidx] = edges
  }

  // Build eligible callee table
  let candidates : Map[UInt32, InlineCandidate] = Map([])
  fn prepare_candidate(i : Int32, fb : FuncBody) -> Unit {
    let fidx = imp_funcs + i.reinterpret_as_uint()
    let calls = call_counts.get(fidx).unwrap_or(0)
    if calls == 0 {
      return
    }
    let tidx = mod.func_types[i].reinterpret_as_int()
    if tidx < 0 || tidx >= flat_types.length() {
      return
    }
    let (params, results) = match flat_types[tidx].comp {
      Func(ps, rs) => (ps, rs)
      _ => return
    }
    // Shared callees with locals cannot use the multi-call path.
    let is_single_internal = calls == 1 && !retained.contains(fidx)
    if private_only && retained.contains(fidx) {
      return
    }
    if body_has_forbidden_inline_ops(fb.body, fidx) {
      return
    }

    let non_param_locals = expand_local_types(fb.locals)
    for vt in non_param_locals {
      if default_const_for_valtype(vt) is None && !is_non_null_valtype(vt) {
        return
      }
    }

    let icnt = count_instrs(fb.body)
    let needs_wrap = body_has_return(fb.body) ||
      instrs_branch_to_depth(fb.body, 0U) ||
      (fb.body.last() is Some(last) && is_unconditional_terminator(last))
    let nlocals = params.length() + non_param_locals.length()
    let reads = FixedArray::make(nlocals, 0)
    let writes = FixedArray::make(nlocals, 0)
    count_local_rw_v2(fb.body, reads, writes)
    let mut stack_prefix = -1
    if (non_param_locals.is_empty() || private_only) &&
      !needs_wrap &&
      fb.body.length() >= params.length() {
      stack_prefix = 0
      for pi in 0..<params.length() {
        let l = pi.reinterpret_as_uint()
        if fb.body[pi] != LocalGet(l) || reads[pi] != 1 || writes[pi] != 0 {
          break
        }
        stack_prefix += 1
      }
    }
    let is_stack_thunk = non_param_locals.is_empty() &&
      stack_prefix == params.length() &&
      fb.body.length() - stack_prefix <= max_multi_instrs
    if !prefer_speed &&
      !is_single_internal &&
      !is_stack_thunk &&
      (params.length() > 4 || fb.locals.any(g => g.count != 0U)) {
      return
    }

    let eligible = if is_single_internal && icnt <= max_single_instrs {
      true
    } else if is_stack_thunk {
      true
    } else if non_param_locals.is_empty() &&
      params.length() <= 4 &&
      icnt <= max_multi_instrs {
      true
    } else {
      false
    }
    let loop_candidate = prefer_speed &&
      !retained.contains(fidx) &&
      params.length() <= 4 &&
      non_param_locals.length() <= (if is_single_internal { 16 } else { 4 }) &&
      (if is_single_internal { icnt <= max_single_instrs } else { icnt <= 32 })
    if !eligible && !loop_candidate {
      return
    }

    let result_bt : BlockType = match results {
      [] => Empty
      [r] => Val(r)
      _ if !needs_wrap => Empty
      _ if params.is_empty() => TypeIdx(mod.func_types[i])
      _ => return
    }
    // In the private pass, several direct calls can jointly pay for removing a
    // helper. Divide its body, function entry and unique signature across
    // the sites, reserving one byte of net savings. No cleanup allowance
    // for shared callees. DCE and the whole-module size check decide
    // whether the credit was actually realized.
    let shared = private_only && calls > 1
    let reclaimed_bytes = if is_single_internal || shared {
      let body_bytes = func_body_len(fb)
      let credit = body_bytes +
        uleb128_u32_len(body_bytes.reinterpret_as_uint()) +
        uleb128_u32_len(mod.func_types[i]) +
        type_credit.get(tidx).unwrap_or(0)
      if shared {
        (credit - 1) / calls
      } else {
        credit + cleanup_credit
      }
    } else {
      0
    }
    candidates[fidx] = {
      params,
      result_bt,
      non_param_locals,
      body: fb.body,
      needs_block_wrap: needs_wrap,
      instr_count: icnt,
      is_single_internal,
      loop_only: !eligible,
      loop_candidate,
      reclaimed_bytes,
      reads,
      writes,
      stack_prefix,
    }
  }
  for i, fb in mod.codes {
    prepare_candidate(i, fb)
  }

  if candidates.is_empty() {
    return mod
  }

  let mut any_inlined = false
  let new_codes = mod.codes.copy()

  // The first traversal gives callee-first order. The reverse traversal
  // labels strongly connected components so each call site's recursion
  // check is constant time.
  let forward : Array[Array[Int32]] = Array::makei(mod.codes.length(), _ => [])
  let reverse : Array[Array[Int32]] = Array::makei(mod.codes.length(), _ => [])
  for i in 0..<mod.codes.length() {
    let f = imp_funcs + i.reinterpret_as_uint()
    if call_graph.get(f) is Some(edges) {
      for target, _ in edges {
        let j = (target - imp_funcs).reinterpret_as_int()
        if j >= 0 && j < mod.codes.length() {
          forward[i].push(j)
          reverse[j].push(i)
        }
      }
    }
  }
  let order : Array[Int32] = []
  let visited = Array::make(mod.codes.length(), false)
  let pending : Array[(Int32, Bool)] = []
  for i in 0..<mod.codes.length() {
    if visited[i] {
      continue
    }
    pending.push((i, false))
    while pending.pop() is Some((j, leaving)) {
      if leaving {
        order.push(j)
      } else if !visited[j] {
        visited[j] = true
        pending.push((j, true))
        for target in forward[j] {
          if !visited[target] {
            pending.push((target, false))
          }
        }
      }
    }
  }
  let component = Array::make(mod.codes.length(), -1)
  let stack : Array[Int32] = []
  for k = order.length() - 1; k >= 0; k = k - 1 {
    let root = order[k]
    if component[root] >= 0 {
      continue
    }
    component[root] = root
    stack.push(root)
    while stack.pop() is Some(i) {
      for caller in reverse[i] {
        if component[caller] < 0 {
          component[caller] = root
          stack.push(caller)
        }
      }
    }
  }
  // Charge only the excess over the existing size model. Count encoded
  // local declarations and body-length LEB changes, even on stack splices.
  let mut module_credit = 512
  for i in order {
    let fb = mod.codes[i]
    let caller_fidx = imp_funcs + i.reinterpret_as_uint()
    guard call_graph.get(caller_fidx) is Some(edges) &&
      edges.iter().any(pair => candidates.contains(pair.0)) else {
      continue
    }
    let caller_param_count = def_param_count(mod, i, flat_types)
    let mut caller_slots = 0
    for lg in fb.locals {
      caller_slots += lg.count.reinterpret_as_int()
    }
    let mut caller_groups = fb.locals
    let mut added_instrs = 0
    let mut changed_caller = false
    let mut body_size = func_body_len(fb)
    let mut decl_size = local_decl_size(fb.locals)
    fn entry_size(size : Int32) -> Int32 {
      size + uleb128_u32_len(size.reinterpret_as_uint())
    }
    let mut caller_credit = 96
    fn accept_size(
      instr_delta : Int32,
      next_decl_size : Int32,
      reclaimed : Int32,
      allowance : Int32,
    ) -> Bool {
      let next = body_size + instr_delta + next_decl_size - decl_size
      let growth = (entry_size(next) - entry_size(body_size) - reclaimed).max(0)
      if next > 131072 ||
        growth > allowance ||
        growth > caller_credit ||
        growth > module_credit {
        return false
      }
      module_credit -= growth
      caller_credit -= growth
      body_size = next
      decl_size = next_decl_size
      true
    }

    fn inline_seq(seq : Array[Instr], loop_depth : Int32) -> Array[Instr] {
      let out : Array[Instr] = []
      for ins in seq {
        match ins {
          Block(bt, b) => out.push(Block(bt, inline_seq(b, loop_depth)))
          Loop(bt, b) => out.push(Loop(bt, inline_seq(b, loop_depth + 1)))
          If(bt, t, e) =>
            out.push(
              If(bt, inline_seq(t, loop_depth), inline_seq(e, loop_depth)),
            )
          TryTable(bt, cs, b) =>
            out.push(TryTable(bt, cs, inline_seq(b, loop_depth)))
          Call(callee_fidx) =>
            match candidates.get(callee_fidx) {
              Some(cand) =>
                if (!cand.loop_only || loop_depth > 0) &&
                  callee_fidx != caller_fidx &&
                  added_instrs + cand.instr_count <=
                  (if private_only { 8192 } else { 2048 }) &&
                  component[(callee_fidx - imp_funcs).reinterpret_as_int()] !=
                  component[i] {
                  let hot = cand.loop_candidate && loop_depth > 0
                  let allowance = if !hot {
                    0
                  } else if cand.is_single_internal {
                    64
                  } else {
                    48
                  }
                  let call_sz = 1 + uleb128_u32_len(callee_fidx)
                  // A prefix that pushes each parameter once, in order, is
                  // already on the caller stack.
                  if cand.non_param_locals.is_empty() &&
                    cand.stack_prefix == cand.params.length() {
                    let rest : Array[Instr] = []
                    for idx in cand.stack_prefix..<cand.body.length() {
                      rest.push(cand.body[idx])
                    }
                    let splice_sz = instrs_encoded_size(rest)
                    let budget = cand.reclaimed_bytes +
                      (if prefer_speed && !cand.is_single_internal {
                        1
                      } else {
                        0
                      })
                    if accept_size(
                        splice_sz - call_sz,
                        decl_size,
                        budget,
                        allowance,
                      ) {
                      changed_caller = true
                      any_inlined = true
                      added_instrs += cand.instr_count
                      for ci in rest {
                        out.push(ci)
                      }
                      continue
                    } else {
                      out.push(ins)
                      continue
                    }
                  }

                  // General path: build tentative expansion first so we can verify exact byte profitability
                  let base_slot = caller_param_count +
                    caller_slots.reinterpret_as_uint()
                  let local_remap : Map[UInt32, UInt32] = Map([])
                  let extra_types : Array[ValType] = []
                  let expansion : Array[Instr] = []
                  let p_len = cand.params.length()
                  let bound : Map[UInt32, Instr] = Map([])
                  let mut stack_params = p_len
                  let mut removed_bytes = 0
                  // Capture stable arguments before substituting them in the callee.
                  // The inlined body writes only its own fresh local slots.
                  while (cand.is_single_internal || private_only || hot) &&
                        stack_params > 0 &&
                        out.length() > p_len - stack_params {
                    let l = (stack_params - 1).reinterpret_as_uint()
                    let arg = out[out.length() - 1 - (p_len - stack_params)]
                    let (stable, _) = is_sinkable_pure_atom(
                      arg, mutable_globals,
                    )
                    if !stable || cand.writes[l.reinterpret_as_int()] != 0 {
                      break
                    }
                    bound[l] = arg
                    removed_bytes += instr_encoded_size(arg)
                    stack_params -= 1
                  }
                  let forwarded = if signature_credit && cand.stack_prefix > 0 {
                    if cand.stack_prefix < stack_params {
                      cand.stack_prefix
                    } else {
                      stack_params
                    }
                  } else {
                    0
                  }
                  for pi in forwarded..<stack_params {
                    let l = pi.reinterpret_as_uint()
                    if cand.reads[pi] != 0 || cand.writes[pi] != 0 {
                      let slot = base_slot +
                        extra_types.length().reinterpret_as_uint()
                      extra_types.push(cand.params[pi])
                      local_remap[l] = slot
                    }
                  }
                  for rev = stack_params - 1; rev >= forwarded; rev = rev - 1 {
                    match local_remap.get(rev.reinterpret_as_uint()) {
                      Some(slot) => expansion.push(LocalSet(slot))
                      None => expansion.push(Drop)
                    }
                  }

                  // Each site has its own slots. Only a loop can revisit a site in the same frame.
                  let need_zero_reset = loop_depth > 0
                  for li, vt in cand.non_param_locals {
                    let old_idx = p_len + li
                    if cand.reads[old_idx] != 0 || cand.writes[old_idx] != 0 {
                      let slot = base_slot +
                        extra_types.length().reinterpret_as_uint()
                      extra_types.push(vt)
                      local_remap[old_idx.reinterpret_as_uint()] = slot
                      if need_zero_reset {
                        match default_const_for_valtype(vt) {
                          Some(z) => {
                            expansion.push(z)
                            expansion.push(LocalSet(slot))
                          }
                          None => ()
                        }
                      }
                    }
                  }

                  let rewritten = rewrite_inlined_body(
                    if forwarded == 0 {
                      cand.body
                    } else {
                      cand.body[forwarded:].to_owned()
                    },
                    local_remap,
                    0U,
                    bound~,
                  )
                  if cand.needs_block_wrap {
                    expansion.push(Block(cand.result_bt, rewritten))
                  } else {
                    for ci in rewritten {
                      expansion.push(ci)
                    }
                  }

                  let next_groups = if extra_types.is_empty() {
                    caller_groups
                  } else {
                    let groups = caller_groups.copy()
                    for lg in compress_local_types(extra_types) {
                      match groups.last() {
                        Some(prev) if prev.val_type == lg.val_type =>
                          groups[groups.length() - 1] = {
                            ..prev,
                            count: prev.count + lg.count,
                          }
                        _ => groups.push(lg)
                      }
                    }
                    groups
                  }
                  let next_decl_size = if physical_equal(
                      next_groups, caller_groups,
                    ) {
                    decl_size
                  } else {
                    local_decl_size(next_groups)
                  }
                  if caller_param_count.reinterpret_as_int() +
                    caller_slots +
                    extra_types.length() <=
                    50000 &&
                    accept_size(
                      instrs_encoded_size(expansion) - call_sz - removed_bytes,
                      next_decl_size,
                      cand.reclaimed_bytes,
                      allowance,
                    ) {
                    changed_caller = true
                    any_inlined = true
                    added_instrs += cand.instr_count
                    caller_slots += extra_types.length()
                    caller_groups = next_groups
                    for _ in stack_params..<p_len {
                      ignore(out.pop())
                    }
                    for ci in expansion {
                      out.push(ci)
                    }
                  } else {
                    out.push(ins)
                  }
                } else {
                  out.push(ins)
                }
              None => out.push(ins)
            }
          other => out.push(other)
        }
      }
      out
    }

    let new_body = inline_seq(fb.body, 0)
    if changed_caller {
      let next = { locals: caller_groups, body: new_body, }
      new_codes[i] = next
      if candidates.contains(caller_fidx) {
        candidates.remove(caller_fidx)
        prepare_candidate(i, next)
      }
    }
  }

  if !any_inlined {
    mod
  } else {
    { ..mod, codes: new_codes, }
  }
}

///|
fn pass_inline_gc_signatures(
  mod : WasmModule,
  config : OptConfig,
  after_outline~ : Bool = false,
) -> WasmModule {
  // Allow bounded growth while bindings are still present. Require the
  // complete rewrite after local cleanup and DCE to save encoded bytes.
  let private_only = after_outline || config.level == O2
  let inlined = if private_only {
    pass_inline_with_budget(mod, false, 12, 3200, true, 48, private_only=true)
  } else {
    pass_inline_with_budget(mod, false, 8, 600, true, 10)
  }
  if physical_equal(mod, inlined) {
    return mod
  }
  let dirty = Array::makei(mod.codes.length(), i => {
    !physical_equal(mod.codes[i], inlined.codes[i])
  })
  let cleaned = if config.enable_liveness {
    local_dse_impl(inlined, Some(dirty), private_only).0
  } else {
    inlined
  }
  let coalesced = if private_only && config.enable_coalesce {
    coalesce_locals_impl(cleaned, Some(dirty), true).0
  } else {
    cleaned
  }
  let folded = if config.enable_peephole {
    pass_peephole_dirty(coalesced, Some(dirty)).0
  } else {
    coalesced
  }
  let gc_cleaned = if !after_outline && config.enable_wasmgc {
    pass_wasmgc_opt_dirty(folded, Some(dirty)).0
  } else {
    folded
  }
  let cfg = if private_only && config.enable_simplify_cfg {
    pass_simplify_cfg_dirty(gc_cleaned, Some(dirty)).0
  } else {
    gc_cleaned
  }
  let simplified = if config.enable_locals {
    pass_local_opt_dirty(cfg, Some(dirty)).0
  } else {
    cfg
  }
  let candidate = pass_module_dce(
    if config.enable_dae {
      pass_dae(simplified)
    } else {
      simplified
    },
  )
  if encoded_module_size(candidate) >= encoded_module_size(mod) {
    return mod
  }
  validate_module(candidate) catch {
    _ => return mod
  }
  candidate
}
