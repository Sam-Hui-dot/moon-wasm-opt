///|
/// Pass 19: Intra-block expression-level Local CSE / Store-to-Load Forwarding
/// Replaces repeated pure 2- and 3-instruction expressions (such as pointer offset
/// calculations, immutable struct field loads, or repeated memory loads without
/// intervening stores) with a single `local.get` when an existing local already holds
/// the exact value — allocating zero new locals and strictly reducing code size.
priv struct AvailExpr {
  local_idx : UInt32
  dep_local1 : Int32
  dep_local2 : Int32
  reads_mem : Bool
  reads_mut_global : Bool
  reads_mut_heap : Bool
}

///|
#derive(Eq, Hash)
priv enum CseAtom {
  Local(UInt32)
  Global(UInt32)
  Const32(Int32)
  Const64(Int64)
}

///|
#derive(Eq, Hash)
priv enum CseExprKey {
  Unary(Byte, CseAtom)
  Binary(Byte, CseAtom, CseAtom)
  Load(Byte, UInt32, UInt64, CseAtom)
  Field(Byte, UInt32, UInt32, CseAtom)
  GcUnary(Byte, CseAtom)
  Constant(CseAtom)
}

///|
fn is_pure_cse_binop(op : Byte) -> Bool {
  let b = op.to_int()
  // Pure non-trapping i32/i64/f32/f64 binops & comparisons
  ((b >= 0x46 && b <= 0x66) && b != 0x50) ||
  b == 0x6A ||
  b == 0x6B ||
  b == 0x6C ||
  (b >= 0x71 && b <= 0x78) ||
  b == 0x7C ||
  b == 0x7D ||
  b == 0x7E ||
  (b >= 0x83 && b <= 0x8A)
}

///|
fn is_pure_cse_unop(op : Byte) -> Bool {
  let b = op.to_int()
  b == 0x45 ||
  b == 0x50 ||
  b == 0x67 ||
  b == 0x68 ||
  b == 0x69 ||
  b == 0x79 ||
  b == 0x7A ||
  b == 0x7B ||
  b == 0xA7 ||
  b == 0xAC ||
  b == 0xAD ||
  b == 0xC0 ||
  b == 0xC1 ||
  b == 0xC2 ||
  b == 0xC3 ||
  b == 0xC4
}

///|
fn is_mem_load_op(op : Byte) -> Bool {
  let b = op.to_int()
  b >= 0x28 && b <= 0x35
}

///|
fn is_mem_store_op(op : Byte) -> Bool {
  let b = op.to_int()
  b >= 0x36 && b <= 0x3E
}

///|
fn cse_atom_key(
  ins : Instr,
  mut_globals : Set[UInt32],
) -> (CseAtom, Int32, Bool)? {
  match ins {
    LocalGet(l) => Some((Local(l), l.reinterpret_as_int(), false))
    I32Const(v) => Some((Const32(v), -1, false))
    I64Const(v) => Some((Const64(v), -1, false))
    GlobalGet(g) => Some((Global(g), -1, mut_globals.contains(g)))
    _ => None
  }
}

///|
fn cse_struct_field_mutable(
  flat_types : Array[SubType],
  tid : UInt32,
  fid : UInt32,
) -> Bool {
  let ti = tid.reinterpret_as_int()
  let fi = fid.reinterpret_as_int()
  if ti >= 0 && ti < flat_types.length() {
    match flat_types[ti].comp {
      Struct(fs) if fi >= 0 && fi < fs.length() => fs[fi].mutable
      _ => true
    }
  } else {
    true
  }
}

///|
fn match_cse_expr2(
  a : Instr,
  b : Instr,
  mut_globals : Set[UInt32],
  flat_types : Array[SubType],
) -> (CseExprKey, Int32, Bool, Bool, Bool)? {
  guard b
    is (NumOp(_)
    | MemOp(_, _)
    | StructGet(_, _)
    | StructGetS(_, _)
    | StructGetU(_, _)
    | ArrayLen
    | I31GetS
    | I31GetU) else {
    return None
  }
  match cse_atom_key(a, mut_globals) {
    Some((ak, dl, rmg)) =>
      match b {
        NumOp(op) if is_pure_cse_unop(op) =>
          Some((Unary(op, ak), dl, false, rmg, false))
        MemOp(op, ma) if is_mem_load_op(op) =>
          Some((Load(op, ma.mem_idx, ma.offset, ak), dl, true, rmg, false))
        StructGet(tid, fid) =>
          Some(
            (
              Field(b'\x02', tid, fid, ak),
              dl,
              false,
              rmg,
              cse_struct_field_mutable(flat_types, tid, fid),
            ),
          )
        StructGetS(tid, fid) =>
          Some(
            (
              Field(b'\x03', tid, fid, ak),
              dl,
              false,
              rmg,
              cse_struct_field_mutable(flat_types, tid, fid),
            ),
          )
        StructGetU(tid, fid) =>
          Some(
            (
              Field(b'\x04', tid, fid, ak),
              dl,
              false,
              rmg,
              cse_struct_field_mutable(flat_types, tid, fid),
            ),
          )
        ArrayLen => Some((GcUnary(b'\x0F', ak), dl, false, rmg, false))
        I31GetS => Some((GcUnary(b'\x1D', ak), dl, false, rmg, false))
        I31GetU => Some((GcUnary(b'\x1E', ak), dl, false, rmg, false))
        _ => None
      }
    None => None
  }
}

///|
fn match_cse_expr3(
  a : Instr,
  b : Instr,
  c : Instr,
  mut_globals : Set[UInt32],
) -> (CseExprKey, Int32, Int32, Bool)? {
  guard c is NumOp(op) && is_pure_cse_binop(op) else { return None }
  match (cse_atom_key(a, mut_globals), cse_atom_key(b, mut_globals)) {
    (Some((ak, dl1, rmg1)), Some((bk, dl2, rmg2))) =>
      Some((Binary(op, ak, bk), dl1, dl2, rmg1 || rmg2))
    _ => None
  }
}

///|
fn invalidate_cse_local(
  avail : Map[CseExprKey, AvailExpr],
  loc : UInt32,
) -> Unit {
  if avail.is_empty() {
    return
  }
  let li = loc.reinterpret_as_int()
  let dead : Array[CseExprKey] = []
  for k, v in avail {
    if v.local_idx == loc || v.dep_local1 == li || v.dep_local2 == li {
      dead.push(k)
    }
  }
  for k in dead {
    avail.remove(k)
  }
}

///|
fn invalidate_cse_effects(
  avail : Map[CseExprKey, AvailExpr],
  kill_mem : Bool,
  kill_mut_global : Bool,
  kill_mut_heap : Bool,
) -> Unit {
  if !kill_mem && !kill_mut_global && !kill_mut_heap {
    return
  }
  let dead : Array[CseExprKey] = []
  for k, v in avail {
    if (kill_mem && v.reads_mem) ||
      (kill_mut_global && v.reads_mut_global) ||
      (kill_mut_heap && v.reads_mut_heap) {
      dead.push(k)
    }
  }
  for k in dead {
    avail.remove(k)
  }
}

///|
fn cse_struct_field_valtype(
  flat_types : Array[SubType],
  tid : UInt32,
  fid : UInt32,
) -> ValType? {
  let ti = tid.reinterpret_as_int()
  let fi = fid.reinterpret_as_int()
  if ti >= 0 && ti < flat_types.length() {
    match flat_types[ti].comp {
      Struct(fs) if fi >= 0 && fi < fs.length() =>
        match fs[fi].storage {
          Val(vt) => Some(vt)
          _ => None
        }
      _ => None
    }
  } else {
    None
  }
}

///|
fn collect_cse_region_effects(
  instrs : Array[Instr],
  write_log : Array[UInt32],
  gens : FixedArray[Int32],
) -> Unit {
  for ins in instrs {
    match ins {
      LocalSet(l) | LocalTee(l) => write_log.push(l)
      GlobalSet(_) => gens[1] += 1
      MemOp(op, _) if is_mem_store_op(op) => gens[0] += 1
      MemoryGrow(_) | MemoryCopy(_, _) | MemoryFill(_) | MemoryInit(_, _) =>
        gens[0] += 1
      StructSet(_, _)
      | ArraySet(_)
      | ArrayFill(_)
      | ArrayCopy(_, _)
      | ArrayInitData(_, _)
      | ArrayInitElem(_, _) => gens[2] += 1
      Call(_)
      | CallIndirect(_, _)
      | CallRef(_)
      | ReturnCall(_)
      | ReturnCallIndirect(_, _)
      | ReturnCallRef(_)
      | Throw(_)
      | ThrowRef => {
        gens[0] += 1
        gens[1] += 1
        gens[2] += 1
      }
      Block(_, b) | Loop(_, b) | TryTable(_, _, b) =>
        collect_cse_region_effects(b, write_log, gens)
      If(_, t, e) => {
        collect_cse_region_effects(t, write_log, gens)
        collect_cse_region_effects(e, write_log, gens)
      }
      _ => ()
    }
  }
}

///|
fn invalidate_cse_span(
  avail : Map[CseExprKey, AvailExpr],
  write_log : Array[UInt32],
  mark : Int32,
  kill_mem : Bool,
  kill_mut_global : Bool,
  kill_mut_heap : Bool,
) -> Unit {
  if avail.is_empty() {
    return
  }
  if kill_mem || kill_mut_global || kill_mut_heap {
    invalidate_cse_effects(avail, kill_mem, kill_mut_global, kill_mut_heap)
  }
  if avail.is_empty() || mark >= write_log.length() {
    return
  }
  for k in mark..<write_log.length() {
    invalidate_cse_local(avail, write_log[k])
    if avail.is_empty() {
      return
    }
  }
}

///|
fn local_cse_seq(
  instrs : Array[Instr],
  mut_globals : Set[UInt32],
  flat_types : Array[SubType],
  local_types : Array[ValType],
  avail~ : Map[CseExprKey, AvailExpr] = Map([]),
  write_log~ : Array[UInt32] = [],
  gens~ : FixedArray[Int32] = FixedArray::make(3, 0),
) -> Array[Instr] {
  let out : Array[Instr] = Array(capacity=instrs.length())
  let mut changed = false

  fn child_avail() -> Map[CseExprKey, AvailExpr] {
    if !avail.is_empty() && avail.length() <= 32 {
      avail.copy()
    } else {
      Map([])
    }
  }

  for raw_ins in instrs {
    match raw_ins {
      Block(bt, b) => {
        let mark = write_log.length()
        let g0 = gens[0]
        let g1 = gens[1]
        let g2 = gens[2]
        let nb = local_cse_seq(
          b,
          mut_globals,
          flat_types,
          local_types,
          avail=child_avail(),
          write_log~,
          gens~,
        )
        if !physical_equal(nb, b) {
          changed = true
        }
        out.push(Block(bt, nb))
        invalidate_cse_span(
          avail,
          write_log,
          mark,
          gens[0] != g0,
          gens[1] != g1,
          gens[2] != g2,
        )
      }
      Loop(bt, b) =>
        if !avail.is_empty() {
          let mark = write_log.length()
          let g0 = gens[0]
          let g1 = gens[1]
          let g2 = gens[2]
          collect_cse_region_effects(b, write_log, gens)
          invalidate_cse_span(
            avail,
            write_log,
            mark,
            gens[0] != g0,
            gens[1] != g1,
            gens[2] != g2,
          )
          let nb = local_cse_seq(
            b,
            mut_globals,
            flat_types,
            local_types,
            avail=child_avail(),
            write_log~,
            gens~,
          )
          if !physical_equal(nb, b) {
            changed = true
          }
          out.push(Loop(bt, nb))
        } else {
          let nb = local_cse_seq(
            b,
            mut_globals,
            flat_types,
            local_types,
            write_log~,
            gens~,
          )
          if !physical_equal(nb, b) {
            changed = true
          }
          out.push(Loop(bt, nb))
        }
      If(bt, t, e) => {
        let mark = write_log.length()
        let g0 = gens[0]
        let g1 = gens[1]
        let g2 = gens[2]
        let nt = local_cse_seq(
          t,
          mut_globals,
          flat_types,
          local_types,
          avail=child_avail(),
          write_log~,
          gens~,
        )
        let ne = local_cse_seq(
          e,
          mut_globals,
          flat_types,
          local_types,
          avail=child_avail(),
          write_log~,
          gens~,
        )
        if !physical_equal(nt, t) || !physical_equal(ne, e) {
          changed = true
        }
        out.push(If(bt, nt, ne))
        invalidate_cse_span(
          avail,
          write_log,
          mark,
          gens[0] != g0,
          gens[1] != g1,
          gens[2] != g2,
        )
      }
      TryTable(bt, cs, b) => {
        let nb = local_cse_seq(
          b,
          mut_globals,
          flat_types,
          local_types,
          write_log~,
          gens~,
        )
        if !physical_equal(nb, b) {
          changed = true
        }
        out.push(TryTable(bt, cs, nb))
        avail.clear()
        gens[0] += 1
        gens[1] += 1
        gens[2] += 1
      }
      LocalSet(dst) | LocalTee(dst) => {
        write_log.push(dst)
        // Before invalidating `dst`, check if the preceding 3 or 2 instructions form a cacheable pure expression
        let n = out.length()
        let mut recorded : (CseExprKey, AvailExpr)? = None
        if n >= 3 {
          match
            match_cse_expr3(out[n - 3], out[n - 2], out[n - 1], mut_globals) {
            Some((k, dl1, dl2, rmg)) =>
              if dl1 != dst.reinterpret_as_int() &&
                dl2 != dst.reinterpret_as_int() {
                recorded = Some(
                  (
                    k,
                    {
                      local_idx: dst,
                      dep_local1: dl1,
                      dep_local2: dl2,
                      reads_mem: false,
                      reads_mut_global: rmg,
                      reads_mut_heap: false,
                    },
                  ),
                )
              }
            None => ()
          }
        }
        if recorded is None && n >= 2 {
          match
            match_cse_expr2(out[n - 2], out[n - 1], mut_globals, flat_types) {
            Some((k, dl1, rmem, rmg, rmh)) =>
              if dl1 != dst.reinterpret_as_int() {
                let type_ok = match out[n - 1] {
                  StructGet(tid, fid) =>
                    match cse_struct_field_valtype(flat_types, tid, fid) {
                      Some(ft) =>
                        local_types.get(dst.reinterpret_as_int()) == Some(ft)
                      None => false
                    }
                  _ => true
                }
                if type_ok {
                  recorded = Some(
                    (
                      k,
                      {
                        local_idx: dst,
                        dep_local1: dl1,
                        dep_local2: -1,
                        reads_mem: rmem,
                        reads_mut_global: rmg,
                        reads_mut_heap: rmh,
                      },
                    ),
                  )
                }
              }
            None => ()
          }
        }
        out.push(raw_ins)
        invalidate_cse_local(avail, dst)
        match recorded {
          Some((k, ae)) => avail[k] = ae
          None => ()
        }
      }
      _ => {
        out.push(raw_ins)
        if avail.is_empty() {
          match raw_ins {
            Call(_)
            | CallIndirect(_, _)
            | CallRef(_)
            | ReturnCall(_)
            | ReturnCallIndirect(_, _)
            | ReturnCallRef(_)
            | Throw(_)
            | ThrowRef => {
              gens[0] += 1
              gens[1] += 1
              gens[2] += 1
            }
            GlobalSet(_) => gens[1] += 1
            MemOp(op, _) if is_mem_store_op(op) => gens[0] += 1
            MemoryGrow(_)
            | MemoryCopy(_, _)
            | MemoryFill(_)
            | MemoryInit(_, _) => gens[0] += 1
            StructSet(_, _)
            | ArraySet(_)
            | ArrayFill(_)
            | ArrayCopy(_, _)
            | ArrayInitData(_, _)
            | ArrayInitElem(_, _) => gens[2] += 1
            _ => ()
          }
          continue
        }
        // Check if the newly completed 3- or 2-instruction suffix matches an already-available local
        let mut matched = false
        let n = out.length()
        if n >= 3 {
          match
            match_cse_expr3(out[n - 3], out[n - 2], out[n - 1], mut_globals) {
            Some((k, _, _, _)) =>
              match avail.get(k) {
                Some(ae) => {
                  ignore(out.pop())
                  ignore(out.pop())
                  ignore(out.pop())
                  out.push(LocalGet(ae.local_idx))
                  changed = true
                  matched = true
                }
                None => ()
              }
            None => ()
          }
        }
        if !matched && n >= 2 {
          match
            match_cse_expr2(out[n - 2], out[n - 1], mut_globals, flat_types) {
            Some((k, _, _, _, _)) =>
              match avail.get(k) {
                Some(ae) => {
                  ignore(out.pop())
                  ignore(out.pop())
                  out.push(LocalGet(ae.local_idx))
                  changed = true
                  matched = true
                }
                None => ()
              }
            None => ()
          }
        }
        // Invalidate side-effecting instructions
        if !matched {
          match raw_ins {
            Call(_)
            | CallIndirect(_, _)
            | CallRef(_)
            | ReturnCall(_)
            | ReturnCallIndirect(_, _)
            | ReturnCallRef(_) => {
              gens[0] += 1
              gens[1] += 1
              gens[2] += 1
              invalidate_cse_effects(avail, true, true, true)
            }
            GlobalSet(_) => {
              gens[1] += 1
              invalidate_cse_effects(avail, false, true, false)
            }
            MemOp(op, _) if is_mem_store_op(op) => {
              gens[0] += 1
              invalidate_cse_effects(avail, true, false, false)
            }
            MemoryGrow(_)
            | MemoryCopy(_, _)
            | MemoryFill(_)
            | MemoryInit(_, _) => {
              gens[0] += 1
              invalidate_cse_effects(avail, true, false, false)
            }
            StructSet(_, _)
            | ArraySet(_)
            | ArrayFill(_)
            | ArrayCopy(_, _)
            | ArrayInitData(_, _)
            | ArrayInitElem(_, _) => {
              gens[2] += 1
              invalidate_cse_effects(avail, false, false, true)
            }
            Throw(_) | ThrowRef => {
              gens[0] += 1
              gens[1] += 1
              gens[2] += 1
              avail.clear()
            }
            Br(_) | BrTable(_, _) | Return | Unreachable => avail.clear()
            _ => ()
          }
        }
      }
    }
  }

  if !changed {
    instrs
  } else {
    out
  }
}

///|
fn build_mutable_global_set(mod : WasmModule) -> Set[UInt32] {
  let s : Set[UInt32] = Set([])
  let mut idx = 0U
  for imp in mod.imports {
    match imp.desc {
      Global(gt) => {
        if gt.mutable {
          s.insert(idx)
        }
        idx += 1U
      }
      _ => ()
    }
  }
  for g in mod.globals {
    if g.global_type.mutable {
      s.insert(idx)
    }
    idx += 1U
  }
  s
}

///|
fn pass_local_cse_dirty(
  mod : WasmModule,
  dirty : Array[Bool]?,
) -> (WasmModule, Array[Bool]) {
  let out_changed : Array[Bool] = Array::make(mod.codes.length(), false)
  if mod.codes.is_empty() {
    return (mod, out_changed)
  }
  let mut_globals = build_mutable_global_set(mod)
  let flat_types = mod.flat_types()
  let new_codes : Array[FuncBody] = []
  let mut any = false

  for i, fb in mod.codes {
    let run = match dirty {
      Some(d) => d[i]
      None => true
    }
    if run {
      let local_types = match build_func_local_types(mod, i, flat_types) {
        Some((_, lts)) => lts
        None => []
      }
      let nb = local_cse_seq(fb.body, mut_globals, flat_types, local_types)
      if !physical_equal(nb, fb.body) && nb != fb.body {
        any = true
        out_changed[i] = true
        new_codes.push({ locals: fb.locals, body: nb, })
        continue
      }
    }
    new_codes.push(fb)
  }
  if !any {
    (mod, out_changed)
  } else {
    ({ ..mod, codes: new_codes, }, out_changed)
  }
}

///|
/// Pass 19: Intra-block expression-level Local CSE & store-to-load forwarding.
pub fn pass_local_cse(mod : WasmModule) -> WasmModule {
  let (next, _) = pass_local_cse_dirty(mod, None)
  next
}
