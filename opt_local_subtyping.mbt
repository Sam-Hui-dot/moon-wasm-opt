///|
priv struct ReferenceLocal {
  declared : HeapType
  mut inferred : HeapType?
  mut valid : Bool
  mut initialized : Bool
}

///|
fn scan_reference_locals(
  seq : Array[Instr],
  candidates : Map[UInt32, ReferenceLocal],
  locals : Array[ValType],
  globals : Array[ValType],
  types : Array[SubType],
  mod : WasmModule,
) -> Unit {
  let initialized_here : Array[ReferenceLocal] = []
  for i, ins in seq {
    match ins {
      LocalGet(l) =>
        if candidates.get(l) is Some(slot) && !slot.initialized {
          slot.valid = false
        }
      LocalSet(l) | LocalTee(l) => {
        guard candidates.get(l) is Some(slot) && slot.valid else { continue }
        let inferred = if i == 0 {
          None
        } else {
          match seq[i - 1] {
            RefAsNonNull | BrOnNull(_) => {
              let source = if i > 1 {
                static_ref_of_instr(seq[i - 2], locals, globals, types, mod)
              } else {
                None
              }
              match source {
                Some((_, heap)) => Some((true, heap))
                None => Some((true, slot.declared))
              }
            }
            producer =>
              static_ref_of_instr(producer, locals, globals, types, mod)
          }
        }
        if inferred is Some((true, heap)) &&
          is_heap_subtype(heap, slot.declared, types) {
          slot.inferred = match slot.inferred {
            None => Some(heap)
            Some(prev) =>
              if is_heap_subtype(heap, prev, types) {
                Some(prev)
              } else if is_heap_subtype(prev, heap, types) {
                Some(heap)
              } else {
                Some(slot.declared)
              }
          }
          if !slot.initialized {
            slot.initialized = true
            initialized_here.push(slot)
          }
        } else {
          slot.valid = false
        }
      }
      Block(_, b) | Loop(_, b) | TryTable(_, _, b) =>
        scan_reference_locals(b, candidates, locals, globals, types, mod)
      If(_, t, e) => {
        scan_reference_locals(t, candidates, locals, globals, types, mod)
        scan_reference_locals(e, candidates, locals, globals, types, mod)
      }
      _ => ()
    }
  }
  // Initialization inside a control frame cannot establish definite
  // assignment outside it. Writes still contribute to the inferred type.
  for slot in initialized_here {
    slot.initialized = false
  }
}

///|
fn pass_local_subtyping(mod : WasmModule) -> WasmModule {
  if !mod.codes
    .iter()
    .any(fb => {
      fb.locals
      .iter()
      .any(lg => valtype_to_ref_info(lg.val_type) is Some((false, _)))
    }) {
    return mod
  }
  let types = mod.flat_types()
  let globals = build_all_global_types(mod)
  let mut changed = false
  let codes = mod.codes.mapi((i, fb) => {
    if !fb.locals
      .iter()
      .any(lg => valtype_to_ref_info(lg.val_type) is Some((false, _))) ||
      !has_ref_optimization_target(fb.body) {
      return fb
    }
    let nparams = def_param_count(mod, i, types).reinterpret_as_int()
    let locals = local_val_types_for_func(types, mod.func_types[i], fb)
    let candidates : Map[UInt32, ReferenceLocal] = Map([])
    for j in nparams..<locals.length() {
      if valtype_to_ref_info(locals[j]) is Some((false, heap)) {
        candidates[j.reinterpret_as_uint()] = {
          declared: heap,
          inferred: None,
          valid: true,
          initialized: false,
        }
      }
    }
    scan_reference_locals(fb.body, candidates, locals, globals, types, mod)
    let mut refined = false
    for l, slot in candidates {
      if slot.valid && slot.inferred is Some(heap) {
        locals[l.reinterpret_as_int()] = Ref(heap)
        refined = true
      }
    }
    if !refined {
      return fb
    }
    let declarations : Array[ValType] = []
    for j in nparams..<locals.length() {
      declarations.push(locals[j])
    }
    let checked = refine_non_null_seq(fb.body, locals, Set([]))
    let body = wasmgc_opt_seq(checked, locals, globals, types, mod)
    let next = { locals: compress_local_types(declarations), body, }
    if func_body_len(next) < func_body_len(fb) {
      changed = true
      next
    } else {
      fb
    }
  })
  if changed {
    { ..mod, codes, }
  } else {
    mod
  }
}
