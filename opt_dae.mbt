///|
priv struct ArgumentSites {
  mut constant : Instr?
  mut varying : Bool
  mut sliced : Bool
  mut saved : Int32
}

///|
priv struct SignatureSites {
  params : Array[ValType]
  results : Array[ValType]
  args : Array[ArgumentSites]
  callers : Array[Int32]
  mut calls : Int32
  mut all_results_dropped : Bool
  mut tail_called : Bool
}

///|
priv struct SignatureEdit {
  args_removed : Array[Bool]
  constants : Map[UInt32, Instr]
  local_map : Array[UInt32]
  results_removed : Int32
  result_wrapper : BlockType?
}

///|
fn is_safe_arg_const(ins : Instr) -> Bool {
  match ins {
    I32Const(_) | I64Const(_) | F32Const(_) | F64Const(_) => true
    _ => false
  }
}

///|
fn scan_signature_sites(
  seq : Array[Instr],
  caller : Int32,
  sites : Map[UInt32, SignatureSites],
  mod : WasmModule,
  types : Array[SubType],
) -> Unit {
  for i, ins in seq {
    match ins {
      Call(f) => {
        guard sites.get(f) is Some(site) else { continue }
        site.calls += 1
        if site.callers.last() != Some(caller) {
          site.callers.push(caller)
        }
        if site.all_results_dropped {
          for j in 1..<=site.results.length() {
            if i + j >= seq.length() || seq[i + j] != Drop {
              site.all_results_dropped = false
              break
            }
          }
        }
        let mut end = i
        for k = site.args.length() - 1; k >= 0; k = k - 1 {
          let arg = site.args[k]
          let start = if end > 0 {
            stack_value_start(seq, end, mod, types)
          } else {
            -1
          }
          let atom = start >= 0 && start + 1 == end
          if atom && is_pure_single_push(seq[start]) {
            arg.saved += instr_encoded_size(seq[start])
          } else {
            arg.saved -= 1
          }
          if start < 0 {
            arg.sliced = false
          }
          if !arg.varying {
            if atom && is_safe_arg_const(seq[start]) {
              match arg.constant {
                None => arg.constant = Some(seq[start])
                Some(prev) => if prev != seq[start] { arg.varying = true }
              }
            } else {
              arg.varying = true
            }
          }
          end = start
        }
      }
      ReturnCall(f) => if sites.get(f) is Some(site) { site.tail_called = true }
      Block(_, b) | Loop(_, b) | TryTable(_, _, b) =>
        scan_signature_sites(b, caller, sites, mod, types)
      If(_, t, e) => {
        scan_signature_sites(t, caller, sites, mod, types)
        scan_signature_sites(e, caller, sites, mod, types)
      }
      _ => ()
    }
  }
}

///|
fn find_or_add_func_type(
  type_groups : Array[RecGroup],
  params : Array[ValType],
  results : Array[ValType],
) -> UInt32 {
  let mut tid = 0U
  for g in type_groups {
    if !g.explicit_rec && g.subtypes.length() == 1 {
      let st = g.subtypes[0]
      if st.is_final && !st.explicit_sub && st.supers.is_empty() {
        if st.comp == Func(params, results) {
          return tid
        }
      }
    }
    tid += g.subtypes.length().reinterpret_as_uint()
  }
  type_groups.push({
    explicit_rec: false,
    subtypes: [
      {
        is_final: true,
        explicit_sub: false,
        supers: [],
        comp: Func(params, results),
      },
    ],
  })
  tid
}

///|
fn discard_function_results(
  seq : Array[Instr],
  count : Int32,
  wrapper : BlockType?,
) -> Array[Instr] {
  let out = match wrapper {
    Some(bt) => [Block(bt, rewrite_inlined_body(seq, Map([]), 0U))]
    None => seq.copy()
  }
  for _ in 0..<count {
    match out.last() {
      Some(last) if is_unconditional_terminator(last) => break
      Some(last) if is_pure_single_push(last) => ignore(out.pop())
      _ => out.push(Drop)
    }
  }
  out
}

///|
fn rewrite_signature_seq(
  seq : Array[Instr],
  own : SignatureEdit?,
  edits : Map[UInt32, SignatureEdit],
  mod : WasmModule,
  types : Array[SubType],
) -> Array[Instr] {
  // Edits refer to the original sequence so nested producers keep their own
  // argument edits while an enclosing invocation discards their result.
  let erase : Set[Int32] = Set([])
  let drop_after : Map[Int32, Int32] = Map([])
  let drop_before : Map[Int32, Int32] = Map([])
  for i, ins in seq {
    guard ins is Call(f) && edits.get(f) is Some(edit) else { continue }
    for j in 1..<=edit.results_removed {
      erase.insert(i + j)
    }
    let mut end = i
    for k = edit.args_removed.length() - 1; k >= 0; k = k - 1 {
      let start = if end > 0 {
        stack_value_start(seq, end, mod, types)
      } else {
        -1
      }
      if edit.args_removed[k] {
        if start >= 0 {
          if start + 1 == end && is_pure_single_push(seq[start]) {
            erase.insert(start)
          } else {
            drop_after[end - 1] = drop_after.get(end - 1).unwrap_or(0) + 1
          }
        } else {
          drop_before[i] = drop_before.get(i).unwrap_or(0) + 1
        }
      }
      end = start
    }
  }
  let out : Array[Instr] = []
  let mut changed = !erase.is_empty() ||
    !drop_after.is_empty() ||
    !drop_before.is_empty()
  fn local_index(l : UInt32) -> UInt32 {
    match own {
      Some(edit) => edit.local_map[l.reinterpret_as_int()]
      None => l
    }
  }
  fn nested(b : Array[Instr]) -> Array[Instr] {
    let next = rewrite_signature_seq(b, own, edits, mod, types)
    if !physical_equal(next, b) {
      changed = true
    }
    next
  }
  for i, ins in seq {
    if erase.contains(i) {
      continue
    }
    for _ in 0..<drop_before.get(i).unwrap_or(0) {
      out.push(Drop)
    }
    let next = match ins {
      LocalGet(l) =>
        match own {
          Some(edit) =>
            edit.constants.get(l).unwrap_or(LocalGet(local_index(l)))
          None => ins
        }
      LocalSet(l) => LocalSet(local_index(l))
      LocalTee(l) => LocalTee(local_index(l))
      Block(bt, b) => Block(bt, nested(b))
      Loop(bt, b) => Loop(bt, nested(b))
      If(bt, t, e) => If(bt, nested(t), nested(e))
      TryTable(bt, cs, b) => TryTable(bt, cs, nested(b))
      _ => ins
    }
    if !changed {
      match ins {
        LocalGet(_) | LocalSet(_) | LocalTee(_) => changed = next != ins
        _ => ()
      }
    }
    out.push(next)
    for _ in 0..<drop_after.get(i).unwrap_or(0) {
      out.push(Drop)
    }
  }
  if changed {
    out
  } else {
    seq
  }
}

///|
/// Prune direct-only signatures. Preserve every potentially trapping or
/// effectful argument expression and its order relative to other arguments.
pub fn pass_dae(mod : WasmModule) -> WasmModule {
  if mod.codes.length() < 2 {
    return mod
  }
  let imported = mod.imported_func_count()
  let types = mod.flat_types()
  let retained = collect_escaped_funcs(mod)
  let sites : Map[UInt32, SignatureSites] = Map([])
  for i, tid in mod.func_types {
    let f = imported + i.reinterpret_as_uint()
    if retained.contains(f) {
      continue
    }
    match types.get(tid.reinterpret_as_int()) {
      Some({ comp: Func(params, results), .. }) if !params.is_empty() ||
        !results.is_empty() =>
        sites[f] = {
          params,
          results,
          args: Array::makei(params.length(), _ => {
            constant: None,
            varying: false,
            sliced: true,
            saved: 0,
          }),
          callers: [],
          calls: 0,
          all_results_dropped: !results.is_empty(),
          tail_called: false,
        }
      _ => ()
    }
  }
  if sites.is_empty() {
    return mod
  }
  for i, fb in mod.codes {
    scan_signature_sites(fb.body, i, sites, mod, types)
  }
  let groups = mod.type_groups.copy()
  let signatures = mod.func_types.copy()
  let edits : Map[UInt32, SignatureEdit] = Map([])
  let dirty = Array::make(mod.codes.length(), false)
  for i, fb in mod.codes {
    let f = imported + i.reinterpret_as_uint()
    guard sites.get(f) is Some(site) && site.calls > 0 && !site.tail_called else {
      continue
    }
    let constants : Map[UInt32, Instr] = Map([])
    let removed = Array::make(site.params.length(), false)
    let mut count = 0
    if !site.params.is_empty() {
      // Only parameter slots can participate in signature edits.
      let reads = FixedArray::make(site.params.length(), 0)
      let writes = FixedArray::make(site.params.length(), 0)
      count_local_rw_v2(fb.body, reads, writes)
      let mut kept_suffix = false
      for k = site.params.length() - 1; k >= 0; k = k - 1 {
        let l = k.reinterpret_as_uint()
        let arg = site.args[k]
        let used = reads[k]
        let mut trim = false
        if writes[k] == 0 && (arg.sliced || !kept_suffix) && arg.saved > 0 {
          if used == 0 {
            trim = true
          } else if !arg.varying && arg.constant is Some(c) {
            let extra = used *
              (instr_encoded_size(c) - instr_encoded_size(LocalGet(l)))
            if arg.saved >= extra {
              constants[l] = c
              trim = true
            }
          }
        }
        removed[k] = trim
        if trim {
          count += 1
        } else {
          kept_suffix = true
        }
      }
    }
    let mut nresults = 0
    let mut wrapper : BlockType? = None
    if site.all_results_dropped && !has_tail_call(fb.body) {
      let needs_wrapper = body_has_return(fb.body) ||
        instrs_branch_to_depth(fb.body, 0U)
      if !needs_wrapper || (site.calls - 1) * site.results.length() >= 8 {
        nresults = site.results.length()
        if needs_wrapper {
          wrapper = Some(
            if nresults == 1 {
              Val(site.results[0])
            } else {
              TypeIdx(find_or_add_func_type(groups, [], site.results))
            },
          )
        }
      }
    }
    if count == 0 && nresults == 0 {
      continue
    }
    let params : Array[ValType] = []
    let mut next = 0U
    let locals = Array::makei(
      site.params.length() + expand_local_types(fb.locals).length(),
      k => {
        let l = next
        if k >= removed.length() || !removed[k] {
          next += 1U
          if k < removed.length() {
            params.push(site.params[k])
          }
        }
        l
      },
    )
    signatures[i] = find_or_add_func_type(
      groups,
      params,
      if nresults == 0 {
        site.results
      } else {
        []
      },
    )
    edits[f] = {
      args_removed: if count == 0 {
        []
      } else {
        removed
      },
      constants,
      local_map: locals,
      results_removed: nresults,
      result_wrapper: wrapper,
    }
    dirty[i] = true
    for caller in site.callers {
      dirty[caller] = true
    }
  }
  if edits.is_empty() {
    return mod
  }
  let codes = mod.codes.mapi((i, fb) => {
    if !dirty[i] {
      return fb
    }
    let own = edits.get(imported + i.reinterpret_as_uint())
    let body = rewrite_signature_seq(fb.body, own, edits, mod, types)
    match own {
      Some(edit) if edit.results_removed > 0 =>
        {
          ..fb,
          body: discard_function_results(
            body,
            edit.results_removed,
            edit.result_wrapper,
          ),
        }
      _ => if physical_equal(body, fb.body) { fb } else { { ..fb, body, } }
    }
  })
  { ..mod, type_groups: groups, func_types: signatures, codes, }
}
