///|
/// Pass 21: WasmGC Whole-Program Type Refinement, GUFA Constant Field Propagation,
/// Non-Trailing Write-Only Struct Field Pruning, and Intra-Block Non-Null Refinement.
priv enum FieldConstState {
  ConstI32(Int32)
  ConstI64(Int64)
  Varying
}

///|
fn local_val_types_for_func(
  flat_types : Array[SubType],
  type_idx : UInt32,
  fb : FuncBody,
) -> Array[ValType] {
  let out : Array[ValType] = []
  let ti = type_idx.reinterpret_as_int()
  if ti >= 0 && ti < flat_types.length() {
    match flat_types[ti].comp {
      Func(ps, _) =>
        for p in ps {
          out.push(p)
        }
      _ => ()
    }
  }
  for ld in fb.locals {
    let cnt = ld.count.reinterpret_as_int()
    for _ in 0..<cnt {
      out.push(ld.val_type)
    }
  }
  out
}

///|
fn is_known_non_null_push(
  ins : Instr,
  local_types : Array[ValType],
  non_null_locals : Set[UInt32],
) -> Bool {
  match ins {
    LocalGet(l) => {
      if non_null_locals.contains(l) {
        return true
      }
      let li = l.reinterpret_as_int()
      if li >= 0 && li < local_types.length() {
        match local_types[li] {
          Ref(_) => true
          _ => false
        }
      } else {
        false
      }
    }
    RefFunc(_) | StructNewDefault(_) => true
    _ => false
  }
}

///|
fn is_pure_single_push_non_null_with_prev(
  instrs : Array[Instr],
  idx : Int32,
  local_types : Array[ValType],
) -> Bool {
  if idx < 0 || idx >= instrs.length() {
    return false
  }
  match instrs[idx] {
    LocalGet(l) => {
      let li = l.reinterpret_as_int()
      if li >= 0 && li < local_types.length() {
        match local_types[li] {
          Ref(_) => true
          _ => false
        }
      } else {
        false
      }
    }
    RefFunc(_) | StructNewDefault(_) => true
    _ => false
  }
}

///|
fn mark_all_struct_fields_varying(
  tid : UInt32,
  arity : Int32,
  const_map : Map[UInt64, FieldConstState],
) -> Unit {
  for fi in 0..<arity {
    let key = (tid.to_uint64() << 32) | fi.reinterpret_as_uint().to_uint64()
    const_map[key] = Varying
  }
}

///|
fn record_field_i32(
  key : UInt64,
  v : Int32,
  const_map : Map[UInt64, FieldConstState],
) -> Unit {
  match const_map.get(key) {
    None => const_map[key] = ConstI32(v)
    Some(ConstI32(old)) => if old != v { const_map[key] = Varying }
    _ => const_map[key] = Varying
  }
}

///|
fn record_field_i64(
  key : UInt64,
  v : Int64,
  const_map : Map[UInt64, FieldConstState],
) -> Unit {
  match const_map.get(key) {
    None => const_map[key] = ConstI64(v)
    Some(ConstI64(old)) => if old != v { const_map[key] = Varying }
    _ => const_map[key] = Varying
  }
}

///|
fn scan_struct_const_and_purity(
  instrs : Array[Instr],
  struct_arities : Map[UInt32, Int32],
  struct_fields : Map[UInt32, Array[FieldType]],
  const_map : Map[UInt64, FieldConstState],
  impure_struct_news : Set[UInt32],
) -> Unit {
  for idx, ins in instrs {
    match ins {
      StructNew(tid) =>
        match (struct_arities.get(tid), struct_fields.get(tid)) {
          (Some(arity), Some(fs)) => {
            let mut all_pure = idx >= arity
            if all_pure {
              for fi in 0..<arity {
                if !is_pure_single_push(instrs[idx - arity + fi]) {
                  all_pure = false
                  break
                }
              }
            }
            if !all_pure {
              impure_struct_news.insert(tid)
              mark_all_struct_fields_varying(tid, arity, const_map)
            } else {
              for fi in 0..<arity {
                let key = (tid.to_uint64() << 32) |
                  fi.reinterpret_as_uint().to_uint64()
                let arg_ins = instrs[idx - arity + fi]
                match (fs[fi].storage, arg_ins) {
                  (Val(I32), I32Const(v)) => record_field_i32(key, v, const_map)
                  (I8, I32Const(v)) =>
                    record_field_i32(key, v & 0xFF, const_map)
                  (I16, I32Const(v)) =>
                    record_field_i32(key, v & 0xFFFF, const_map)
                  (Val(I64), I64Const(v)) => record_field_i64(key, v, const_map)
                  _ => const_map[key] = Varying
                }
              }
            }
          }
          _ => ()
        }
      StructNewDefault(tid) =>
        match (struct_arities.get(tid), struct_fields.get(tid)) {
          (Some(arity), Some(fs)) =>
            for fi in 0..<arity {
              let key = (tid.to_uint64() << 32) |
                fi.reinterpret_as_uint().to_uint64()
              match fs[fi].storage {
                Val(I32) | I8 | I16 => record_field_i32(key, 0, const_map)
                Val(I64) => record_field_i64(key, 0L, const_map)
                _ => const_map[key] = Varying
              }
            }
          _ => ()
        }
      Block(_, b) | Loop(_, b) | TryTable(_, _, b) =>
        scan_struct_const_and_purity(
          b, struct_arities, struct_fields, const_map, impure_struct_news,
        )
      If(_, t, e) => {
        scan_struct_const_and_purity(
          t, struct_arities, struct_fields, const_map, impure_struct_news,
        )
        scan_struct_const_and_purity(
          e, struct_arities, struct_fields, const_map, impure_struct_news,
        )
      }
      _ => ()
    }
  }
}

///|
fn sign_extend_i8(v : Int32) -> Int32 {
  let b = v & 0xFF
  if (b & 0x80) != 0 {
    b | -256
  } else {
    b
  }
}

///|
fn sign_extend_i16(v : Int32) -> Int32 {
  let w = v & 0xFFFF
  if (w & 0x8000) != 0 {
    w | -65536
  } else {
    w
  }
}

///|
fn rewrite_const_and_remap_struct_instrs(
  instrs : Array[Instr],
  local_types : Array[ValType],
  const_i32 : Map[UInt64, Int32],
  const_i64 : Map[UInt64, Int64],
  const_storage : Map[UInt64, StorageType],
  field_remap : Map[UInt32, Array[Int32]],
) -> Array[Instr] {
  let out : Array[Instr] = []
  let mut changed = false
  for ins in instrs {
    match ins {
      StructGet(tid, fid) => {
        let key = (tid.to_uint64() << 32) | fid.to_uint64()
        match (const_i32.get(key), const_i64.get(key)) {
          (Some(v), _) => {
            changed = true
            if !out.is_empty() &&
              is_pure_single_push_non_null_with_prev(
                out,
                out.length() - 1,
                local_types,
              ) {
              ignore(out.pop())
              out.push(I32Const(v))
            } else {
              out.push(RefAsNonNull)
              out.push(Drop)
              out.push(I32Const(v))
            }
          }
          (_, Some(v)) => {
            changed = true
            if !out.is_empty() &&
              is_pure_single_push_non_null_with_prev(
                out,
                out.length() - 1,
                local_types,
              ) {
              ignore(out.pop())
              out.push(I64Const(v))
            } else {
              out.push(RefAsNonNull)
              out.push(Drop)
              out.push(I64Const(v))
            }
          }
          _ =>
            match field_remap.get(tid) {
              Some(rm) => {
                let fi = fid.reinterpret_as_int()
                if fi >= 0 && fi < rm.length() && rm[fi] >= 0 {
                  let nf = rm[fi].reinterpret_as_uint()
                  if nf != fid {
                    changed = true
                  }
                  out.push(StructGet(tid, nf))
                } else {
                  out.push(ins)
                }
              }
              None => out.push(ins)
            }
        }
      }
      StructGetS(tid, fid) => {
        let key = (tid.to_uint64() << 32) | fid.to_uint64()
        match (const_i32.get(key), const_storage.get(key)) {
          (Some(v), Some(I8)) => {
            changed = true
            let sv = sign_extend_i8(v)
            if !out.is_empty() &&
              is_pure_single_push_non_null_with_prev(
                out,
                out.length() - 1,
                local_types,
              ) {
              ignore(out.pop())
              out.push(I32Const(sv))
            } else {
              out.push(RefAsNonNull)
              out.push(Drop)
              out.push(I32Const(sv))
            }
          }
          (Some(v), Some(I16)) => {
            changed = true
            let sv = sign_extend_i16(v)
            if !out.is_empty() &&
              is_pure_single_push_non_null_with_prev(
                out,
                out.length() - 1,
                local_types,
              ) {
              ignore(out.pop())
              out.push(I32Const(sv))
            } else {
              out.push(RefAsNonNull)
              out.push(Drop)
              out.push(I32Const(sv))
            }
          }
          _ =>
            match field_remap.get(tid) {
              Some(rm) => {
                let fi = fid.reinterpret_as_int()
                if fi >= 0 && fi < rm.length() && rm[fi] >= 0 {
                  let nf = rm[fi].reinterpret_as_uint()
                  if nf != fid {
                    changed = true
                  }
                  out.push(StructGetS(tid, nf))
                } else {
                  out.push(ins)
                }
              }
              None => out.push(ins)
            }
        }
      }
      StructGetU(tid, fid) => {
        let key = (tid.to_uint64() << 32) | fid.to_uint64()
        match (const_i32.get(key), const_storage.get(key)) {
          (Some(v), Some(I8)) => {
            changed = true
            let uv = v & 0xFF
            if !out.is_empty() &&
              is_pure_single_push_non_null_with_prev(
                out,
                out.length() - 1,
                local_types,
              ) {
              ignore(out.pop())
              out.push(I32Const(uv))
            } else {
              out.push(RefAsNonNull)
              out.push(Drop)
              out.push(I32Const(uv))
            }
          }
          (Some(v), Some(I16)) => {
            changed = true
            let uv = v & 0xFFFF
            if !out.is_empty() &&
              is_pure_single_push_non_null_with_prev(
                out,
                out.length() - 1,
                local_types,
              ) {
              ignore(out.pop())
              out.push(I32Const(uv))
            } else {
              out.push(RefAsNonNull)
              out.push(Drop)
              out.push(I32Const(uv))
            }
          }
          _ =>
            match field_remap.get(tid) {
              Some(rm) => {
                let fi = fid.reinterpret_as_int()
                if fi >= 0 && fi < rm.length() && rm[fi] >= 0 {
                  let nf = rm[fi].reinterpret_as_uint()
                  if nf != fid {
                    changed = true
                  }
                  out.push(StructGetU(tid, nf))
                } else {
                  out.push(ins)
                }
              }
              None => out.push(ins)
            }
        }
      }
      StructNew(tid) =>
        match field_remap.get(tid) {
          Some(rm) => {
            let old_len = rm.length()
            if out.length() >= old_len {
              changed = true
              let args : Array[Instr] = []
              for _ in 0..<old_len {
                match out.pop() {
                  Some(a) => args.push(a)
                  None => ()
                }
              }
              args.rev_in_place()
              for fi in 0..<old_len {
                if rm[fi] >= 0 {
                  out.push(args[fi])
                }
              }
              out.push(StructNew(tid))
            } else {
              out.push(ins)
            }
          }
          None => out.push(ins)
        }
      StructSet(tid, fid) =>
        match field_remap.get(tid) {
          Some(rm) => {
            let fi = fid.reinterpret_as_int()
            if fi >= 0 && fi < rm.length() {
              if rm[fi] < 0 {
                changed = true
                if !out.is_empty() && is_pure_single_push(out[out.length() - 1]) {
                  ignore(out.pop())
                } else {
                  out.push(Drop)
                }
                out.push(RefAsNonNull)
                out.push(Drop)
              } else {
                let nf = rm[fi].reinterpret_as_uint()
                if nf != fid {
                  changed = true
                }
                out.push(StructSet(tid, nf))
              }
            } else {
              out.push(ins)
            }
          }
          None => out.push(ins)
        }
      Block(bt, b) => {
        let nb = rewrite_const_and_remap_struct_instrs(
          b, local_types, const_i32, const_i64, const_storage, field_remap,
        )
        if !physical_equal(nb, b) {
          changed = true
        }
        out.push(Block(bt, nb))
      }
      Loop(bt, b) => {
        let nb = rewrite_const_and_remap_struct_instrs(
          b, local_types, const_i32, const_i64, const_storage, field_remap,
        )
        if !physical_equal(nb, b) {
          changed = true
        }
        out.push(Loop(bt, nb))
      }
      If(bt, t, e) => {
        let nt = rewrite_const_and_remap_struct_instrs(
          t, local_types, const_i32, const_i64, const_storage, field_remap,
        )
        let ne = rewrite_const_and_remap_struct_instrs(
          e, local_types, const_i32, const_i64, const_storage, field_remap,
        )
        if !physical_equal(nt, t) || !physical_equal(ne, e) {
          changed = true
        }
        out.push(If(bt, nt, ne))
      }
      TryTable(bt, cs, b) => {
        let nb = rewrite_const_and_remap_struct_instrs(
          b, local_types, const_i32, const_i64, const_storage, field_remap,
        )
        if !physical_equal(nb, b) {
          changed = true
        }
        out.push(TryTable(bt, cs, nb))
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
fn scan_written_locals(instrs : Array[Instr], written : Set[UInt32]) -> Unit {
  for ins in instrs {
    match ins {
      LocalSet(l) | LocalTee(l) => written.insert(l)
      Block(_, b) | Loop(_, b) | TryTable(_, _, b) =>
        scan_written_locals(b, written)
      If(_, t, e) => {
        scan_written_locals(t, written)
        scan_written_locals(e, written)
      }
      _ => ()
    }
  }
}

///|
fn scan_null_checked_locals(
  instrs : Array[Instr],
  checked : Set[UInt32],
) -> Unit {
  for idx, ins in instrs {
    match ins {
      RefAsNonNull | RefIsNull | BrOnNull(_) =>
        if idx > 0 {
          match instrs[idx - 1] {
            LocalGet(l) => checked.insert(l)
            _ => ()
          }
        }
      Block(_, b) | Loop(_, b) | TryTable(_, _, b) =>
        scan_null_checked_locals(b, checked)
      If(_, t, e) => {
        scan_null_checked_locals(t, checked)
        scan_null_checked_locals(e, checked)
      }
      _ => ()
    }
  }
}

///|
fn collect_escaped_funcs_instrs(
  instrs : Array[Instr],
  escaped : Set[UInt32],
) -> Unit {
  for ins in instrs {
    match ins {
      RefFunc(f) => escaped.insert(f)
      Block(_, b) | Loop(_, b) | TryTable(_, _, b) =>
        collect_escaped_funcs_instrs(b, escaped)
      If(_, t, e) => {
        collect_escaped_funcs_instrs(t, escaped)
        collect_escaped_funcs_instrs(e, escaped)
      }
      _ => ()
    }
  }
}

///|
fn collect_escaped_funcs(mod : WasmModule) -> Set[UInt32] {
  let escaped : Set[UInt32] = Set([])
  for exp in mod.exports {
    if exp.kind == Func {
      escaped.insert(exp.idx)
    }
  }
  match mod.start_func {
    Some(f) => escaped.insert(f)
    None => ()
  }
  for g in mod.globals {
    collect_escaped_funcs_instrs(g.init, escaped)
  }
  for t in mod.tables {
    match t.init_expr {
      Some(ie) => collect_escaped_funcs_instrs(ie, escaped)
      None => ()
    }
  }
  for el in mod.elements {
    for f in el.func_indices {
      escaped.insert(f)
    }
    match el.offset {
      Some(off) => collect_escaped_funcs_instrs(off, escaped)
      None => ()
    }
    for ie in el.init_exprs {
      collect_escaped_funcs_instrs(ie, escaped)
    }
  }
  for fb in mod.codes {
    collect_escaped_funcs_instrs(fb.body, escaped)
  }
  escaped
}

///|
fn check_arg_exact_non_null(
  arg : Instr,
  target_ht : HeapType,
  caller_locals : Array[ValType],
) -> Bool {
  match arg {
    LocalGet(l) => {
      let li = l.reinterpret_as_int()
      if li >= 0 && li < caller_locals.length() {
        match caller_locals[li] {
          Ref(ht) => ht == target_ht
          _ => false
        }
      } else {
        false
      }
    }
    StructNewDefault(t) => target_ht == Concrete(t)
    _ => false
  }
}

///|
fn scan_call_arg_non_null(
  instrs : Array[Instr],
  caller_locals : Array[ValType],
  imp_funcs : UInt32,
  candidate_params : Map[UInt32, Array[HeapType?]],
  candidate_arities : Map[UInt32, Int32],
  seen_calls : Set[UInt32],
) -> Unit {
  for idx, ins in instrs {
    match ins {
      Call(f) | ReturnCall(f) =>
        if f >= imp_funcs {
          match (candidate_params.get(f), candidate_arities.get(f)) {
            (Some(cands), Some(arity)) => {
              seen_calls.insert(f)
              let mut all_pure = idx >= arity
              if all_pure {
                for pi in 0..<arity {
                  let arg = instrs[idx - arity + pi]
                  let is_ok_push = is_pure_single_push(arg) ||
                    (match arg {
                      StructNewDefault(_) => true
                      _ => false
                    })
                  if !is_ok_push {
                    all_pure = false
                    break
                  }
                }
              }
              if !all_pure {
                for pi in 0..<arity {
                  cands[pi] = None
                }
              } else {
                for pi in 0..<arity {
                  match cands[pi] {
                    Some(ht) =>
                      if !check_arg_exact_non_null(
                          instrs[idx - arity + pi],
                          ht,
                          caller_locals,
                        ) {
                        cands[pi] = None
                      }
                    None => ()
                  }
                }
              }
            }
            _ => ()
          }
        }
      Block(_, b) | Loop(_, b) | TryTable(_, _, b) =>
        scan_call_arg_non_null(
          b, caller_locals, imp_funcs, candidate_params, candidate_arities, seen_calls,
        )
      If(_, t, e) => {
        scan_call_arg_non_null(
          t, caller_locals, imp_funcs, candidate_params, candidate_arities, seen_calls,
        )
        scan_call_arg_non_null(
          e, caller_locals, imp_funcs, candidate_params, candidate_arities, seen_calls,
        )
      }
      _ => ()
    }
  }
}

///|
fn refine_non_null_seq(
  instrs : Array[Instr],
  local_types : Array[ValType],
  inherited_non_null : Set[UInt32],
) -> Array[Instr] {
  let out : Array[Instr] = []
  let non_null : Set[UInt32] = Set([])
  for l in inherited_non_null {
    non_null.insert(l)
  }
  let mut changed = false
  for ins in instrs {
    match ins {
      RefAsNonNull =>
        // These instructions refine the static stack type, even when null is impossible at runtime.
        if is_pure_single_push_non_null_with_prev(
            out,
            out.length() - 1,
            local_types,
          ) {
          changed = true
        } else {
          out.push(ins)
        }
      RefIsNull =>
        if !out.is_empty() &&
          is_known_non_null_push(out[out.length() - 1], local_types, non_null) {
          changed = true
          ignore(out.pop())
          out.push(I32Const(0))
        } else {
          out.push(ins)
        }
      BrOnNull(_) =>
        // These instructions refine the static stack type, even when null is impossible at runtime.
        if is_pure_single_push_non_null_with_prev(
            out,
            out.length() - 1,
            local_types,
          ) {
          changed = true
        } else {
          out.push(ins)
        }
      LocalSet(l) => {
        let is_nn = !out.is_empty() &&
          (
            is_known_non_null_push(out[out.length() - 1], local_types, non_null) ||
            (match out[out.length() - 1] {
              RefAsNonNull
              | StructNew(_)
              | StructNewDefault(_)
              | ArrayNew(_)
              | ArrayNewDefault(_)
              | ArrayNewFixed(_, _)
              | ArrayNewData(_, _)
              | ArrayNewElem(_, _) => true
              _ => false
            })
          )
        if is_nn {
          non_null.insert(l)
        } else {
          non_null.remove(l)
        }
        out.push(ins)
      }
      LocalTee(l) => {
        let is_nn = !out.is_empty() &&
          (
            is_known_non_null_push(out[out.length() - 1], local_types, non_null) ||
            (match out[out.length() - 1] {
              RefAsNonNull
              | StructNew(_)
              | StructNewDefault(_)
              | ArrayNew(_)
              | ArrayNewDefault(_)
              | ArrayNewFixed(_, _)
              | ArrayNewData(_, _)
              | ArrayNewElem(_, _) => true
              _ => false
            })
          )
        if is_nn {
          non_null.insert(l)
        } else {
          non_null.remove(l)
        }
        out.push(ins)
      }
      StructGet(_, _) | StructGetS(_, _) | StructGetU(_, _) | ArrayLen => {
        // After a trapping deref on LocalGet(l), l is guaranteed non-null for the rest of the block
        if !out.is_empty() {
          match out[out.length() - 1] {
            LocalGet(l) => non_null.insert(l)
            _ => ()
          }
        }
        out.push(ins)
      }
      Block(bt, b) => {
        let nb = refine_non_null_seq(b, local_types, non_null)
        if !physical_equal(nb, b) {
          changed = true
        }
        out.push(Block(bt, nb))
        non_null.clear()
      }
      Loop(bt, b) => {
        // Do not inherit block-local non-null into loop header since back-edge may modify locals
        let empty : Set[UInt32] = Set([])
        let nb = refine_non_null_seq(b, local_types, empty)
        if !physical_equal(nb, b) {
          changed = true
        }
        out.push(Loop(bt, nb))
        non_null.clear()
      }
      If(bt, t, e) => {
        let nt = refine_non_null_seq(t, local_types, non_null)
        let ne = refine_non_null_seq(e, local_types, non_null)
        if !physical_equal(nt, t) || !physical_equal(ne, e) {
          changed = true
        }
        out.push(If(bt, nt, ne))
        non_null.clear()
      }
      TryTable(bt, cs, b) => {
        let nb = refine_non_null_seq(b, local_types, non_null)
        if !physical_equal(nb, b) {
          changed = true
        }
        out.push(TryTable(bt, cs, nb))
        non_null.clear()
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
/// Pass 21: WasmGC whole-program type refinement, GUFA constant struct field propagation,
/// non-trailing write-only struct field pruning, and intra-block non-null elimination.
pub fn pass_wasmgc_type_refine(mod : WasmModule) -> WasmModule {
  if mod.type_groups.is_empty() || mod.codes.is_empty() {
    return mod
  }
  let mut cur = mod
  let mut any_changed = false

  // --- Phase 1: GUFA Constant Field Propagation + Non-Trailing Write-Only Field Pruning ---
  let flat_types = cur.flat_types()
  let escaped_types = collect_escaped_types(cur, flat_types)
  let struct_arities : Map[UInt32, Int32] = Map([])
  let struct_fields : Map[UInt32, Array[FieldType]] = Map([])
  for i, st in flat_types {
    let tid = i.reinterpret_as_uint()
    if !escaped_types.contains(tid) {
      match st.comp {
        Struct(fs) if !fs.is_empty() => {
          struct_arities[tid] = fs.length()
          struct_fields[tid] = fs
        }
        _ => ()
      }
    }
  }

  if !struct_arities.is_empty() {
    let read_fields : Set[UInt64] = Set([])
    let written_fields : Set[UInt64] = Set([])
    let init_struct_news : Set[UInt32] = Set([])
    let const_map : Map[UInt64, FieldConstState] = Map([])
    let impure_struct_news : Set[UInt32] = Set([])

    for g in cur.globals {
      scan_struct_field_usage_instrs(
        g.init,
        read_fields,
        written_fields,
        init_struct_news,
        true,
      )
      scan_struct_const_and_purity(
        g.init,
        struct_arities,
        struct_fields,
        const_map,
        impure_struct_news,
      )
    }
    for t in cur.tables {
      match t.init_expr {
        Some(ie) => {
          scan_struct_field_usage_instrs(
            ie, read_fields, written_fields, init_struct_news, true,
          )
          scan_struct_const_and_purity(
            ie, struct_arities, struct_fields, const_map, impure_struct_news,
          )
        }
        None => ()
      }
    }
    for el in cur.elements {
      match el.offset {
        Some(off) =>
          scan_struct_field_usage_instrs(
            off, read_fields, written_fields, init_struct_news, true,
          )
        None => ()
      }
      for ie in el.init_exprs {
        scan_struct_field_usage_instrs(
          ie, read_fields, written_fields, init_struct_news, true,
        )
        scan_struct_const_and_purity(
          ie, struct_arities, struct_fields, const_map, impure_struct_news,
        )
      }
    }
    for ds in cur.datas {
      match ds.offset {
        Some(off) =>
          scan_struct_field_usage_instrs(
            off, read_fields, written_fields, init_struct_news, true,
          )
        None => ()
      }
    }
    for fb in cur.codes {
      scan_struct_field_usage_instrs(
        fb.body,
        read_fields,
        written_fields,
        init_struct_news,
        false,
      )
      scan_struct_const_and_purity(
        fb.body,
        struct_arities,
        struct_fields,
        const_map,
        impure_struct_news,
      )
    }

    let const_i32 : Map[UInt64, Int32] = Map([])
    let const_i64 : Map[UInt64, Int64] = Map([])
    let const_storage : Map[UInt64, StorageType] = Map([])
    for tid, fs in struct_fields {
      for fi, f in fs {
        let key = (tid.to_uint64() << 32) | fi.reinterpret_as_uint().to_uint64()
        if !f.mutable &&
          !written_fields.contains(key) &&
          read_fields.contains(key) {
          match const_map.get(key) {
            Some(ConstI32(v)) => {
              const_i32[key] = v
              const_storage[key] = f.storage
            }
            Some(ConstI64(v)) => {
              const_i64[key] = v
              const_storage[key] = f.storage
            }
            _ => ()
          }
        }
      }
    }

    // Non-trailing write-only struct field pruning (only when all StructNew are pure single-push)
    let field_remap : Map[UInt32, Array[Int32]] = Map([])
    let new_groups : Array[RecGroup] = []
    let mut tid = 0U
    let mut types_changed = false
    for grp in cur.type_groups {
      let new_subs : Array[SubType] = []
      for st in grp.subtypes {
        let cur_tid = tid
        tid += 1U
        match st.comp {
          Struct(fs) if !escaped_types.contains(cur_tid) &&
            !init_struct_news.contains(cur_tid) &&
            !impure_struct_news.contains(cur_tid) &&
            fs.length() >= 2 => {
            let rm : Array[Int32] = []
            let new_fs : Array[FieldType] = []
            let mut next_fi = 0
            let mut dropped = 0
            for fi, f in fs {
              let key = (cur_tid.to_uint64() << 32) |
                fi.reinterpret_as_uint().to_uint64()
              if read_fields.contains(key) &&
                !const_i32.contains(key) &&
                !const_i64.contains(key) {
                rm.push(next_fi)
                new_fs.push(f)
                next_fi += 1
              } else {
                rm.push(-1)
                dropped += 1
              }
            }
            if dropped > 0 {
              field_remap[cur_tid] = rm
              types_changed = true
              new_subs.push({ ..st, comp: Struct(new_fs), })
            } else {
              new_subs.push(st)
            }
          }
          _ => new_subs.push(st)
        }
      }
      new_groups.push({ ..grp, subtypes: new_subs, })
    }

    if types_changed &&
      !preserves_rec_group_identity(cur.type_groups, new_groups) {
      types_changed = false
      field_remap.clear()
    }
    if types_changed || !const_i32.is_empty() || !const_i64.is_empty() {
      let new_codes : Array[FuncBody] = []
      let mut code_changed = false
      for i, fb in cur.codes {
        let ltypes = local_val_types_for_func(flat_types, cur.func_types[i], fb)
        let nb = rewrite_const_and_remap_struct_instrs(
          fb.body,
          ltypes,
          const_i32,
          const_i64,
          const_storage,
          field_remap,
        )
        if !physical_equal(nb, fb.body) {
          code_changed = true
          new_codes.push({ locals: fb.locals, body: nb, })
        } else {
          new_codes.push(fb)
        }
      }
      if types_changed || code_changed {
        any_changed = true
        cur = {
          ..cur,
          type_groups: if types_changed {
            new_groups
          } else {
            cur.type_groups
          },
          codes: if code_changed {
            new_codes
          } else {
            cur.codes
          },
        }
      }
    }
  }

  // --- Phase 2: Internal Function Non-Null Parameter Refining ---
  let flat_types2 = cur.flat_types()
  let imp_funcs = cur.imported_func_count()
  let escaped_funcs = collect_escaped_funcs(cur)
  let candidate_params : Map[UInt32, Array[HeapType?]] = Map([])
  let candidate_arities : Map[UInt32, Int32] = Map([])

  for i in 0..<cur.codes.length() {
    let fidx = imp_funcs + i.reinterpret_as_uint()
    if escaped_funcs.contains(fidx) {
      continue
    }
    let tidx = cur.func_types[i].reinterpret_as_int()
    if tidx >= 0 && tidx < flat_types2.length() {
      match flat_types2[tidx].comp {
        Func(ps, _) if ps.iter().any(p => p is RefNull(_)) => {
          let written : Set[UInt32] = Set([])
          scan_written_locals(cur.codes[i].body, written)
          let null_checked : Set[UInt32] = Set([])
          scan_null_checked_locals(cur.codes[i].body, null_checked)
          let cands : Array[HeapType?] = []
          let mut has_cand = false
          for pi, p in ps {
            let p_idx = pi.reinterpret_as_uint()
            match p {
              RefNull(ht) if !written.contains(p_idx) &&
                null_checked.contains(p_idx) => {
                cands.push(Some(ht))
                has_cand = true
              }
              _ => cands.push(None)
            }
          }
          if has_cand {
            candidate_params[fidx] = cands
            candidate_arities[fidx] = ps.length()
          }
        }
        _ => ()
      }
    }
  }

  if !candidate_params.is_empty() {
    let seen_calls : Set[UInt32] = Set([])
    for i, fb in cur.codes {
      let ltypes = local_val_types_for_func(flat_types2, cur.func_types[i], fb)
      scan_call_arg_non_null(
        fb.body,
        ltypes,
        imp_funcs,
        candidate_params,
        candidate_arities,
        seen_calls,
      )
    }

    let new_groups = cur.type_groups.copy()
    let new_func_types = cur.func_types.copy()
    let mut next_tid = flat_types2.length().reinterpret_as_uint()
    let mut sig_refined = false

    for i in 0..<cur.codes.length() {
      let fidx = imp_funcs + i.reinterpret_as_uint()
      if !seen_calls.contains(fidx) {
        continue
      }
      match candidate_params.get(fidx) {
        Some(cands) => {
          let mut any_param = false
          for c in cands {
            if c is Some(_) {
              any_param = true
              break
            }
          }
          if !any_param {
            continue
          }
          let tidx = cur.func_types[i].reinterpret_as_int()
          match flat_types2[tidx].comp {
            Func(ps, rs) => {
              let new_ps : Array[ValType] = []
              for pi, p in ps {
                match cands[pi] {
                  Some(ht) => new_ps.push(Ref(ht))
                  None => new_ps.push(p)
                }
              }
              new_groups.push({
                explicit_rec: false,
                subtypes: [
                  {
                    is_final: true,
                    explicit_sub: false,
                    supers: [],
                    comp: Func(new_ps, rs),
                  },
                ],
              })
              new_func_types[i] = next_tid
              next_tid += 1U
              sig_refined = true
            }
            _ => ()
          }
        }
        None => ()
      }
    }

    if sig_refined {
      any_changed = true
      cur = { ..cur, type_groups: new_groups, func_types: new_func_types, }
    }
  }

  // --- Phase 3: Intra-Block Non-Null Propagation (`RefAsNonNull` / `RefIsNull` / `BrOnNull` elimination) ---
  let flat_types3 = cur.flat_types()
  let mut nn_changed = false
  let nn_codes : Array[FuncBody] = []
  for i, fb in cur.codes {
    if !has_ref_optimization_target(fb.body) {
      nn_codes.push(fb)
      continue
    }
    let ltypes = local_val_types_for_func(flat_types3, cur.func_types[i], fb)
    let empty : Set[UInt32] = Set([])
    let nb = refine_non_null_seq(fb.body, ltypes, empty)
    if !physical_equal(nb, fb.body) {
      nn_changed = true
      nn_codes.push({ locals: fb.locals, body: nb, })
    } else {
      nn_codes.push(fb)
    }
  }
  if nn_changed {
    any_changed = true
    cur = { ..cur, codes: nn_codes, }
  }

  if !any_changed {
    mod
  } else {
    cur
  }
}
