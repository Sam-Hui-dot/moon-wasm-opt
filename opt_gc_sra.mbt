///|
priv struct LocalStruct {
  type_idx : UInt32
  fields : Array[ValType]
  used : Array[Bool]
  aliases : Array[UInt32]
  mut covered_reads : Int32
}

///|
// Track one receiver through a bounded, balanced stack suffix. Other
// instructions (including calls) may run above it. Never follow the value
// through a control edge, an unknown effect or the value side of struct.set.
fn sra_consumer(
  seq : Array[Instr],
  start : Int32,
  mod : WasmModule,
  types : Array[SubType],
) -> Int32 {
  let mut above = 0
  for i in (start + 1)..<seq.length().min(start + 65) {
    let op = seq[i]
    match op {
      // Every accepted definition is fresh or a copy of a fresh object.
      RefAsNonNull if i == start + 1 => continue
      RefI31 if above > 0 => continue
      LocalSet(_) | LocalTee(_) | StructGet(_, _) if above == 0 => return i
      StructSet(_, _) if above == 1 => return i
      _ => ()
    }
    guard compact_stack_effect(op, mod, types) is Some((pops, pushes)) &&
      pops <= above else {
      return -1
    }
    above += pushes - pops
  }
  -1
}

///|
// Count every use, including the stack result of a tee. Only make aliases
// visible at their actual definition and inside its lexical scope. A read
// before that point, on another path or after a catch rejects the whole set.
fn local_structs(
  seq : Array[Instr],
  types : Array[SubType],
  params : UInt32,
  mod : WasmModule,
) -> Map[UInt32, LocalStruct] {
  let reads : Map[UInt32, Int32] = Map([])
  let writes : Map[UInt32, Int32] = Map([])
  let candidates : Map[UInt32, LocalStruct] = Map([])
  let active : Map[UInt32, LocalStruct] = Map([])
  fn visit(seq : Array[Instr]) -> Unit {
    let introduced : Array[UInt32] = []
    let pending : Map[Int32, LocalStruct] = Map([])
    for i, op in seq {
      match op {
        LocalSet(l) | LocalTee(l) => {
          writes[l] = writes.get(l).unwrap_or(0) + 1
          if pending.get(i) is Some(item) {
            active[l] = item
            introduced.push(l)
          } else if l >= params &&
            i > 0 &&
            seq[i - 1] is StructNew(t) &&
            types.get(t.reinterpret_as_int()) is Some({ comp: Struct(fs), .. }) &&
            !fs.is_empty() &&
            fs.iter().all(f => f.storage is Val(_)) {
            let item = {
              type_idx: t,
              fields: fs.map(f => validation_unpack(f.storage)),
              used: Array::make(fs.length(), false),
              aliases: [],
              covered_reads: 0,
            }
            candidates[l] = item
            active[l] = item
            introduced.push(l)
          }
        }
        Block(_, body) | Loop(_, body) | TryTable(_, _, body) => visit(body)
        If(_, yes, no) => {
          visit(yes)
          visit(no)
        }
        _ => ()
      }
      guard op is (LocalGet(l) | LocalTee(l)) else { continue }
      reads[l] = reads.get(l).unwrap_or(0) + 1
      guard active.get(l) is Some(item) else { continue }
      let consumer = sra_consumer(seq, i, mod, types)
      if consumer < 0 {
        continue
      }
      match seq[consumer] {
        StructGet(t, f) | StructSet(t, f) if t == item.type_idx &&
          f < item.fields.length().reinterpret_as_uint() => {
          item.covered_reads += 1
          item.used[f.reinterpret_as_int()] = true
        }
        LocalSet(dst) | LocalTee(dst) if dst >= params => {
          item.aliases.push(dst)
          item.covered_reads += 1
          pending[consumer] = item
        }
        _ => ()
      }
    }
    for l in introduced {
      active.remove(l)
    }
  }
  visit(seq)
  let eligible : Map[UInt32, LocalStruct] = Map([])
  for l, item in candidates {
    if writes[l] != 1 ||
      item.covered_reads <= item.aliases.length() ||
      !item.aliases.iter().all(dst => writes[dst] == 1) {
      continue
    }
    let total = item.aliases.fold(init=reads.get(l).unwrap_or(0), (sum, dst) => {
      sum + reads.get(dst).unwrap_or(0)
    })
    if item.covered_reads == total {
      eligible[l] = item
    }
  }
  eligible
}

///|
fn sra_rewrite(
  seq : Array[Instr],
  slots : Map[UInt32, Array[UInt32?]],
  trivial : Array[Bool],
  mod : WasmModule,
  types : Array[SubType],
) -> Array[Instr] {
  let out : Array[Instr] = []
  let accesses : Map[Int32, Instr] = Map([])
  let mut skip = false
  for i, op in seq {
    if skip {
      skip = false
      continue
    }
    if accesses.get(i) is Some(access) {
      out.push(access)
      continue
    }
    let next = seq.get(i + 1)
    match (op, next) {
      (StructNew(_), Some(LocalSet(l) | LocalTee(l))) if slots.get(l)
        is Some(fields) => {
        // The producers have already run. Pop their values in stack order.
        for f = fields.length() - 1; f >= 0; f = f - 1 {
          match fields[f] {
            Some(slot) => out.push(LocalSet(slot))
            None => out.push(Drop)
          }
        }
        // A tee still has a stack use to rewrite on the next iteration.
        skip = next is Some(LocalSet(_))
      }
      (LocalSet(l), _) if slots.contains(l) => ()
      (LocalGet(l) | LocalTee(l), _) if slots.get(l) is Some(fields) => {
        // Replace the access at the consumer, after any intervening writes.
        // Copies between aliases disappear. They share the same field slots.
        skip = next is Some(RefAsNonNull)
        let consumer = sra_consumer(seq, i, mod, types)
        match seq[consumer] {
          StructGet(_, f) =>
            accesses[consumer] = LocalGet(
              fields[f.reinterpret_as_int()].unwrap(),
            )
          StructSet(_, f) =>
            accesses[consumer] = LocalSet(
              fields[f.reinterpret_as_int()].unwrap(),
            )
          _ => ()
        }
      }
      (StructNew(t), Some(StructGet(ty, 0U))) if t == ty &&
        trivial.get(t.reinterpret_as_int()) == Some(true) => skip = true
      (ArrayNew(t), _) if fold_array_default(out, t, mod, types) => ()
      (Block(bt, body), _) =>
        out.push(Block(bt, sra_rewrite(body, slots, trivial, mod, types)))
      (Loop(bt, body), _) =>
        out.push(Loop(bt, sra_rewrite(body, slots, trivial, mod, types)))
      (TryTable(bt, catches, body), _) =>
        out.push(
          TryTable(bt, catches, sra_rewrite(body, slots, trivial, mod, types)),
        )
      (If(bt, yes, no), _) =>
        out.push(
          If(
            bt,
            sra_rewrite(yes, slots, trivial, mod, types),
            sra_rewrite(no, slots, trivial, mod, types),
          ),
        )
      _ => out.push(op)
    }
  }
  if out == seq {
    seq
  } else {
    out
  }
}

///|
fn pass_local_struct_sra(mod : WasmModule) -> WasmModule {
  let types = mod.flat_types()
  let trivial = types.map(ty => {
    match ty.comp {
      Struct([{ storage: Val(_), mutable: false, }]) => true
      _ => false
    }
  })
  let codes = mod.codes.copy()
  let mut changed = false
  for i, fb in mod.codes {
    let params = def_param_count(mod, i, types)
    let eligible = local_structs(fb.body, types, params, mod)
    let slots : Map[UInt32, Array[UInt32?]] = Map([])
    let mut next_slot = params
    for group in fb.locals {
      next_slot += group.count
    }
    let scalars : Array[ValType] = []
    for l, item in eligible {
      let fields = item.fields.mapi((i, ty) => {
        if !item.used[i] {
          return None
        }
        let slot = next_slot
        next_slot += 1U
        scalars.push(ty)
        Some(slot)
      })
      slots[l] = fields
      for dst in item.aliases {
        slots[dst] = fields
      }
    }
    let body = sra_rewrite(fb.body, slots, trivial, mod, types)
    if physical_equal(body, fb.body) {
      continue
    }
    let next = optimize_func_locals(
      {
        locals: if scalars.is_empty() {
          fb.locals
        } else {
          compress_local_types(expand_local_types(fb.locals) + scalars)
        },
        body,
      },
      params,
    )
    // Body-length LEBs are monotonic. Keep at most neutral bodies here
    // and require a strictly smaller final module after dead type cleanup.
    if func_body_len(next) <= func_body_len(fb) {
      codes[i] = next
      changed = true
    }
  }
  if !changed {
    return mod
  }
  let candidate = pass_module_dce({ ..mod, codes, })
  if encoded_module_size(candidate) >= encoded_module_size(mod) {
    return mod
  }
  validate_module(candidate) catch {
    _ => return mod
  }
  candidate
}
