///|
fn instr_encoded_size(ins : Instr) -> Int32 {
  match ins {
    LocalGet(i) | LocalSet(i) | LocalTee(i) | GlobalGet(i) | Call(i) =>
      return 1 + uleb128_u32_len(i)
    I32Const(n) => return 1 + sleb32_len(n)
    I64Const(n) => return 1 + sleb64_len(n)
    _ => ()
  }
  let w = BinWriter::sizer()
  write_instr(w, ins)
  w.length()
}

///|
fn is_safe_const_global_expr(ins : Instr) -> Bool {
  match ins {
    I32Const(_)
    | I64Const(_)
    | F32Const(_)
    | F64Const(_)
    | RefNull(_)
    | RefFunc(_) => true
    _ => false
  }
}

///|
fn count_global_gets_in_instrs(
  instrs : Array[Instr],
  counts : Map[UInt32, Int32],
) -> Unit {
  for ins in instrs {
    match ins {
      GlobalGet(g) => counts[g] = counts.get(g).unwrap_or(0) + 1
      Block(_, b) | Loop(_, b) | TryTable(_, _, b) =>
        count_global_gets_in_instrs(b, counts)
      If(_, t, e) => {
        count_global_gets_in_instrs(t, counts)
        count_global_gets_in_instrs(e, counts)
      }
      _ => ()
    }
  }
}

///|
fn replace_global_gets_in_instrs(
  instrs : Array[Instr],
  repl : Map[UInt32, Instr],
) -> Array[Instr] {
  let out : Array[Instr] = []
  for ins in instrs {
    let rw : Instr = match ins {
      GlobalGet(g) =>
        match repl.get(g) {
          Some(c) => c
          None => ins
        }
      Block(bt, b) => Block(bt, replace_global_gets_in_instrs(b, repl))
      Loop(bt, b) => Loop(bt, replace_global_gets_in_instrs(b, repl))
      If(bt, t, e) =>
        If(
          bt,
          replace_global_gets_in_instrs(t, repl),
          replace_global_gets_in_instrs(e, repl),
        )
      TryTable(bt, cs, b) =>
        TryTable(bt, cs, replace_global_gets_in_instrs(b, repl))
      other => other
    }
    out.push(rw)
  }
  out
}

///|
/// Pass 7: Propagate module-defined immutable scalar/ref constant globals into function bodies.
/// Never propagates heap-allocating WasmGC initializers (`struct.new`/`array.new*`) to preserve reference identity.
pub fn pass_const_globals(
  mod : WasmModule,
  prefer_speed~ : Bool = false,
) -> WasmModule {
  if mod.globals.is_empty() || mod.codes.is_empty() {
    return mod
  }
  let imp_globals = mod.imported_global_count()

  // Resolve immutable module-defined globals to side-effect-free constant instructions (including forward aliases)
  let resolved : Map[UInt32, Instr] = Map([])
  for i, gd in mod.globals {
    let gidx = imp_globals + i.reinterpret_as_uint()
    if !gd.global_type.mutable && gd.init.length() == 1 {
      let expr = gd.init[0]
      if is_safe_const_global_expr(expr) {
        resolved[gidx] = expr
      } else {
        match expr {
          GlobalGet(other_g) =>
            match resolved.get(other_g) {
              Some(c) => resolved[gidx] = c
              None => ()
            }
          _ => ()
        }
      }
    }
  }
  if resolved.is_empty() {
    return mod
  }

  // Track exports and uses inside vs outside function bodies for exact size-aware profitability
  let exported_globals : Map[UInt32, Bool] = Map([])
  for exp in mod.exports {
    if exp.kind == Global {
      exported_globals[exp.idx] = true
    }
  }

  let body_uses : Map[UInt32, Int32] = Map([])
  for fb in mod.codes {
    count_global_gets_in_instrs(fb.body, body_uses)
  }

  let non_body_uses : Map[UInt32, Int32] = Map([])
  for tt in mod.tables {
    match tt.init_expr {
      Some(ex) => count_global_gets_in_instrs(ex, non_body_uses)
      None => ()
    }
  }
  for gd in mod.globals {
    count_global_gets_in_instrs(gd.init, non_body_uses)
  }
  for el in mod.elements {
    match el.offset {
      Some(ex) => count_global_gets_in_instrs(ex, non_body_uses)
      None => ()
    }
    for ex in el.init_exprs {
      count_global_gets_in_instrs(ex, non_body_uses)
    }
  }
  for ds in mod.datas {
    match ds.offset {
      Some(ex) => count_global_gets_in_instrs(ex, non_body_uses)
      None => ()
    }
  }

  let repl : Map[UInt32, Instr] = Map([])
  for gidx, const_ins in resolved {
    let uses = body_uses.get(gidx).unwrap_or(0)
    if uses == 0 {
      continue
    }
    let c_len = instr_encoded_size(const_ins)
    let g_len = instr_encoded_size(GlobalGet(gidx))
    let is_exp = exported_globals.contains(gidx)
    let other_uses = non_body_uses.get(gidx).unwrap_or(0)
    let profitable = if c_len <= g_len || prefer_speed {
      true
    } else if !is_exp && other_uses == 0 {
      // Deleting the global definition in module-dce saves ~(3 + c_len) bytes
      uses * (c_len - g_len) <= 3 + c_len
    } else {
      false
    }
    if profitable {
      repl[gidx] = const_ins
    }
  }

  if repl.is_empty() {
    return mod
  }

  let new_codes : Array[FuncBody] = []
  let mut changed = false
  for fb in mod.codes {
    let nb = replace_global_gets_in_instrs(fb.body, repl)
    if nb != fb.body {
      changed = true
      new_codes.push({ locals: fb.locals, body: nb, })
    } else {
      new_codes.push(fb)
    }
  }
  if !changed {
    mod
  } else {
    { ..mod, codes: new_codes, }
  }
}

///|
fn replace_write_only_global_sets(
  instrs : Array[Instr],
  dead_globals : Map[UInt32, Bool],
) -> Array[Instr] {
  let out : Array[Instr] = []
  let mut changed = false
  for ins in instrs {
    match ins {
      GlobalSet(g) if dead_globals.contains(g) => {
        changed = true
        out.push(Drop)
      }
      Block(bt, b) => {
        let nb = replace_write_only_global_sets(b, dead_globals)
        if !physical_equal(nb, b) {
          changed = true
        }
        out.push(Block(bt, nb))
      }
      Loop(bt, b) => {
        let nb = replace_write_only_global_sets(b, dead_globals)
        if !physical_equal(nb, b) {
          changed = true
        }
        out.push(Loop(bt, nb))
      }
      If(bt, t, e) => {
        let nt = replace_write_only_global_sets(t, dead_globals)
        let ne = replace_write_only_global_sets(e, dead_globals)
        if !physical_equal(nt, t) || !physical_equal(ne, e) {
          changed = true
        }
        out.push(If(bt, nt, ne))
      }
      TryTable(bt, cs, b) => {
        let nb = replace_write_only_global_sets(b, dead_globals)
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
/// Pass 16: Replace `global.set` on unexported internal mutable globals that have zero `global.get` reads
/// anywhere in the module with `drop`, unlocking subsequent peephole and `module-dce` removal.
pub fn pass_write_only_globals(mod : WasmModule) -> WasmModule {
  if mod.globals.is_empty() || mod.codes.is_empty() {
    return mod
  }
  let imp_globals = mod.imported_global_count()
  let exported : Map[UInt32, Bool] = Map([])
  for exp in mod.exports {
    if exp.kind == Global {
      exported[exp.idx] = true
    }
  }

  let all_gets : Map[UInt32, Int32] = Map([])
  for fb in mod.codes {
    count_global_gets_in_instrs(fb.body, all_gets)
  }
  for tt in mod.tables {
    match tt.init_expr {
      Some(ex) => count_global_gets_in_instrs(ex, all_gets)
      None => ()
    }
  }
  for gd in mod.globals {
    count_global_gets_in_instrs(gd.init, all_gets)
  }
  for el in mod.elements {
    match el.offset {
      Some(ex) => count_global_gets_in_instrs(ex, all_gets)
      None => ()
    }
    for ex in el.init_exprs {
      count_global_gets_in_instrs(ex, all_gets)
    }
  }
  for ds in mod.datas {
    match ds.offset {
      Some(ex) => count_global_gets_in_instrs(ex, all_gets)
      None => ()
    }
  }

  let write_only : Map[UInt32, Bool] = Map([])
  for i, gd in mod.globals {
    let gidx = imp_globals + i.reinterpret_as_uint()
    if gd.global_type.mutable &&
      !exported.contains(gidx) &&
      all_gets.get(gidx).unwrap_or(0) == 0 {
      write_only[gidx] = true
    }
  }
  if write_only.is_empty() {
    return mod
  }

  let new_codes : Array[FuncBody] = []
  let mut changed = false
  for fb in mod.codes {
    let nb = replace_write_only_global_sets(fb.body, write_only)
    if !physical_equal(nb, fb.body) {
      changed = true
      new_codes.push({ locals: fb.locals, body: nb, })
    } else {
      new_codes.push(fb)
    }
  }
  if !changed {
    mod
  } else {
    { ..mod, codes: new_codes, }
  }
}

///|
fn count_global_refs_in_instrs(
  instrs : Array[Instr],
  counts : FixedArray[Int32],
  imp_globals : UInt32,
) -> Unit {
  for ins in instrs {
    match ins {
      GlobalGet(g) | GlobalSet(g) =>
        if g >= imp_globals {
          let i = (g - imp_globals).reinterpret_as_int()
          if i >= 0 && i < counts.length() {
            counts[i] += 1
          }
        }
      Block(_, b) | Loop(_, b) | TryTable(_, _, b) =>
        count_global_refs_in_instrs(b, counts, imp_globals)
      If(_, t, e) => {
        count_global_refs_in_instrs(t, counts, imp_globals)
        count_global_refs_in_instrs(e, counts, imp_globals)
      }
      _ => ()
    }
  }
}

///|
fn collect_def_global_deps(
  instrs : Array[Instr],
  imp_globals : UInt32,
  limit : Int32,
  deps : Set[Int32],
) -> Unit {
  for ins in instrs {
    match ins {
      GlobalGet(g) if g >= imp_globals => {
        let j = (g - imp_globals).reinterpret_as_int()
        if j >= 0 && j < limit {
          deps.insert(j)
        }
      }
      Block(_, b) | Loop(_, b) | TryTable(_, _, b) =>
        collect_def_global_deps(b, imp_globals, limit, deps)
      If(_, t, e) => {
        collect_def_global_deps(t, imp_globals, limit, deps)
        collect_def_global_deps(e, imp_globals, limit, deps)
      }
      _ => ()
    }
  }
}

///|
// Keep other subsections byte-for-byte, including padded length encodings.
// A name map must be strictly ordered both before and after renumbering.
fn remap_packed_global_names(
  payload : Bytes,
  global_map : Map[UInt32, UInt32],
  total : UInt32,
) -> Bytes raise WasmError {
  let r = BinReader::new(payload)
  let mut result : Bytes? = None
  while !r.eof() {
    let start = r.pos
    let id = r.read_byte()
    let len = r.read_count()
    let end = r.pos + len
    let sub = BinReader::slice(payload, r.pos, end)
    r.pos = end
    if id != b'\x07' {
      continue
    }
    guard result is None else {
      raise InvalidBinary("duplicate global name subsection")
    }
    let count = sub.read_count()
    let entries : Array[(UInt32, String)] = []
    let mut prev = 0U
    for i in 0..<count {
      let idx = sub.read_u32()
      guard idx < total && (i == 0 || idx > prev) else {
        raise InvalidBinary("invalid global name index")
      }
      prev = idx
      entries.push((global_map.get(idx).unwrap_or(idx), sub.read_name()))
    }
    guard sub.eof() else { raise InvalidBinary("trailing global name data") }
    entries.sort_by((a, b) => a.0.compare(b.0))
    let names = BinWriter::new()
    names.write_u32(count.reinterpret_as_uint())
    for entry in entries {
      names.write_u32(entry.0)
      names.write_name(entry.1)
    }
    let out = BinWriter::new()
    out.write_bytes(payload[:start].to_owned())
    out.write_section(id, names)
    out.write_bytes(payload[end:].to_owned())
    result = Some(out.to_bytes())
  }
  result.unwrap_or(payload)
}

///|
/// Reorder module-defined globals by access frequency (respecting initializer dependencies)
/// so hot globals occupy shorter ULEB128 index slots (< 128).
fn pass_pack_global_indices(
  mod : WasmModule,
  allow_metadata : Bool,
) -> WasmModule {
  let n = mod.globals.length()
  if n < 2 || !can_renumber(mod, allow_metadata) {
    return mod
  }
  let imp_globals = mod.imported_global_count()
  let total = imp_globals + n.reinterpret_as_uint()
  // Only beneficial when defined globals straddle a ULEB128 width boundary (128 or 16384).
  if uleb128_u32_len(imp_globals) == uleb128_u32_len(total - 1U) {
    return mod
  }
  let scores = FixedArray::make(n, 0)
  for fb in mod.codes {
    count_global_refs_in_instrs(fb.body, scores, imp_globals)
  }
  for gd in mod.globals {
    count_global_refs_in_instrs(gd.init, scores, imp_globals)
  }
  for tt in mod.tables {
    if tt.init_expr is Some(ex) {
      count_global_refs_in_instrs(ex, scores, imp_globals)
    }
  }
  for el in mod.elements {
    if el.offset is Some(ex) {
      count_global_refs_in_instrs(ex, scores, imp_globals)
    }
    for ex in el.init_exprs {
      count_global_refs_in_instrs(ex, scores, imp_globals)
    }
  }
  for ds in mod.datas {
    if ds.offset is Some(ex) {
      count_global_refs_in_instrs(ex, scores, imp_globals)
    }
  }

  let deps = mod.globals.mapi((i, gd) => {
    let refs : Set[Int32] = Set([])
    collect_def_global_deps(gd.init, imp_globals, i, refs)
    let sorted = refs.to_array()
    sorted.sort()
    sorted
  })
  let seeds = Array::makei(n, i => i)
  seeds.sort_by((a, b) => {
    let cmp = scores[b].compare(scores[a])
    if cmp == 0 {
      a.compare(b)
    } else {
      cmp
    }
  })
  let seen = Array::make(n, false)
  let order : Array[Int32] = Array(capacity=n)
  let pending : Array[(Int32, Bool)] = []
  for seed in seeds {
    if seen[seed] {
      continue
    }
    pending.push((seed, false))
    while pending.pop() is Some((i, leaving)) {
      if leaving {
        order.push(i)
      } else if !seen[i] {
        seen[i] = true
        pending.push((i, true))
        for j = deps[i].length() - 1; j >= 0; j = j - 1 {
          if !seen[deps[i][j]] {
            pending.push((deps[i][j], false))
          }
        }
      }
    }
  }

  // Predict ULEB128 byte delta before rebuilding any arrays
  let mut delta = 0
  let mut any_moved = false
  for new_pos, old_i in order {
    if new_pos != old_i {
      any_moved = true
    }
    let old_w = uleb128_u32_len(imp_globals + old_i.reinterpret_as_uint())
    let new_w = uleb128_u32_len(imp_globals + new_pos.reinterpret_as_uint())
    if old_w != new_w {
      delta += scores[old_i] * (new_w - old_w)
    }
  }
  if !any_moved || delta >= 0 {
    return mod
  }

  let global_map : Map[UInt32, UInt32] = Map([])
  for new_pos, old_i in order {
    if new_pos != old_i {
      global_map[imp_globals + old_i.reinterpret_as_uint()] = imp_globals +
        new_pos.reinterpret_as_uint()
    }
  }
  let custom_sections = mod.custom_sections.map(cs => {
    if cs.name == "name" {
      let payload = remap_packed_global_names(cs.payload, global_map, total)
      { ..cs, payload, }
    } else {
      cs
    }
  }) catch {
    _ => return mod
  }
  let empty_map : Map[UInt32, UInt32] = Map([])
  let new_globals = order.map(old_i => {
    let gd = mod.globals[old_i]
    {
      global_type: gd.global_type,
      init: remap_instrs(gd.init, empty_map, global_map, empty_map),
    }
  })
  let new_codes = mod.codes.map(fb => {
    let nb = remap_instrs(fb.body, empty_map, global_map, empty_map)
    if nb == fb.body {
      fb
    } else {
      { ..fb, body: nb, }
    }
  })
  let new_exports = mod.exports.map(exp => {
    match exp.kind {
      Global => { ..exp, idx: global_map.get(exp.idx).unwrap_or(exp.idx), }
      _ => exp
    }
  })
  let new_tables = mod.tables.map(tt => {
    ..tt,
    init_expr: tt.init_expr.map(ex => {
      remap_instrs(ex, empty_map, global_map, empty_map)
    }),
  })
  let new_elements = mod.elements.map(el => {
    ..el,
    offset: el.offset.map(ex => {
      remap_instrs(ex, empty_map, global_map, empty_map)
    }),
    init_exprs: el.init_exprs.map(ex => {
      remap_instrs(ex, empty_map, global_map, empty_map)
    }),
  })
  let new_datas = mod.datas.map(ds => {
    ..ds,
    offset: ds.offset.map(ex => {
      remap_instrs(ex, empty_map, global_map, empty_map)
    }),
  })
  {
    ..mod,
    globals: new_globals,
    custom_sections,
    codes: new_codes,
    exports: new_exports,
    tables: new_tables,
    elements: new_elements,
    datas: new_datas,
  }
}
