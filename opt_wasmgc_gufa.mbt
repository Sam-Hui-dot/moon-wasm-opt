///|
fn for_each_module_expr(
  mod : WasmModule,
  visit : (Array[Instr]) -> Unit,
) -> Unit {
  for fb in mod.codes {
    visit(fb.body)
  }
  for gd in mod.globals {
    visit(gd.init)
  }
  for table in mod.tables {
    if table.init_expr is Some(init) {
      visit(init)
    }
  }
  for segment in mod.elements {
    if segment.offset is Some(offset) {
      visit(offset)
    }
    for init in segment.init_exprs {
      visit(init)
    }
  }
  for segment in mod.datas {
    if segment.offset is Some(offset) {
      visit(offset)
    }
  }
}

///|
fn contains_extern_conversion(seq : Array[Instr]) -> Bool {
  for op in seq {
    match op {
      AnyConvertExtern | ExternConvertAny => return true
      Block(_, body) | Loop(_, body) | TryTable(_, _, body) =>
        if contains_extern_conversion(body) {
          return true
        }
      If(_, yes, no) =>
        if contains_extern_conversion(yes) || contains_extern_conversion(no) {
          return true
        }
      _ => ()
    }
  }
  false
}

///|
fn collect_escaped_types(
  mod : WasmModule,
  flat_types : Array[SubType],
  protect_recursive~ : Bool = true,
  protect_subtyping~ : Bool = true,
) -> Set[UInt32] {
  let escaped : Set[UInt32] = Set([])
  let type_count = flat_types.length()
  // Expand each abstract boundary kind once. Concrete signatures and fields
  // reached this way still participate in the transitive closure below.
  let expanded : Set[Byte] = Set([])
  fn mark(vt : ValType) -> Unit {
    if escaped.length() >= type_count {
      return
    }
    match vt {
      Ref(Concrete(t)) | RefNull(Concrete(t)) => escaped.insert(t)
      Ref(Abstract(kind)) | RefNull(Abstract(kind)) | ShortRef(kind) => {
        if expanded.contains(kind) {
          return
        }
        expanded.insert(kind)
        if kind == b'\x6f' {
          // Opaque host values can cross the internal boundary only via
          // an explicit conversion. Check initializer expressions as well.
          let mut converts = false
          for_each_module_expr(mod, seq => {
            converts = converts || contains_extern_conversion(seq)
          })
          if !converts {
            return
          }
        }
        for i, st in flat_types {
          let expose = match kind {
            b'\x70' => st.comp is Func(_, _)
            b'\x6a' => st.comp is Array(_)
            b'\x6b' => st.comp is Struct(_)
            b'\x6d' | b'\x6e' | b'\x6f' => st.comp is (Struct(_) | Array(_))
            b'\x69' => true // Keep the existing conservative exception policy.
            _ => false
          }
          if expose {
            escaped.insert(i.reinterpret_as_uint())
          }
        }
      }
      _ => ()
    }
  }
  // Mark any type referenced by imports
  for imp in mod.imports {
    match imp.desc {
      Func(tid) => escaped.insert(tid)
      Table(tt) => mark(tt.elem_type)
      Global(gt) => mark(gt.val_type)
      Tag(tg) => escaped.insert(tg.type_idx)
      Mem(_) => ()
    }
  }
  // Mark any type referenced by exports
  let mut num_imp_funcs = 0U
  let mut num_imp_globals = 0U
  let mut num_imp_tables = 0U
  let mut num_imp_tags = 0U
  for imp in mod.imports {
    match imp.desc {
      Func(_) => num_imp_funcs += 1U
      Table(_) => num_imp_tables += 1U
      Global(_) => num_imp_globals += 1U
      Tag(_) => num_imp_tags += 1U
      Mem(_) => ()
    }
  }
  for exp in mod.exports {
    match exp.kind {
      Func =>
        if exp.idx >= num_imp_funcs {
          let di = (exp.idx - num_imp_funcs).reinterpret_as_int()
          if di >= 0 && di < mod.func_types.length() {
            escaped.insert(mod.func_types[di])
          }
        }
      Table =>
        if exp.idx >= num_imp_tables {
          let di = (exp.idx - num_imp_tables).reinterpret_as_int()
          if di >= 0 && di < mod.tables.length() {
            mark(mod.tables[di].elem_type)
          }
        }
      Global =>
        if exp.idx >= num_imp_globals {
          let di = (exp.idx - num_imp_globals).reinterpret_as_int()
          if di >= 0 && di < mod.globals.length() {
            mark(mod.globals[di].global_type.val_type)
          }
        }
      Tag =>
        if exp.idx >= num_imp_tags {
          let di = (exp.idx - num_imp_tags).reinterpret_as_int()
          if di >= 0 && di < mod.tags.length() {
            escaped.insert(mod.tags[di].type_idx)
          }
        }
      Mem => ()
    }
  }
  // Also mark any type actually involved in subtyping (has supers or is a super of another type)
  if protect_subtyping {
    for i, st in flat_types {
      if !st.supers.is_empty() {
        escaped.insert(i.reinterpret_as_uint())
        st.supers.each(sup => escaped.insert(sup))
      }
    }
  }
  // A member's identity includes the entire recursion group. Also protect
  // equivalent indices, since field accesses can name any of those aliases.
  let canon : Map[UInt32, UInt32] = Map([])
  let group_starts : Map[String, UInt32] = Map([])
  let recursive_groups : Array[(UInt32, UInt32)] = []
  let mut start = 0U
  for group in mod.type_groups {
    let size = group.subtypes.length().reinterpret_as_uint()
    let key = canon_rec_group_key(group, start, canon)
    let first = group_starts.get(key).unwrap_or(start)
    group_starts[key] = first
    for i in 0U..<size {
      canon[start + i] = first + i
      if (protect_recursive && size > 1U) || first != start {
        escaped.insert(first + i)
        escaped.insert(start + i)
      }
    }
    if !protect_recursive && size > 1U {
      recursive_groups.push((start, start + size))
    }
    start += size
  }

  // Transitively close escaped types across type definitions
  let mut progress = true
  while progress && escaped.length() < type_count {
    progress = false
    for span in recursive_groups {
      let (first, end) = span
      let mut escapes = false
      for t in first..<end {
        if escaped.contains(t) {
          escapes = true
          break
        }
      }
      if escapes {
        let before = escaped.length()
        for t in first..<end {
          escaped.insert(t)
        }
        progress = progress || escaped.length() > before
      }
    }
    for i, st in flat_types {
      let tid = i.reinterpret_as_uint()
      if !escaped.contains(tid) {
        if !protect_subtyping && st.supers.any(sup => escaped.contains(sup)) {
          escaped.insert(tid)
          progress = true
        } else {
          continue
        }
      }
      let before = escaped.length()
      for sup in st.supers {
        escaped.insert(sup)
      }
      match st.comp {
        Func(ps, rs) => {
          for p in ps {
            mark(p)
          }
          for r in rs {
            mark(r)
          }
        }
        Struct(fs) =>
          for f in fs {
            match f.storage {
              Val(vt) => mark(vt)
              _ => ()
            }
          }
        Array(f) =>
          match f.storage {
            Val(vt) => mark(vt)
            _ => ()
          }
      }
      if escaped.length() > before {
        progress = true
      }
    }
  }
  escaped
}

///|
fn preserves_rec_group_identity(
  before : Array[RecGroup],
  after : Array[RecGroup],
) -> Bool {
  let before_to_after : Map[String, String] = Map([])
  let after_to_before : Map[String, String] = Map([])
  let representatives : Map[String, UInt32] = Map([])
  let canon : Map[UInt32, UInt32] = Map([])
  let mut start = 0U
  for j, old_group in before {
    let old_key = canon_rec_group_key(old_group, start, canon)
    let new_key = canon_rec_group_key(after[j], start, canon)
    if before_to_after.get(old_key).unwrap_or(new_key) != new_key ||
      after_to_before.get(new_key).unwrap_or(old_key) != old_key {
      return false
    }
    before_to_after[old_key] = new_key
    after_to_before[new_key] = old_key
    let first = representatives.get(old_key).unwrap_or(start)
    representatives[old_key] = first
    let size = old_group.subtypes.length().reinterpret_as_uint()
    for i in 0U..<size {
      canon[start + i] = first + i
    }
    start += size
  }
  true
}

///|
fn scan_struct_field_usage_instrs(
  instrs : Array[Instr],
  read_fields : Set[UInt64],
  written_fields : Set[UInt64],
  init_struct_news : Set[UInt32],
  in_init : Bool,
) -> Unit {
  for ins in instrs {
    match ins {
      StructGet(tid, fid) | StructGetS(tid, fid) | StructGetU(tid, fid) =>
        read_fields.insert((tid.to_uint64() << 32) | fid.to_uint64())
      StructSet(tid, fid) =>
        written_fields.insert((tid.to_uint64() << 32) | fid.to_uint64())
      StructNew(tid) => if in_init { init_struct_news.insert(tid) }
      Block(_, b) | Loop(_, b) | TryTable(_, _, b) =>
        scan_struct_field_usage_instrs(
          b, read_fields, written_fields, init_struct_news, in_init,
        )
      If(_, t, e) => {
        scan_struct_field_usage_instrs(
          t, read_fields, written_fields, init_struct_news, in_init,
        )
        scan_struct_field_usage_instrs(
          e, read_fields, written_fields, init_struct_news, in_init,
        )
      }
      _ => ()
    }
  }
}

///|
fn rewrite_pruned_struct_instrs(
  instrs : Array[Instr],
  new_field_counts : Map[UInt32, Int32],
  old_field_counts : Map[UInt32, Int32],
) -> Array[Instr] {
  let out : Array[Instr] = []
  let mut changed = false
  for ins in instrs {
    match ins {
      StructNew(tid) =>
        match (new_field_counts.get(tid), old_field_counts.get(tid)) {
          (Some(nf), Some(of)) if nf < of => {
            changed = true
            let drop_n = of - nf
            for _ in 0..<drop_n {
              // If top of emitted stream is a pure single-push, delete it directly; else emit Drop
              if !out.is_empty() && is_pure_single_push(out[out.length() - 1]) {
                ignore(out.pop())
              } else {
                out.push(Drop)
              }
            }
            out.push(StructNew(tid))
          }
          _ => out.push(ins)
        }
      StructSet(tid, fid) =>
        match new_field_counts.get(tid) {
          Some(nf) if fid.reinterpret_as_int() >= nf => {
            changed = true
            // Drop value, trap if ref is null (preserving null-trap semantics), then drop ref
            if !out.is_empty() && is_pure_single_push(out[out.length() - 1]) {
              ignore(out.pop())
            } else {
              out.push(Drop)
            }
            out.push(RefAsNonNull)
            out.push(Drop)
          }
          _ => out.push(ins)
        }
      Block(bt, b) => {
        let nb = rewrite_pruned_struct_instrs(
          b, new_field_counts, old_field_counts,
        )
        if !physical_equal(nb, b) {
          changed = true
        }
        out.push(Block(bt, nb))
      }
      Loop(bt, b) => {
        let nb = rewrite_pruned_struct_instrs(
          b, new_field_counts, old_field_counts,
        )
        if !physical_equal(nb, b) {
          changed = true
        }
        out.push(Loop(bt, nb))
      }
      If(bt, t, e) => {
        let nt = rewrite_pruned_struct_instrs(
          t, new_field_counts, old_field_counts,
        )
        let ne = rewrite_pruned_struct_instrs(
          e, new_field_counts, old_field_counts,
        )
        if !physical_equal(nt, t) || !physical_equal(ne, e) {
          changed = true
        }
        out.push(If(bt, nt, ne))
      }
      TryTable(bt, cs, b) => {
        let nb = rewrite_pruned_struct_instrs(
          b, new_field_counts, old_field_counts,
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
/// Pass 18: WasmGC whole-program write-only trailing struct field pruning and read-only mutable field tightening.
pub fn pass_wasmgc_gufa(mod : WasmModule) -> WasmModule {
  pass_wasmgc_gufa_closed(mod, false)
}

///|
fn pass_wasmgc_gufa_closed(
  mod : WasmModule,
  closed_families : Bool,
) -> WasmModule {
  if mod.type_groups.is_empty() || mod.codes.is_empty() {
    return mod
  }
  let flat_types = mod.flat_types()
  // Quick exit if module has no Struct types at all
  let mut has_struct = false
  for st in flat_types {
    match st.comp {
      Struct(_) => {
        has_struct = true
        break
      }
      _ => ()
    }
  }
  if !has_struct {
    return mod
  }

  let escaped = collect_escaped_types(
    mod,
    flat_types,
    protect_subtyping=!closed_families,
    protect_recursive=!closed_families,
  )
  if escaped.length() == flat_types.length() {
    return mod
  }
  let read_fields : Set[UInt64] = Set([])
  let written_fields : Set[UInt64] = Set([])
  let init_struct_news : Set[UInt32] = Set([])

  for g in mod.globals {
    scan_struct_field_usage_instrs(
      g.init,
      read_fields,
      written_fields,
      init_struct_news,
      true,
    )
  }
  for t in mod.tables {
    match t.init_expr {
      Some(ie) =>
        scan_struct_field_usage_instrs(
          ie, read_fields, written_fields, init_struct_news, true,
        )
      None => ()
    }
  }
  for el in mod.elements {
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
    }
  }
  for ds in mod.datas {
    match ds.offset {
      Some(off) =>
        scan_struct_field_usage_instrs(
          off, read_fields, written_fields, init_struct_news, true,
        )
      None => ()
    }
  }
  for fb in mod.codes {
    scan_struct_field_usage_instrs(
      fb.body,
      read_fields,
      written_fields,
      init_struct_news,
      false,
    )
  }

  // Fields inherited from a supertype occupy the same slot in every
  // descendant. Aggregate all reads and writes at the declaring slot,
  // including accesses through a sibling's or ancestor's static type.
  let slot_owners : Array[Array[UInt32]] = []
  if closed_families {
    for i, st in flat_types {
      match st.comp {
        Struct(fields) => {
          let inherited = if st.supers is [parent] {
            slot_owners.get(parent.reinterpret_as_int()).unwrap_or([])
          } else {
            []
          }
          slot_owners.push(
            Array::makei(fields.length(), j => {
              inherited.get(j).unwrap_or(i.reinterpret_as_uint())
            }),
          )
        }
        _ => slot_owners.push([])
      }
    }
  }
  fn field_key(t : UInt32, f : Int32) -> UInt64 {
    let owner = match slot_owners.get(t.reinterpret_as_int()) {
      Some(owners) => owners.get(f).unwrap_or(t)
      None => t
    }
    (owner.to_uint64() << 32) | f.reinterpret_as_uint().to_uint64()
  }
  if closed_families {
    // Treat constant-expression construction as observing every slot.
    // Rewriting its argument producers would violate const-expression rules.
    for t in init_struct_news {
      if slot_owners.get(t.reinterpret_as_int()) is Some(owners) {
        for i in 0..<owners.length() {
          read_fields.insert(field_key(t, i))
        }
      }
    }
    for key in read_fields.to_array() {
      let t = (key >> 32).to_uint()
      if slot_owners.get(t.reinterpret_as_int()) is Some(_) {
        read_fields.insert(field_key(t, key.to_uint().reinterpret_as_int()))
      }
    }
    for key in written_fields.to_array() {
      let t = (key >> 32).to_uint()
      if slot_owners.get(t.reinterpret_as_int()) is Some(_) {
        written_fields.insert(field_key(t, key.to_uint().reinterpret_as_int()))
      }
    }
  }

  let new_field_counts : Map[UInt32, Int32] = Map([])
  let old_field_counts : Map[UInt32, Int32] = Map([])
  let new_groups : Array[RecGroup] = []
  let mut tid = 0U
  let mut types_changed = false
  let mut any_pruned = false

  for grp in mod.type_groups {
    let new_subs : Array[SubType] = []
    for st in grp.subtypes {
      let cur_tid = tid
      tid += 1U
      match st.comp {
        Struct(fs) if !escaped.contains(cur_tid) && !fs.is_empty() => {
          let orig_len = fs.length()
          // 1. Prune trailing never-read fields (only if StructNew is not used in constant init exprs)
          let mut keep_len = orig_len
          let min_len = if st.supers is [super_id] &&
            flat_types.get(super_id.reinterpret_as_int())
            is Some({ comp: Struct(super_fields), .. }) {
            new_field_counts.get(super_id).unwrap_or(super_fields.length())
          } else {
            0
          }
          if !init_struct_news.contains(cur_tid) {
            while keep_len > min_len {
              let fkey = field_key(cur_tid, keep_len - 1)
              if !read_fields.contains(fkey) {
                keep_len -= 1
              } else {
                break
              }
            }
          }
          // 2. Tighten read-only mutable fields (never written by StructSet) to immutable
          let new_fs : Array[FieldType] = []
          let mut local_change = keep_len < orig_len
          for fi in 0..<keep_len {
            let f = fs[fi]
            let fkey = field_key(cur_tid, fi)
            if f.mutable && !written_fields.contains(fkey) {
              local_change = true
              new_fs.push({ storage: f.storage, mutable: false, })
            } else {
              new_fs.push(f)
            }
          }
          if keep_len < orig_len {
            new_field_counts[cur_tid] = keep_len
            old_field_counts[cur_tid] = orig_len
            any_pruned = true
          }
          if local_change {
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

  if !types_changed ||
    !preserves_rec_group_identity(mod.type_groups, new_groups) {
    return mod
  }

  let new_codes = if any_pruned {
    let cs : Array[FuncBody] = []
    for fb in mod.codes {
      let nb = rewrite_pruned_struct_instrs(
        fb.body,
        new_field_counts,
        old_field_counts,
      )
      cs.push({ locals: fb.locals, body: nb, })
    }
    cs
  } else {
    mod.codes
  }

  let candidate = { ..mod, type_groups: new_groups, codes: new_codes, }
  if closed_families {
    if encoded_module_size(candidate) > encoded_module_size(mod) {
      return mod
    }
    validate_module(candidate) catch {
      _ => return mod
    }
  }
  candidate
}
