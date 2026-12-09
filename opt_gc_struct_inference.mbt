///|
priv struct StructFieldFact {
  mut seen : Bool
  mut ref_type : (Bool, HeapType)?
  mut target : UInt32?
}

///|
fn update_struct_fact(
  fact : StructFieldFact,
  inferred : (Bool, HeapType)?,
  target : UInt32?,
) -> Unit {
  if !fact.seen {
    fact.seen = true
    fact.ref_type = inferred
    fact.target = target
  } else {
    match (fact.ref_type, inferred) {
      (Some((a, h1)), Some((b, h2))) if h1 == h2 =>
        fact.ref_type = Some((a && b, h1))
      _ => fact.ref_type = None
    }
    if fact.target != target {
      fact.target = None
    }
  }
}

///|
fn scan_struct_constructions(
  seq : Array[Instr],
  locals : Array[ValType],
  facts : Map[UInt32, Array[StructFieldFact?]],
  globals : Array[ValType],
  types : Array[SubType],
  mod : WasmModule,
) -> Unit {
  for i, ins in seq {
    match ins {
      StructNew(t) => {
        guard facts.get(t) is Some(fields) else { continue }
        let mut end = i
        for k = fields.length() - 1; k >= 0; k = k - 1 {
          let start = if end > 0 {
            stack_value_start(seq, end, mod, types)
          } else {
            -1
          }
          if fields[k] is Some(fact) {
            let value = if start >= 0 {
              static_ref_of_instr(seq[end - 1], locals, globals, types, mod)
            } else {
              None
            }
            let target = if start >= 0 && seq[end - 1] is RefFunc(f) {
              Some(f)
            } else {
              None
            }
            update_struct_fact(fact, value, target)
          }
          end = start
        }
      }
      StructNewDefault(t) =>
        if facts.get(t) is Some(fields) {
          for entry in fields {
            if entry is Some(fact) {
              update_struct_fact(fact, None, None)
            }
          }
        }
      StructSet(t, field) =>
        if facts.get(t) is Some(fields) &&
          fields.get(field.reinterpret_as_int()) is Some(Some(fact)) {
          update_struct_fact(fact, None, None)
        }
      Block(_, b) | Loop(_, b) | TryTable(_, _, b) =>
        scan_struct_constructions(b, locals, facts, globals, types, mod)
      If(_, t, e) => {
        scan_struct_constructions(t, locals, facts, globals, types, mod)
        scan_struct_constructions(e, locals, facts, globals, types, mod)
      }
      _ => ()
    }
  }
}

///|
fn directize_struct_calls(
  seq : Array[Instr],
  locals : Array[ValType],
  facts : Map[UInt32, Array[StructFieldFact?]],
  globals : Array[ValType],
  types : Array[SubType],
  mod : WasmModule,
) -> Array[Instr] {
  let out : Array[Instr] = []
  let mut changed = false
  fn nested(b : Array[Instr]) -> Array[Instr] {
    let next = directize_struct_calls(b, locals, facts, globals, types, mod)
    if !physical_equal(next, b) {
      changed = true
    }
    next
  }
  for ins in seq {
    let next : Instr = match ins {
      Block(bt, b) => Block(bt, nested(b))
      Loop(bt, b) => Loop(bt, nested(b))
      If(bt, t, e) => If(bt, nested(t), nested(e))
      TryTable(bt, cs, b) => TryTable(bt, cs, nested(b))
      CallRef(expected) | ReturnCallRef(expected) => {
        let mut read = out.length() - 1
        while read >= 0 {
          match out[read] {
            RefAsNonNull | RefCast(_) | RefCastNull(_) => read -= 1
            _ => break
          }
        }
        guard read >= 0 &&
          out[read] is StructGet(t, field) &&
          facts.get(t) is Some(fields) &&
          fields.get(field.reinterpret_as_int()) is Some(Some(fact)) &&
          fact.target is Some(f) &&
          mod.func_type_index(f) is Some(actual) &&
          is_heap_subtype(Concrete(actual), Concrete(expected), types) else {
          out.push(ins)
          continue
        }
        let mut safe_casts = true
        for k in (read + 1)..<out.length() {
          match out[k] {
            RefCast(ht) | RefCastNull(ht) =>
              if !is_heap_subtype(Concrete(actual), ht, types) {
                safe_casts = false
              }
            _ => ()
          }
        }
        if !safe_casts {
          out.push(ins)
          continue
        }
        let non_null = read > 0 &&
          static_ref_of_instr(out[read - 1], locals, globals, types, mod)
          is Some((true, _))
        while out.length() > read {
          ignore(out.pop())
        }
        // Preserve the receiver evaluation and struct.get's null trap.
        if !non_null {
          out.push(RefAsNonNull)
        }
        out.push(Drop)
        changed = true
        if ins is CallRef(_) {
          Call(f)
        } else {
          ReturnCall(f)
        }
      }
      _ => ins
    }
    out.push(next)
  }
  if changed {
    out
  } else {
    seq
  }
}

///|
fn pass_global_struct_inference(mod : WasmModule) -> WasmModule {
  let types = mod.flat_types()
  if !types.iter().any(st => st.comp is Struct(_)) {
    return mod
  }
  // Closed recursive types are eligible for devirtualization without
  // changing their definitions. Edits need the stricter escape analysis.
  let escaped = collect_escaped_types(mod, types, protect_recursive=false)
  let mut type_edits_blocked : Set[UInt32]? = None
  fn can_edit_type(t : UInt32) -> Bool {
    if type_edits_blocked is Some(blocked) {
      !blocked.contains(t)
    } else {
      let blocked = collect_escaped_types(mod, types)
      type_edits_blocked = Some(blocked)
      !blocked.contains(t)
    }
  }
  let facts : Map[UInt32, Array[StructFieldFact?]] = Map([])
  for i, st in types {
    let t = i.reinterpret_as_uint()
    if !escaped.contains(t) && st.comp is Struct(fields) {
      let entries = fields.map(field => {
        if field.storage is Val(v) && valtype_to_ref_info(v) is Some(_) {
          Some({ seen: false, ref_type: None, target: None, })
        } else {
          None
        }
      })
      if entries.iter().any(entry => entry is Some(_)) {
        facts[t] = entries
      }
    }
  }
  if facts.is_empty() {
    return mod
  }
  let globals = build_all_global_types(mod)
  fn scan_init(seq : Array[Instr]) -> Unit {
    scan_struct_constructions(seq, [], facts, globals, types, mod)
  }
  for g in mod.globals {
    scan_init(g.init)
  }
  for t in mod.tables {
    if t.init_expr is Some(expr) {
      scan_init(expr)
    }
  }
  for el in mod.elements {
    for expr in el.init_exprs {
      scan_init(expr)
    }
  }
  for i, fb in mod.codes {
    let locals = local_val_types_for_func(types, mod.func_types[i], fb)
    scan_struct_constructions(fb.body, locals, facts, globals, types, mod)
  }
  let mut ti = 0U
  let mut refined = false
  let mut has_targets = false
  let groups = mod.type_groups.map(group => {
    let subtypes = group.subtypes.map(st => {
      let t = ti
      ti += 1U
      guard facts.get(t) is Some(entries) && st.comp is Struct(fields) else {
        return st
      }
      let next = fields.mapi((i, field) => {
        guard entries[i] is Some(fact) else { return field }
        if fact.target is Some(_) {
          has_targets = true
        }
        if !field.mutable &&
          fact.ref_type is Some((nn, Concrete(sub))) &&
          sub < t &&
          field.storage is Val(old) &&
          valtype_to_ref_info(old) is Some((old_nn, supertype)) &&
          (!old_nn || nn) &&
          is_heap_subtype(Concrete(sub), supertype, types) {
          let next = if nn {
            Ref(Concrete(sub))
          } else {
            RefNull(Concrete(sub))
          }
          if next != old && can_edit_type(t) {
            refined = true
            return { ..field, storage: Val(next), }
          }
        }
        field
      })
      { ..st, comp: Struct(next), }
    })
    { ..group, subtypes, }
  })
  let mut changed = false
  let codes = if has_targets {
    mod.codes.mapi((i, fb) => {
      let locals = local_val_types_for_func(types, mod.func_types[i], fb)
      let body = directize_struct_calls(
        fb.body,
        locals,
        facts,
        globals,
        types,
        mod,
      )
      if physical_equal(body, fb.body) {
        fb
      } else {
        changed = true
        { ..fb, body, }
      }
    })
  } else {
    mod.codes
  }
  if refined && preserves_rec_group_identity(mod.type_groups, groups) {
    { ..mod, type_groups: groups, codes, }
  } else if changed {
    { ..mod, codes, }
  } else {
    mod
  }
}
