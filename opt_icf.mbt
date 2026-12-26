///|
// Copy only the region that actually contains a changed function operand.
fn map_func_operands(
  seq : Array[Instr],
  map_func : (UInt32) -> UInt32,
) -> Array[Instr] {
  let mut out : Array[Instr]? = None
  for i, op in seq {
    let changed = match op {
      Call(f) => {
        let next = map_func(f)
        if next == f {
          None
        } else {
          Some(Call(next))
        }
      }
      ReturnCall(f) => {
        let next = map_func(f)
        if next == f {
          None
        } else {
          Some(ReturnCall(next))
        }
      }
      RefFunc(f) => {
        let next = map_func(f)
        if next == f {
          None
        } else {
          Some(RefFunc(next))
        }
      }
      Block(bt, body) => {
        let next = map_func_operands(body, map_func)
        if physical_equal(body, next) {
          None
        } else {
          Some(Block(bt, next))
        }
      }
      Loop(bt, body) => {
        let next = map_func_operands(body, map_func)
        if physical_equal(body, next) {
          None
        } else {
          Some(Loop(bt, next))
        }
      }
      If(bt, yes, no) => {
        let ny = map_func_operands(yes, map_func)
        let nn = map_func_operands(no, map_func)
        if physical_equal(yes, ny) && physical_equal(no, nn) {
          None
        } else {
          Some(If(bt, ny, nn))
        }
      }
      TryTable(bt, cs, body) => {
        let next = map_func_operands(body, map_func)
        if physical_equal(body, next) {
          None
        } else {
          Some(TryTable(bt, cs, next))
        }
      }
      _ => None
    }
    if changed is Some(next) {
      let edited = match out {
        Some(edited) => edited
        None => {
          let edited = seq.copy()
          out = Some(edited)
          edited
        }
      }
      edited[i] = next
    }
  }
  out.unwrap_or(seq)
}

///|
fn bytes_hex_fingerprint(type_idx : UInt32, raw : Bytes) -> String {
  let mut h1 = 2166136261U ^ type_idx
  let mut h2 = 0x9E37_79B9U ^ raw.length().reinterpret_as_uint()
  for b in raw {
    let v = b.to_int().reinterpret_as_uint()
    h1 = (h1 ^ v) * 16777619U
    h2 = (h2 * 31U) ^ v
  }
  "\{type_idx}:\{raw.length()}:\{h1}:\{h2}"
}

///|
priv struct IcfBody {
  source : FuncBody
  self_idx : UInt32
  bytes : Bytes
  hash : UInt64
}

///|
fn icf_body(fb : FuncBody, self_idx : UInt32) -> IcfBody {
  let body = map_func_operands(fb.body, f => {
    if f == self_idx {
      0xFFFF_FFFFU
    } else {
      f
    }
  })
  let bytes = encode_func_body({ ..fb, body, })
  let mut hash = 0xcbf29ce484222325UL
  for b in bytes {
    hash = (hash ^ b.to_uint64()) * 0x100000001b3UL
  }
  { source: fb, self_idx, bytes, hash, }
}

///|
fn icf_bucket_match(
  buckets : Map[(UInt32, Int32, UInt64), Array[(Int32, Bytes)]],
  key : (UInt32, Int32, UInt64),
  def : Int32,
  bytes : Bytes,
) -> Int32? {
  match buckets.get(key) {
    Some(entries) => {
      for entry in entries {
        if entry.1 == bytes {
          return Some(entry.0)
        }
      }
      entries.push((def, bytes))
    }
    None => buckets[key] = [(def, bytes)]
  }
  None
}

///|
/// Pass 6: Identical Code Folding (ICF) — merge structurally identical internal functions whose identity is unobservable.
pub fn pass_merge_funcs(mod : WasmModule) -> WasmModule {
  let cache : Ref[Array[IcfBody?]] = { val: [], }
  merge_funcs_cached(mod, cache).0
}

///|
// The second result tracks redirects used by surviving function bodies.
// Index compaction by itself is injective and cannot expose another merge.
fn merge_funcs_cached(
  mod : WasmModule,
  cache : Ref[Array[IcfBody?]],
  retained~ : (Array[Int32]) -> Unit = _ => (),
) -> (WasmModule, Bool) {
  if mod.codes.length() < 2 {
    return (mod, false)
  }
  let imp_funcs = mod.imported_func_count()
  // Function indices exposed as exports, ref.func values, or table entries have identity.
  let escaped = collect_escaped_funcs(mod)
  if cache.val.length() != mod.codes.length() {
    cache.val = Array::make(mod.codes.length(), None)
  }
  let bodies = cache.val
  let buckets : Map[(UInt32, Int32, UInt64), Array[(Int32, Bytes)]] = Map([])
  let redirect_def : Map[Int32, Int32] = Map([])

  // Equal canonical bytes have equal signatures, local declaration counts
  // and top-level instruction counts, even after normalizing self calls.
  // Skip encoding shapes that only occur once.
  let shapes : Map[(UInt32, Int32, Int32), Bool] = Map([])
  let eligible : Array[(Int32, (UInt32, Int32, Int32))] = []
  for i, fb in mod.codes {
    let fidx = imp_funcs + i.reinterpret_as_uint()
    if !escaped.contains(fidx) {
      let shape = (mod.func_types[i], fb.locals.length(), fb.body.length())
      shapes[shape] = shapes.contains(shape)
      eligible.push((i, shape))
    }
  }
  for (i, shape) in eligible {
    if !shapes[shape] {
      continue
    }
    let fb = mod.codes[i]
    let fidx = imp_funcs + i.reinterpret_as_uint()
    let entry = match bodies[i] {
      Some(entry) if entry.self_idx == fidx && physical_equal(entry.source, fb) =>
        entry
      _ => {
        let entry = icf_body(fb, fidx)
        bodies[i] = Some(entry)
        entry
      }
    }
    let key = (mod.func_types[i], entry.bytes.length(), entry.hash)
    if icf_bucket_match(buckets, key, i, entry.bytes) is Some(first) {
      redirect_def[i] = first
    }
  }

  if redirect_def.is_empty() {
    return (mod, false)
  }

  let func_map : Map[UInt32, UInt32] = Map([])
  let kept_defs : Array[Int32] = []
  for i in 0..<mod.codes.length() {
    if !redirect_def.contains(i) {
      let old = imp_funcs + i.reinterpret_as_uint()
      let next = imp_funcs + kept_defs.length().reinterpret_as_uint()
      func_map[old] = next
      kept_defs.push(i)
    }
  }
  for dup, first in redirect_def {
    func_map[imp_funcs + dup.reinterpret_as_uint()] = func_map[imp_funcs +
      first.reinterpret_as_uint()]
  }

  retained(kept_defs)
  let mut can_expose_merge = false
  let rewritten = remap_defined_funcs(mod, kept_defs, func_map, fb => {
    let body = map_func_operands(fb.body, f => {
      if f >= imp_funcs &&
        redirect_def.contains((f - imp_funcs).reinterpret_as_int()) {
        can_expose_merge = true
      }
      func_map.get(f).unwrap_or(f)
    })
    if physical_equal(body, fb.body) {
      fb
    } else {
      { ..fb, body, }
    }
  })
  cache.val = kept_defs.mapi((i, old) => {
    if bodies[old] is Some(entry) &&
      entry.self_idx == imp_funcs + old.reinterpret_as_uint() &&
      physical_equal(entry.source, rewritten.codes[i]) {
      Some({ ..entry, self_idx: imp_funcs + i.reinterpret_as_uint(), })
    } else {
      None
    }
  })
  (rewritten, can_expose_merge)
}

///|
fn remap_defined_funcs(
  mod : WasmModule,
  kept_defs : Array[Int32],
  func_map : Map[UInt32, UInt32],
  rewrite_body : (FuncBody) -> FuncBody,
) -> WasmModule {
  let imp_funcs = mod.imported_func_count()
  let empty_map : Map[UInt32, UInt32] = Map([])
  let new_func_types : Array[UInt32] = []
  let new_codes : Array[FuncBody] = []
  for def_i in kept_defs {
    new_func_types.push(mod.func_types[def_i])
    new_codes.push(rewrite_body(mod.codes[def_i]))
  }

  let new_tables = mod.tables.map(tt => {
    elem_type: tt.elem_type,
    limits: tt.limits,
    init_expr: match tt.init_expr {
      Some(ex) => Some(remap_instrs(ex, func_map, empty_map, empty_map))
      None => None
    },
  })

  let new_globals = mod.globals.map(gd => {
    global_type: gd.global_type,
    init: remap_instrs(gd.init, func_map, empty_map, empty_map),
  })

  let new_exports = mod.exports.map(exp => {
    let nidx = if exp.kind == Func {
      func_map.get(exp.idx).unwrap_or(exp.idx)
    } else {
      exp.idx
    }
    { name: exp.name, kind: exp.kind, idx: nidx, }
  })

  let new_start = match mod.start_func {
    Some(f) => Some(func_map.get(f).unwrap_or(f))
    None => None
  }

  let new_elements = mod.elements.map(el => {
    flags: el.flags,
    table_idx: el.table_idx,
    offset: match el.offset {
      Some(ex) => Some(remap_instrs(ex, func_map, empty_map, empty_map))
      None => None
    },
    elem_kind: el.elem_kind,
    ref_type: el.ref_type,
    func_indices: el.func_indices.map(f => func_map.get(f).unwrap_or(f)),
    init_exprs: el.init_exprs.map(ex => {
      remap_instrs(ex, func_map, empty_map, empty_map)
    }),
  })

  let new_datas = mod.datas.map(ds => {
    flags: ds.flags,
    mem_idx: ds.mem_idx,
    offset: match ds.offset {
      Some(ex) => Some(remap_instrs(ex, func_map, empty_map, empty_map))
      None => None
    },
    data: ds.data,
  })

  let new_names : Map[UInt32, String] = Map([])
  for def_i in kept_defs {
    let old_f = imp_funcs + def_i.reinterpret_as_uint()
    // Index packing uses a sparse map. Keep names on unmoved functions too.
    if mod.func_names.get(old_f) is Some(nm) {
      new_names[func_map.get(old_f).unwrap_or(old_f)] = nm
    }
  }
  for i in 0U..<imp_funcs {
    match mod.func_names.get(i) {
      Some(nm) => new_names[i] = nm
      None => ()
    }
  }

  let updated : WasmModule = {
    ..mod,
    func_types: new_func_types,
    tables: new_tables,
    globals: new_globals,
    exports: new_exports,
    start_func: new_start,
    elements: new_elements,
    codes: new_codes,
    datas: new_datas,
    func_names: new_names,
  }
  let has_name_sec = mod.custom_sections.iter().any(cs => cs.name == "name")
  if has_name_sec {
    { ..updated, custom_sections: rebuild_name_custom_section(updated), }
  } else {
    updated
  }
}

///|
fn count_function_operands(
  instrs : Array[Instr],
  count : (UInt32) -> Unit,
) -> Unit {
  for ins in instrs {
    match ins {
      Call(f) | ReturnCall(f) | RefFunc(f) => count(f)
      Block(_, b) | Loop(_, b) | TryTable(_, _, b) =>
        count_function_operands(b, count)
      If(_, t, e) => {
        count_function_operands(t, count)
        count_function_operands(e, count)
      }
      _ => ()
    }
  }
}

///|
// Unknown payloads may contain indices in any space.
fn can_renumber(mod : WasmModule, allow_metadata : Bool) -> Bool {
  mod.custom_sections.all(cs => {
    allow_metadata &&
    cs.name is ("name" | "producers" | "license" | "target_features")
  })
}

///|
/// Fit high-frequency function indices into shorter LEB128 slots.
fn pack_func_indices(mod : WasmModule, allow_metadata : Bool) -> WasmModule {
  if mod.codes.length() < 2 || !can_renumber(mod, allow_metadata) {
    return mod
  }
  let imports = mod.imported_func_count()
  let n = mod.codes.length()
  fn width(i : Int32) -> Int32 {
    uleb128_u32_len(imports + i.reinterpret_as_uint())
  }

  if width(0) == width(n - 1) {
    return mod
  }
  let uses = FixedArray::make(n, 0)
  fn count(f : UInt32) -> Unit {
    if f >= imports && f - imports < n.reinterpret_as_uint() {
      let i = (f - imports).reinterpret_as_int()
      uses[i] += 1
    }
  }

  for fb in mod.codes {
    count_function_operands(fb.body, count)
  }
  for exp in mod.exports {
    if exp.kind == Func {
      count(exp.idx)
    }
  }
  if mod.start_func is Some(f) {
    count(f)
  }
  for table in mod.tables {
    if table.init_expr is Some(expr) {
      count_function_operands(expr, count)
    }
  }
  for global in mod.globals {
    count_function_operands(global.init, count)
  }
  for elem in mod.elements {
    for f in elem.func_indices {
      count(f)
    }
    for expr in elem.init_exprs {
      count_function_operands(expr, count)
    }
  }
  let defs = Array::makei(n, i => i)
  defs.sort_by((a, b) => {
    let by_uses = uses[b].compare(uses[a])
    if by_uses != 0 {
      by_uses
    } else {
      a.compare(b)
    }
  })
  let tier = FixedArray::make(n, 0)
  let mut saved = 0L
  for i, def in defs {
    let new_width = width(i)
    tier[def] = new_width
    saved += uses[def].to_int64() * (width(def) - new_width).to_int64()
  }
  if saved <= 0L {
    return mod
  }
  defs.sort_by((a, b) => {
    let by_width = tier[a].compare(tier[b])
    if by_width != 0 {
      by_width
    } else {
      a.compare(b)
    }
  })
  let func_map : Map[UInt32, UInt32] = Map([])
  for i, def in defs {
    if i != def {
      func_map[imports + def.reinterpret_as_uint()] = imports +
        i.reinterpret_as_uint()
    }
  }
  remap_defined_funcs(mod, defs, func_map, fb => {
    let body = map_func_operands(fb.body, f => func_map.get(f).unwrap_or(f))
    if physical_equal(body, fb.body) {
      fb
    } else {
      { ..fb, body, }
    }
  })
}
