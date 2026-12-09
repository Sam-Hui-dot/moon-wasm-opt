///|
fn count_type_uses(seq : Array[Instr], add : (UInt32) -> Unit) -> Unit {
  fn heap(ht : HeapType) -> Unit {
    if ht is Concrete(t) {
      add(t)
    }
  }
  fn block(bt : BlockType) -> Unit {
    match bt {
      TypeIdx(t) => add(t)
      Val(Ref(ht) | RefNull(ht)) => heap(ht)
      _ => ()
    }
  }
  for op in seq {
    match op {
      Block(bt, b) | Loop(bt, b) | TryTable(bt, _, b) => {
        block(bt)
        count_type_uses(b, add)
      }
      If(bt, t, e) => {
        block(bt)
        count_type_uses(t, add)
        count_type_uses(e, add)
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
fn pass_pack_type_indices(mod : WasmModule) -> WasmModule {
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
  fn count_val(v : ValType) -> Unit {
    match v {
      Ref(Concrete(t)) | RefNull(Concrete(t)) => add(t)
      _ => ()
    }
  }
  for t in mod.func_types {
    add(t)
  }
  for fb in mod.codes {
    for lg in fb.locals {
      count_val(lg.val_type)
    }
    count_type_uses(fb.body, add)
  }
  for gd in mod.globals {
    count_val(gd.global_type.val_type)
    count_type_uses(gd.init, add)
  }
  let deps = mod.type_groups.mapi((i, group) => {
    let refs : Set[Int32] = Set([])
    fn depends(t : UInt32) -> Unit {
      add(t)
      if group_at.get(t.reinterpret_as_int()) is Some(j) && j < i {
        refs.insert(j)
      }
    }
    fn val(v : ValType) -> Unit {
      match v {
        Ref(Concrete(t)) | RefNull(Concrete(t)) => depends(t)
        _ => ()
      }
    }
    for st in group.subtypes {
      for sup in st.supers {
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
