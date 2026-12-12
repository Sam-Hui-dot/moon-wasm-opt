///|
priv struct LocalStruct {
  type_idx : UInt32
  fields : Array[ValType]
  used : Array[Bool]
  aliases : Array[UInt32]
  mut covered_reads : Int32
}

///|
// A local is eligible only if all reads through its single-write aliases
// are immediate field accesses
// dominated by its sole write. A candidate lexically inside a block, loop
// arm or handler is visible within that sequence and its descendants.
fn local_structs(
  seq : Array[Instr],
  types : Array[SubType],
  params : UInt32,
) -> Map[UInt32, LocalStruct] {
  let reads : Map[UInt32, Int32] = Map([])
  let writes : Map[UInt32, Int32] = Map([])
  let candidates : Map[UInt32, LocalStruct] = Map([])
  let active : Map[UInt32, LocalStruct] = Map([])
  fn visit(seq : Array[Instr]) -> Unit {
    let introduced : Array[UInt32] = []
    for i, op in seq {
      match op {
        LocalSet(l) | LocalTee(l) => {
          writes[l] = writes.get(l).unwrap_or(0) + 1
          if l >= params &&
            op is LocalSet(_) &&
            i > 0 &&
            seq[i - 1] is StructNew(t) &&
            types.get(t.reinterpret_as_int()) is Some({ comp: Struct(fs), .. }) {
            let fields : Array[ValType] = []
            for field in fs {
              if !field.mutable && field.storage is Val(ty) {
                fields.push(ty)
              }
            }
            if fields.length() == fs.length() && !fields.is_empty() {
              let item = {
                type_idx: t,
                fields,
                used: Array::make(fields.length(), false),
                aliases: [],
                covered_reads: 0,
              }
              candidates[l] = item
              active[l] = item
              introduced.push(l)
            }
          }
        }
        LocalGet(l) => {
          reads[l] = reads.get(l).unwrap_or(0) + 1
          if active.get(l) is Some(item) &&
            seq.get(i + 1) is Some(StructGet(t, f)) &&
            t == item.type_idx &&
            f < item.fields.length().reinterpret_as_uint() {
            item.covered_reads += 1
            item.used[f.reinterpret_as_int()] = true
          } else if active.get(l) is Some(item) &&
            seq.get(i + 1) is Some(LocalSet(dst)) &&
            dst >= params {
            item.aliases.push(dst)
            item.covered_reads += 1
            active[dst] = item
            introduced.push(dst)
          }
        }
        Block(_, body) | Loop(_, body) | TryTable(_, _, body) => visit(body)
        If(_, yes, no) => {
          visit(yes)
          visit(no)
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
  array_defaults : Array[Instr?],
) -> Array[Instr] {
  let out : Array[Instr] = []
  let mut skip = false
  for i, op in seq {
    if skip {
      skip = false
      continue
    }
    let next = seq.get(i + 1)
    match (op, next) {
      (StructNew(_), Some(LocalSet(l))) if slots.get(l) is Some(fields) => {
        // The producers have already run. Pop their values in stack order.
        for f = fields.length() - 1; f >= 0; f = f - 1 {
          match fields[f] {
            Some(slot) => out.push(LocalSet(slot))
            None => out.push(Drop)
          }
        }
        skip = true
      }
      (LocalGet(l), Some(LocalSet(dst))) if slots.contains(l) &&
        slots.contains(dst) => skip = true
      (LocalGet(l), Some(StructGet(_, f))) if slots.get(l) is Some(fields) =>
        if fields[f.reinterpret_as_int()] is Some(slot) {
          out.push(LocalGet(slot))
          skip = true
        }
      (StructNew(t), Some(StructGet(ty, 0U))) if t == ty &&
        trivial.get(t.reinterpret_as_int()) == Some(true) => skip = true
      (ArrayNew(t), _) if out.length() >= 2 &&
        is_pure_single_push(out[out.length() - 1]) &&
        array_defaults.get(t.reinterpret_as_int()) is Some(Some(zero)) &&
        (
          out[out.length() - 2] == zero ||
          (zero is RefNull(_) && out[out.length() - 2] is RefNull(_))
        ) => {
        let length = out.pop().unwrap()
        ignore(out.pop())
        out.push(length)
        out.push(ArrayNewDefault(t))
      }
      (Block(bt, body), _) =>
        out.push(Block(bt, sra_rewrite(body, slots, trivial, array_defaults)))
      (Loop(bt, body), _) =>
        out.push(Loop(bt, sra_rewrite(body, slots, trivial, array_defaults)))
      (TryTable(bt, catches, body), _) =>
        out.push(
          TryTable(
            bt,
            catches,
            sra_rewrite(body, slots, trivial, array_defaults),
          ),
        )
      (If(bt, yes, no), _) =>
        out.push(
          If(
            bt,
            sra_rewrite(yes, slots, trivial, array_defaults),
            sra_rewrite(no, slots, trivial, array_defaults),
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
  let array_defaults = types.map(ty => {
    match ty.comp {
      Array({ storage: Val(v), .. }) => default_const_for_valtype(v)
      Array(_) => Some(I32Const(0))
      _ => None
    }
  })
  let codes = mod.codes.copy()
  let mut changed = false
  for i, fb in mod.codes {
    let params = def_param_count(mod, i, types)
    let eligible = local_structs(fb.body, types, params)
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
    let body = sra_rewrite(fb.body, slots, trivial, array_defaults)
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
