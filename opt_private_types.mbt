///|
fn for_each_subtype_ref(st : SubType, add : (UInt32) -> Unit) -> Unit {
  fn val(v : ValType) -> Unit {
    if v is (Ref(Concrete(t)) | RefNull(Concrete(t))) {
      add(t)
    }
  }
  for t in st.supers {
    add(t)
  }
  match st.comp {
    Func(params, results) => {
      params.each(val)
      results.each(val)
    }
    Struct(fields) =>
      for field in fields {
        if field.storage is Val(v) {
          val(v)
        }
      }
    Array(field) => if field.storage is Val(v) { val(v) }
  }
}

///|
fn collect_type_observations(
  seq : Array[Instr],
  observed : Set[UInt32],
) -> Unit {
  fn heap(ht : HeapType) -> Unit {
    if ht is Concrete(t) {
      observed.insert(t)
    }
  }
  for op in seq {
    match op {
      RefTest(ht) | RefTestNull(ht) | RefCast(ht) | RefCastNull(ht) => heap(ht)
      BrOnCast(_, _, src, dst) | BrOnCastFail(_, _, src, dst) => {
        heap(src)
        heap(dst)
      }
      CallIndirect(t, _)
      | ReturnCallIndirect(t, _)
      | CallRef(t)
      | ReturnCallRef(t) => observed.insert(t)
      Block(_, body) | Loop(_, body) | TryTable(_, _, body) =>
        collect_type_observations(body, observed)
      If(_, yes, no) => {
        collect_type_observations(yes, observed)
        collect_type_observations(no, observed)
      }
      _ => ()
    }
  }
}

///|
fn type_group_aliases(groups : Array[RecGroup]) -> Map[UInt32, UInt32] {
  let aliases : Map[UInt32, UInt32] = Map([])
  let seen : Map[String, UInt32] = Map([])
  let mut start = 0U
  for group in groups {
    let key = canon_rec_group_key(group, start, aliases)
    let representative = seen.get(key).unwrap_or(start)
    seen[key] = representative
    for offset in 0U..<group.subtypes.length().reinterpret_as_uint() {
      aliases[start + offset] = representative + offset
    }
    start += group.subtypes.length().reinterpret_as_uint()
  }
  aliases
}

///|
/// Iterative Tarjan traversal. Each emitted component depends only on earlier
/// components. Sorting members by old index preserves declared-super ordering.
fn split_rec_group(group : RecGroup, start : UInt32) -> Array[Array[Int32]] {
  let count = group.subtypes.length()
  let edges = group.subtypes.map(st => {
    let out : Array[Int32] = []
    for_each_subtype_ref(st, target => {
      let offset = (target - start).reinterpret_as_int()
      if offset >= 0 && offset < count {
        out.push(offset)
      }
    })
    out
  })
  let index = Array::make(count, -1)
  let low = Array::make(count, 0)
  let on_stack = Array::make(count, false)
  let active : Array[Int32] = []
  let frames : Array[(Int32, Int32)] = []
  let result : Array[Array[Int32]] = []
  let mut next = 0
  fn visit(node : Int32) -> Unit {
    index[node] = next
    low[node] = next
    next += 1
    on_stack[node] = true
    active.push(node)
    frames.push((node, 0))
  }
  for root in 0..<count {
    if index[root] >= 0 {
      continue
    }
    visit(root)
    while frames.pop() is Some((node, edge)) {
      if edge < edges[node].length() {
        frames.push((node, edge + 1))
        let target = edges[node][edge]
        if index[target] < 0 {
          visit(target)
        } else if on_stack[target] && index[target] < low[node] {
          low[node] = index[target]
        }
        continue
      }
      if frames.last() is Some((parent, _)) && low[node] < low[parent] {
        low[parent] = low[node]
      }
      if low[node] == index[node] {
        let component : Array[Int32] = []
        while active.pop() is Some(node_in_group) {
          on_stack[node_in_group] = false
          component.push(node_in_group)
          if node_in_group == node {
            break
          }
        }
        component.sort()
        result.push(component)
      }
    }
  }
  result
}

///|
fn pass_private_types(mod : WasmModule) -> WasmModule {
  let types = mod.flat_types()
  let aliases = type_group_aliases(mod.type_groups)
  let escaped = collect_escaped_types(
    mod,
    types,
    protect_recursive=false,
    protect_subtyping=false,
  )
  let observed : Set[UInt32] = Set([])
  for fb in mod.codes {
    collect_type_observations(fb.body, observed)
  }
  for gd in mod.globals {
    collect_type_observations(gd.init, observed)
  }
  for table in mod.tables {
    if table.init_expr is Some(init) {
      collect_type_observations(init, observed)
    }
  }
  for segment in mod.elements {
    if segment.offset is Some(offset) {
      collect_type_observations(offset, observed)
    }
    for init in segment.init_exprs {
      collect_type_observations(init, observed)
    }
  }
  for segment in mod.datas {
    if segment.offset is Some(offset) {
      collect_type_observations(offset, observed)
    }
  }

  // Each closed type includes its entire recursive group. Keep every alias
  // of an observable group, and recursively keep the groups it refers to.
  let group_at : Array[Int32] = []
  let group_starts : Array[Int32] = []
  let aliases_at : Map[UInt32, Array[UInt32]] = Map([])
  for i, group in mod.type_groups {
    group_starts.push(group_at.length())
    for _ in group.subtypes {
      let t = group_at.length().reinterpret_as_uint()
      let representative = aliases[t]
      match aliases_at.get(representative) {
        Some(members) => members.push(t)
        None => aliases_at[representative] = [t]
      }
      group_at.push(i)
    }
  }
  let pinned = Array::make(mod.type_groups.length(), false)
  let work : Array[Int32] = []
  fn pin(t : UInt32) -> Unit {
    if group_at.get(t.reinterpret_as_int()) is Some(i) && !pinned[i] {
      pinned[i] = true
      work.push(i)
    }
  }
  escaped.each(pin)
  observed.each(pin)
  fn pin_dependencies() -> Unit {
    while work.pop() is Some(i) {
      let start = group_starts[i].reinterpret_as_uint()
      for j, st in mod.type_groups[i].subtypes {
        let t = start + j.reinterpret_as_uint()
        aliases_at[aliases[t]].each(pin)
        for_each_subtype_ref(st, pin)
      }
    }
  }
  pin_dependencies()

  let supers : Set[UInt32] = Set([])
  for st in types {
    for sup in st.supers {
      supers.insert(aliases.get(sup).unwrap_or(sup))
    }
  }
  let (remapped, type_map) = for ;; {
    let groups : Array[RecGroup] = []
    let type_map : Map[UInt32, UInt32] = Map([])
    let mut next = 0U
    let mut changed = false
    for i, group in mod.type_groups {
      let start = group_starts[i].reinterpret_as_uint()
      let splittable = !pinned[i] && group.subtypes.length() > 1
      let parts = if splittable {
        split_rec_group(group, start)
      } else {
        [Array::makei(group.subtypes.length(), j => j)]
      }
      changed = changed || parts.length() > 1
      for members in parts {
        for j in members {
          type_map[start + j.reinterpret_as_uint()] = next
          next += 1U
        }
        let subtypes = members.map(j => {
          let st = group.subtypes[j]
          let old = start + j.reinterpret_as_uint()
          if !pinned[i] &&
            st.supers.is_empty() &&
            !supers.contains(aliases[old]) &&
            (st.explicit_sub || !st.is_final) {
            changed = true
            { ..st, is_final: true, explicit_sub: false, }
          } else {
            st
          }
        })
        let explicit_rec = if pinned[i] {
          group.explicit_rec
        } else {
          members.length() > 1
        }
        changed = changed || explicit_rec != group.explicit_rec
        groups.push({ explicit_rec, subtypes, })
      }
    }
    if !changed {
      return mod
    }
    let remapped = groups.map(group => {
      ..group,
      subtypes: group.subtypes.map(st => remap_sub_type(st, type_map)),
    })
    // A collision can come from the group itself or one of its dependencies.
    // Preserve the original classes of just those groups and rebuild the map.
    let new_aliases = type_group_aliases(remapped)
    let pinned_classes : Map[UInt32, UInt32] = Map([])
    for t, i in group_at {
      if pinned[i] {
        let old = t.reinterpret_as_uint()
        pinned_classes[new_aliases[type_map[old]]] = aliases[old]
      }
    }
    for old, new_index in type_map {
      if pinned_classes.get(new_aliases[new_index]) is Some(original) &&
        aliases[old] != original {
        pin(old)
      }
    }
    if work.is_empty() {
      break (remapped, type_map)
    }
    pin_dependencies()
  }
  let rewritten = remap_module_types(mod, remapped, type_map)
  let candidate = pass_module_dce(
    dedup_rec_groups(rewritten, simplify_headers=false),
  )
  if encoded_module_size(candidate) >= encoded_module_size(mod) {
    return mod
  }
  validate_module(candidate) catch {
    _ => return mod
  }
  candidate
}
