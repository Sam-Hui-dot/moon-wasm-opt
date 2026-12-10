///|
priv struct OutlineRegion {
  seq : Array[Instr]
  locals : Array[ValType]
  replacements : Map[Int32, (Int32, Array[Instr])]
  mut taken : Array[Bool]?
}

///|
priv struct OutlineLocation {
  region : Int32
  start : Int32
  width : Int32
}

///|
// Only region-local stack operations can cross a helper boundary. Side effects
// stay in order because the replacement evaluates local reads, then calls once.
fn outline_token(ins : Instr) -> UInt64 {
  let (op, a, b) : (Int32, UInt64, UInt64) = match ins {
    LocalGet(_) => (0x20, 0UL, 0UL)
    GlobalGet(i) => (0x23, i.to_uint64(), 0UL)
    GlobalSet(i) => (0x24, i.to_uint64(), 0UL)
    I32Const(v) => (0x41, v.to_int64().reinterpret_as_uint64(), 0UL)
    I64Const(v) => (0x42, v.reinterpret_as_uint64(), 0UL)
    F32Const(v) => (0x43, v.to_uint64(), 0UL)
    F64Const(v) => (0x44, v, 0UL)
    NumOp(op) => (op.to_int(), 0UL, 0UL)
    Call(i) => (0x10, i.to_uint64(), 0UL)
    CallRef(i) => (0x14, i.to_uint64(), 0UL)
    CallIndirect(i, table) => (0x11, i.to_uint64(), table.to_uint64())
    MemOp(op, ma) =>
      (
        op.to_int(),
        ma.offset,
        (ma.mem_idx.to_uint64() << 32) | ma.align.to_uint64(),
      )
    MemorySize(i) => (0x3f, i.to_uint64(), 0UL)
    MemoryCopy(d, s) => (0xfc0a, d.to_uint64(), s.to_uint64())
    MemoryFill(i) => (0xfc0b, i.to_uint64(), 0UL)
    RefFunc(i) => (0xd2, i.to_uint64(), 0UL)
    RefNull(_) => (0xd0, 0UL, 0UL)
    RefIsNull => (0xd1, 0UL, 0UL)
    RefAsNonNull => (0xd4, 0UL, 0UL)
    RefEq => (0xd3, 0UL, 0UL)
    RefTest(_) => (0xfb14, 0UL, 0UL)
    RefTestNull(_) => (0xfb15, 0UL, 0UL)
    RefCast(_) => (0xfb16, 0UL, 0UL)
    RefCastNull(_) => (0xfb17, 0UL, 0UL)
    StructNew(t) => (0xfb00, t.to_uint64(), 0UL)
    StructNewDefault(t) => (0xfb01, t.to_uint64(), 0UL)
    StructGet(t, f) => (0xfb02, t.to_uint64(), f.to_uint64())
    StructGetS(t, f) => (0xfb03, t.to_uint64(), f.to_uint64())
    StructGetU(t, f) => (0xfb04, t.to_uint64(), f.to_uint64())
    StructSet(t, f) => (0xfb05, t.to_uint64(), f.to_uint64())
    ArrayNew(t) => (0xfb06, t.to_uint64(), 0UL)
    ArrayNewDefault(t) => (0xfb07, t.to_uint64(), 0UL)
    ArrayNewFixed(t, n) => (0xfb08, t.to_uint64(), n.to_uint64())
    ArrayGet(t) => (0xfb0b, t.to_uint64(), 0UL)
    ArrayGetS(t) => (0xfb0c, t.to_uint64(), 0UL)
    ArrayGetU(t) => (0xfb0d, t.to_uint64(), 0UL)
    ArraySet(t) => (0xfb0e, t.to_uint64(), 0UL)
    ArrayLen => (0xfb0f, 0UL, 0UL)
    RefI31 => (0xfb1c, 0UL, 0UL)
    Drop => (0x1a, 0UL, 0UL)
    Select => (0x1b, 0UL, 0UL)
    SelectTyped(_) => (0x1c, 0UL, 0UL)
    _ => return 0UL
  }
  (op.to_uint64() ^ (a * 0x94d049bb133111ebUL) ^ (b * 0xd6e8feb86659fd93UL)) +
  1UL
}

///|
fn collect_outline_regions(
  seq : Array[Instr],
  locals : Array[ValType],
  regions : Array[OutlineRegion],
) -> Unit {
  regions.push({ seq, locals, replacements: Map([]), taken: None, })
  for ins in seq {
    match ins {
      Block(_, b) | Loop(_, b) | TryTable(_, _, b) =>
        collect_outline_regions(b, locals, regions)
      If(_, t, e) => {
        collect_outline_regions(t, locals, regions)
        collect_outline_regions(e, locals, regions)
      }
      _ => ()
    }
  }
}

///|
fn outline_windows(
  regions : Array[OutlineRegion],
) -> Array[Array[OutlineLocation]] {
  let repeated : Array[Array[OutlineLocation]] = []
  let factor = 0x9e3779b185ebca87UL
  // Each position is considered at a fixed number of widths, with constant-time
  // hashing per window. Exact body and signature comparisons follow the scan.
  for width in [8, 16, 32] {
    let first : Map[UInt64, OutlineLocation] = Map([])
    let duplicates : Map[UInt64, Int32] = Map([])
    let mut power = 1UL
    for _ in 0..<width {
      power *= factor
    }
    let ring = Array::make(width, 0UL)
    for region, work in regions {
      if work.seq.length() < width {
        continue
      }
      let mut hash = 0UL
      let mut contiguous = 0
      for i, ins in work.seq {
        let token = outline_token(ins)
        if token == 0UL {
          hash = 0UL
          contiguous = 0
          continue
        }
        let slot = contiguous & (width - 1)
        let old = if contiguous < width { 0UL } else { ring[slot] }
        ring[slot] = token
        hash = hash * factor + token - old * power
        contiguous += 1
        if contiguous >= width {
          let location = { region, start: i + 1 - width, width, }
          match duplicates.get(hash) {
            Some(group) => repeated[group].push(location)
            None =>
              match first.get(hash) {
                Some(anchor) => {
                  duplicates[hash] = repeated.length()
                  repeated.push([anchor, location])
                }
                None => first[hash] = location
              }
          }
        }
      }
    }
  }
  repeated.sort_by((a, b) => {
    let x = (a.length() - 1).to_int64() * a[0].width.to_int64()
    let y = (b.length() - 1).to_int64() * b[0].width.to_int64()
    y.compare(x)
  })
  repeated
}

///|
priv struct OutlineCandidate {
  params : Array[ValType]
  results : Array[ValType]
  body : FuncBody
  actuals : Array[Instr]
  original_bytes : Int32
}

///|
fn outline_candidate(
  region : OutlineRegion,
  location : OutlineLocation,
  ctx : ValidationModule,
) -> OutlineCandidate? {
  let missing : Array[ValType] = []
  let validator = {
    ..ValidationExpr::new(ctx, [], region.locals, [], false),
    missing_inputs: Some(missing),
  }
  validator.frames.push({
    height: 0,
    init_height: 0,
    params: [],
    results: [],
    label: [],
    instrs: [],
    else_body: None,
    location: None,
    next: 0,
    is_unreachable: true,
  })
  let captures : Map[UInt32, UInt32] = Map([])
  let local_types : Array[ValType] = []
  let actuals : Array[Instr] = []
  let original = BinWriter::sizer()
  let seq : Array[Instr] = []
  for i in location.start..<(location.start + location.width) {
    let instr = region.seq[i]
    write_instr(original, instr)
    if instr is LocalGet(idx) {
      guard idx < region.locals.length().reinterpret_as_uint() else {
        return None
      }
      let ty = region.locals[idx.reinterpret_as_int()]
      validator.push(ty)
      let slot = match captures.get(idx) {
        Some(slot) => slot
        None => {
          let slot = local_types.length().reinterpret_as_uint()
          captures[idx] = slot
          local_types.push(ty)
          actuals.push(instr)
          slot
        }
      }
      seq.push(LocalGet(slot))
    } else {
      // These operations infer operand types, so require their operands from
      // within the region. Other operations record typed missing operands.
      let available = validator.op_stack.length().reinterpret_as_uint()
      match instr {
        Drop
        | RefIsNull
        | RefAsNonNull
        | RefCast(_)
        | RefCastNull(_)
        | RefTest(_)
        | RefTestNull(_) if available == 0U => return None
        Select if available < 3U => return None
        ArrayNewFixed(_, n) if available < n => return None
        _ => ()
      }
      validator.step(instr, None) catch {
        _ => return None
      }
      seq.push(instr)
    }
    if missing.length() + local_types.length() > 12 {
      return None
    }
  }
  let results : Array[ValType] = []
  for value in validator.op_stack {
    guard value is Known(ty) else { return None }
    results.push(ty)
  }
  if results.length() > 4 {
    return None
  }
  let params = missing.rev()
  for ty in local_types {
    params.push(ty)
  }
  let body : Array[Instr] = []
  for i in 0..<missing.length() {
    body.push(LocalGet(i.reinterpret_as_uint()))
  }
  for instr in seq {
    body.push(
      match instr {
        LocalGet(slot) =>
          LocalGet(slot + missing.length().reinterpret_as_uint())
        _ => instr
      },
    )
  }
  Some({
    params,
    results,
    body: { locals: [], body, },
    actuals,
    original_bytes: original.length(),
  })
}

///|
fn outline_context(mod : WasmModule) -> ValidationModule? {
  let ctx : ValidationModule = {
    types: ValidationTypes::new(mod.type_groups) catch {
      _ => return None
    },
    funcs: [],
    tables: [],
    memories: [],
    globals: [],
    tags: [],
    elems: [],
    declared_funcs: collect_escaped_funcs(mod)
    .iter()
    .fold(init=Map([]), (out, entry) => {
      out[entry] = ()
      out
    }),
    data_count: None,
  }
  for imp in mod.imports {
    ctx.add_import(imp.desc) catch {
      _ => return None
    }
  }
  for idx in mod.func_types {
    ctx.funcs.push(idx)
  }
  for t in mod.tables {
    ctx.tables.push(t)
  }
  for m in mod.memories {
    ctx.memories.push(m)
  }
  for g in mod.globals {
    ctx.globals.push(g.global_type)
  }
  Some(ctx)
}

///|
fn rewrite_outline_regions(
  regions : Array[OutlineRegion],
  cursor : Ref[Int32],
) -> Array[Instr] {
  let region = regions[cursor.val]
  cursor.val += 1
  let out : Array[Instr] = []
  let mut changed = !region.replacements.is_empty()
  for i = 0; i < region.seq.length(); {
    if region.replacements.get(i) is Some((width, replacement)) {
      for ins in replacement {
        out.push(ins)
      }
      continue i + width
    }
    let ins = region.seq[i]
    fn rewrite(body : Array[Instr]) -> Array[Instr] {
      let result = rewrite_outline_regions(regions, cursor)
      changed = changed || !physical_equal(body, result)
      result
    }
    out.push(
      match ins {
        Block(bt, b) => Block(bt, rewrite(b))
        Loop(bt, b) => Loop(bt, rewrite(b))
        TryTable(bt, catches, b) => TryTable(bt, catches, rewrite(b))
        If(bt, t, e) => {
          let then_body = rewrite(t)
          If(bt, then_body, rewrite(e))
        }
        _ => ins
      },
    )
    continue i + 1
  }
  if changed {
    out
  } else {
    region.seq
  }
}

///|
fn outline_is_free(region : OutlineRegion, site : OutlineLocation) -> Bool {
  if region.taken is Some(taken) {
    for i in site.start..<(site.start + site.width) {
      if taken[i] {
        return false
      }
    }
  }
  true
}

///|
fn outline_claim(region : OutlineRegion, site : OutlineLocation) -> Unit {
  let taken = match region.taken {
    Some(taken) => taken
    None => {
      let taken = Array::make(region.seq.length(), false)
      region.taken = Some(taken)
      taken
    }
  }
  for i in site.start..<(site.start + site.width) {
    taken[i] = true
  }
}

///|
fn pass_outline_sequences(mod : WasmModule) -> WasmModule {
  guard mod.codes.length() >= 2 && outline_context(mod) is Some(ctx) else {
    return mod
  }
  let regions : Array[OutlineRegion] = []
  for i, fb in mod.codes {
    let (params, _) = ctx.types.func(mod.func_types[i]) catch {
      _ => return mod
    }
    let locals = params.copy()
    for group in fb.locals {
      if group.count > 50000U {
        return mod
      }
      for _ in 0U..<group.count {
        locals.push(group.val_type)
      }
    }
    collect_outline_regions(fb.body, locals, regions)
  }
  let groups = mod.type_groups.copy()
  let func_types = mod.func_types.copy()
  let helpers : Array[FuncBody] = []
  let imported = mod.imported_func_count()
  for locations in outline_windows(regions) {
    let candidates : Array[(OutlineLocation, OutlineCandidate)] = []
    for site in locations {
      let region = regions[site.region]
      guard outline_is_free(region, site) &&
        outline_candidate(region, site, ctx) is Some(candidate) else {
        continue
      }
      candidates.push((site, candidate))
    }
    guard candidates.length() >= 2 else { continue }
    // A fingerprint may join regions with different local bindings or types.
    // Partition by the actual typed helper and claim disjoint sites in order.
    let patterns : Map[Bytes, Array[(OutlineLocation, OutlineCandidate)]] = Map([],
    )
    for pair in candidates {
      let candidate = pair.1
      let w = BinWriter::new()
      write_comp_type(w, Func(candidate.params, candidate.results))
      write_func_body(w, candidate.body)
      let key = w.to_bytes()
      match patterns.get(key) {
        Some(peers) => peers.push(pair)
        None => patterns[key] = [pair]
      }
    }
    for _, peers in patterns {
      if peers.length() < 2 {
        continue
      }
      let helper = peers[0].1
      let target = imported + func_types.length().reinterpret_as_uint()
      let call : Instr = Call(target)
      let call_bytes = instr_encoded_size(call)
      let sites : Array[(OutlineLocation, OutlineCandidate)] = []
      let mut saved = 0
      let mut previous : OutlineLocation? = None
      for pair in peers {
        let (site, candidate) = pair
        if !outline_is_free(regions[site.region], site) {
          continue
        }
        if previous is Some(prev) &&
          prev.region == site.region &&
          prev.start + prev.width > site.start {
          continue
        }
        let replacement_bytes = call_bytes +
          candidate.actuals.fold(init=0, (size, ins) => {
            size + instr_encoded_size(ins)
          })
        if candidate.original_bytes <= replacement_bytes {
          continue
        }
        saved += candidate.original_bytes - replacement_bytes
        sites.push(pair)
        previous = Some(site)
      }
      if sites.length() < 2 {
        continue
      }
      let body_bytes = func_body_len(helper.body)
      let before_types = groups.length()
      let tid = find_or_add_func_type(groups, helper.params, helper.results)
      let new_type = groups.length() != before_types
      let type_size = BinWriter::sizer()
      if new_type {
        write_comp_type(type_size, Func(helper.params, helper.results))
      }
      let cost = body_bytes +
        uleb128_u32_len(body_bytes.reinterpret_as_uint()) +
        uleb128_u32_len(tid) +
        type_size.length()
      // The section/vector LEBs can grow when a helper is added. Credit no
      // reductions in caller body prefixes, then check the exact module size.
      if saved <= cost + 6 {
        if new_type {
          ignore(groups.pop())
        }
        continue
      }
      func_types.push(tid)
      helpers.push(helper.body)
      for pair in sites {
        let (site, candidate) = pair
        let region = regions[site.region]
        outline_claim(region, site)
        let replacement = candidate.actuals
        replacement.push(call)
        region.replacements[site.start] = (site.width, replacement)
      }
    }
  }
  if helpers.is_empty() {
    return mod
  }
  let cursor : Ref[Int32] = { val: 0, }
  let codes = mod.codes.map(fb => {
    ..fb,
    body: rewrite_outline_regions(regions, cursor),
  })
  for helper in helpers {
    codes.push(helper)
  }
  let candidate = { ..mod, type_groups: groups, func_types, codes, }
  let bytes = encode_module(candidate)
  let original_size = encode_non_code_prefix_len(mod) +
    encode_non_code_suffix_len(mod) +
    code_section_total_len(mod.codes.map(func_body_len))
  if bytes.length() >= original_size {
    return mod
  }
  validate_bytes(bytes) catch {
    _ => return mod
  }
  candidate
}
