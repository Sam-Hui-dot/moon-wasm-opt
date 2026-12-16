///|
fn count_type_uses(
  seq : Array[Instr],
  add : (UInt32) -> Unit,
  signed : (UInt32) -> Unit,
) -> Unit {
  fn heap(ht : HeapType) -> Unit {
    if ht is Concrete(t) {
      signed(t)
    }
  }
  fn block(bt : BlockType) -> Unit {
    match bt {
      TypeIdx(t) => signed(t)
      Val(Ref(ht) | RefNull(ht)) => heap(ht)
      _ => ()
    }
  }
  for op in seq {
    match op {
      Block(bt, b) | Loop(bt, b) | TryTable(bt, _, b) => {
        block(bt)
        count_type_uses(b, add, signed)
      }
      If(bt, t, e) => {
        block(bt)
        count_type_uses(t, add, signed)
        count_type_uses(e, add, signed)
      }
      SelectTyped(types) =>
        for ty in types {
          if ty is (Ref(ht) | RefNull(ht)) {
            heap(ht)
          }
        }
      RefNull(ht)
      | RefCast(ht)
      | RefCastNull(ht)
      | RefTest(ht)
      | RefTestNull(ht) => heap(ht)
      BrOnCast(_, _, from, to) | BrOnCastFail(_, _, from, to) => {
        heap(from)
        heap(to)
      }
      CallRef(t)
      | ReturnCallRef(t)
      | CallIndirect(t, _)
      | ReturnCallIndirect(t, _)
      | StructNew(t)
      | StructNewDefault(t)
      | StructGet(t, _)
      | StructGetS(t, _)
      | StructGetU(t, _)
      | StructSet(t, _)
      | ArrayNew(t)
      | ArrayNewDefault(t)
      | ArrayNewFixed(t, _)
      | ArrayNewData(t, _)
      | ArrayNewElem(t, _)
      | ArrayGet(t)
      | ArrayGetS(t)
      | ArrayGetU(t)
      | ArraySet(t)
      | ArrayInitData(t, _)
      | ArrayInitElem(t, _)
      | ArrayFill(t) => add(t)
      ArrayCopy(a, b) => {
        add(a)
        add(b)
      }
      _ => ()
    }
  }
}

///|
fn for_each_non_code_type_use(mod : WasmModule, add : (UInt32) -> Unit) -> Unit {
  fn val(vt : ValType) -> Unit {
    if vt is (Ref(Concrete(t)) | RefNull(Concrete(t))) {
      add(t)
    }
  }
  for imp in mod.imports {
    match imp.desc {
      Func(t) => add(t)
      Global(gt) => val(gt.val_type)
      Table(tt) => val(tt.elem_type)
      Tag(tt) => add(tt.type_idx)
      Mem(_) => ()
    }
  }
  for table in mod.tables {
    val(table.elem_type)
    if table.init_expr is Some(init) {
      count_type_uses(init, add, add)
    }
  }
  for global_def in mod.globals {
    val(global_def.global_type.val_type)
    count_type_uses(global_def.init, add, add)
  }
  for tag in mod.tags {
    add(tag.type_idx)
  }
  for element in mod.elements {
    if element.ref_type is Some(ty) {
      val(ty)
    }
    if element.offset is Some(offset) {
      count_type_uses(offset, add, add)
    }
    for init in element.init_exprs {
      count_type_uses(init, add, add)
    }
  }
  for data in mod.datas {
    if data.offset is Some(offset) {
      count_type_uses(offset, add, add)
    }
  }
}

///|
fn unique_function_type_sizes(mod : WasmModule) -> Array[Int32] {
  let count = mod.total_type_count().reinterpret_as_int()
  let uses = Array::make(count, 0)
  fn add(t : UInt32) -> Unit {
    let i = t.reinterpret_as_int()
    if i >= 0 && i < count {
      uses[i] += 1
    }
  }
  mod.func_types.each(add)
  for_each_non_code_type_use(mod, add)
  for fb in mod.codes {
    for lg in fb.locals {
      if lg.val_type is (Ref(Concrete(t)) | RefNull(Concrete(t))) {
        add(t)
      }
    }
    count_type_uses(fb.body, add, add)
  }
  for group in mod.type_groups {
    for st in group.subtypes {
      for_each_subtype_ref(st, add)
    }
  }
  let sizes = Array::make(count, 0)
  let mut i = 0
  for group in mod.type_groups {
    if group.subtypes is [st] && uses[i] == 1 && st.comp is Func(_) {
      let w = BinWriter::sizer()
      write_sub_type(w, st)
      sizes[i] = w.length() + (if group.explicit_rec { 2 } else { 0 })
    }
    i += group.subtypes.length()
  }
  sizes
}

///|
fn pass_pack_type_indices(mod : WasmModule) -> WasmModule {
  if !can_renumber(mod, true) {
    return mod
  }
  let ntypes = mod.total_type_count().reinterpret_as_int()
  if ntypes <= 64 {
    return mod
  }
  let starts : Array[Int32] = []
  let group_at : Array[Int32] = []
  for i, group in mod.type_groups {
    starts.push(group_at.length())
    for _ in group.subtypes {
      group_at.push(i)
    }
  }
  let scores = Array::make(starts.length(), 0)
  fn add(t : UInt32) -> Unit {
    if group_at.get(t.reinterpret_as_int()) is Some(i) {
      scores[i] += 1
    }
  }
  let signed_scores = Array::make(starts.length(), 0)
  let signed_uses = Array::make(ntypes, 0)
  fn signed(t : UInt32) -> Unit {
    if group_at.get(t.reinterpret_as_int()) is Some(i) {
      scores[i] += 1
      signed_scores[i] += 1
      signed_uses[t.reinterpret_as_int()] += 1
    }
  }
  mod.func_types.each(add)
  for fb in mod.codes {
    for lg in fb.locals {
      if lg.val_type is (Ref(Concrete(t)) | RefNull(Concrete(t))) {
        signed(t)
      }
    }
    count_type_uses(fb.body, add, signed)
  }
  for gd in mod.globals {
    if gd.global_type.val_type is (Ref(Concrete(t)) | RefNull(Concrete(t))) {
      signed(t)
    }
    count_type_uses(gd.init, add, signed)
  }
  let deps = mod.type_groups.mapi((i, group) => {
    let refs : Set[Int32] = Set([])
    fn depends(t : UInt32) -> Unit {
      if group_at.get(t.reinterpret_as_int()) is Some(j) && j < i {
        refs.insert(j)
      }
    }
    fn val(v : ValType) -> Unit {
      match v {
        Ref(Concrete(t)) | RefNull(Concrete(t)) => {
          signed(t)
          depends(t)
        }
        _ => ()
      }
    }
    for st in group.subtypes {
      for sup in st.supers {
        add(sup)
        depends(sup)
      }
      match st.comp {
        Func(ps, rs) => {
          for p in ps {
            val(p)
          }
          for r in rs {
            val(r)
          }
        }
        Struct(fields) =>
          for f in fields {
            if f.storage is Val(v) {
              val(v)
            }
          }
        Array(f) => if f.storage is Val(v) { val(v) }
      }
    }
    let sorted = refs.to_array()
    sorted.sort()
    sorted
  })
  let seeds = Array::makei(starts.length(), i => i)
  seeds.sort_by((a, b) => {
    let order = scores[b].compare(scores[a])
    if order == 0 {
      a.compare(b)
    } else {
      order
    }
  })
  fn dependency_order(seeds : Array[Int32]) -> Array[Int32] {
    let seen = Array::make(starts.length(), false)
    let order : Array[Int32] = []
    // An iterative dependency-first traversal keeps recursive groups atomic
    // and preserves the binary rule against forward references between groups.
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
    order
  }
  let order = dependency_order(seeds)
  // A type index below 128 fits one unsigned LEB byte, but heap and
  // block types use signed LEB and only indices below 64 fit. Reorder
  // whole groups inside the unsigned prefix without displacing its tail.
  let prefix : Array[Int32] = []
  let mut size = 0
  for i in order {
    size += mod.type_groups[i].subtypes.length()
    if size > 128 {
      break
    }
    prefix.push(i)
  }
  prefix.sort_by((a, b) => {
    let cmp = signed_scores[b].compare(signed_scores[a])
    if cmp == 0 {
      a.compare(b)
    } else {
      cmp
    }
  })
  fn short_uses(groups : Array[Int32]) -> Int32 {
    let mut count = 0
    let mut slots = 64
    for i in groups {
      for j in 0..<mod.type_groups[i].subtypes.length().min(slots) {
        count += signed_uses[starts[i] + j]
        slots -= 1
      }
      if slots == 0 {
        break
      }
    }
    count
  }
  let reordered = dependency_order(prefix)
  if short_uses(reordered) > short_uses(order) {
    for i, group in reordered {
      order[i] = group
    }
  }
  let type_map : Map[UInt32, UInt32] = Map([])
  let mut next = 0U
  for i in order {
    let start = starts[i].reinterpret_as_uint()
    for j in 0U..<mod.type_groups[i].subtypes.length().reinterpret_as_uint() {
      type_map[start + j] = next
      next += 1U
    }
  }
  let groups = order.map(i => {
    let group = mod.type_groups[i]
    {
      ..group,
      subtypes: group.subtypes.map(st => remap_sub_type(st, type_map)),
    }
  })
  remap_module_types(mod, groups, type_map)
}
