///|
// Factor repeated long LEB literals into private immutable globals. Only
// rewrite executable code, never constant expressions. Run after propagation.
fn pass_pool_integers(mod : WasmModule) -> WasmModule {
  let base = mod.imported_global_count() +
    mod.globals.length().reinterpret_as_uint()
  let min_width = uleb128_u32_len(base)
  let counts : Map[(Bool, Int64), Int32] = Map([])
  fn count(key : (Bool, Int64)) -> Unit {
    counts[key] = counts.get(key).unwrap_or(0) + 1
  }
  fn scan(body : Array[Instr]) -> Unit {
    for op in body {
      match op {
        I32Const(n) if sleb32_len(n) > min_width => count((true, n.to_int64()))
        I64Const(n) if sleb64_len(n) > min_width => count((false, n))
        Block(_, b) | Loop(_, b) | TryTable(_, _, b) => scan(b)
        If(_, a, b) => {
          scan(a)
          scan(b)
        }
        _ => ()
      }
    }
  }
  for fb in mod.codes {
    scan(fb.body)
  }
  // More frequent constants benefit most from the remaining short slots.
  let keys = counts.keys().to_array()
  keys.sort_by((a, b) => counts[b].compare(counts[a]))
  let pool : Map[(Bool, Int64), UInt32] = Map([])
  let globals = mod.globals.copy()
  for key in keys {
    let (small, n) = key
    let literal : Instr = if small { I32Const(n.to_int()) } else { I64Const(n) }
    let width = instr_encoded_size(literal)
    let idx = base + pool.length().reinterpret_as_uint()
    if counts[key] * (width - 1 - uleb128_u32_len(idx)) > width + 3 {
      pool[key] = idx
      globals.push({
        global_type: {
          val_type: if small {
            I32
          } else {
            I64
          },
          mutable: false,
        },
        init: [literal],
      })
    }
  }
  if pool.is_empty() {
    return mod
  }
  fn rewrite(body : Array[Instr]) -> Array[Instr] {
    let mut out : Array[Instr]? = None
    for i, op in body {
      let next : Instr = match op {
        I32Const(n) if sleb32_len(n) > min_width &&
          pool.get((true, n.to_int64())) is Some(x) => GlobalGet(x)
        I64Const(n) if sleb64_len(n) > min_width &&
          pool.get((false, n)) is Some(x) => GlobalGet(x)
        Block(t, b) => {
          let nb = rewrite(b)
          if physical_equal(b, nb) {
            continue
          }
          Block(t, nb)
        }
        Loop(t, b) => {
          let nb = rewrite(b)
          if physical_equal(b, nb) {
            continue
          }
          Loop(t, nb)
        }
        If(t, a, b) => {
          let na = rewrite(a)
          let nb = rewrite(b)
          if physical_equal(a, na) && physical_equal(b, nb) {
            continue
          }
          If(t, na, nb)
        }
        TryTable(t, cs, b) => {
          let nb = rewrite(b)
          if physical_equal(b, nb) {
            continue
          }
          TryTable(t, cs, nb)
        }
        _ => continue
      }
      if out is None {
        out = Some(body.copy())
      }
      out.unwrap()[i] = next
    }
    out.unwrap_or(body)
  }
  // Each replacement reads a fresh immutable global initialized by the
  // exact same typed literal. No old index or constant expression changes.
  let codes = mod.codes.map(f => {
    let body = rewrite(f.body)
    if physical_equal(body, f.body) {
      f
    } else {
      { ..f, body, }
    }
  })
  { ..mod, globals, codes, }
}
