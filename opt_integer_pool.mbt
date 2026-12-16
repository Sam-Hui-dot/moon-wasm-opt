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
    body.map(op => {
      match op {
        I32Const(n) if pool.get((true, n.to_int64())) is Some(i) => GlobalGet(i)
        I64Const(n) if pool.get((false, n)) is Some(i) => GlobalGet(i)
        Block(t, b) => Block(t, rewrite(b))
        Loop(t, b) => Loop(t, rewrite(b))
        If(t, a, b) => If(t, rewrite(a), rewrite(b))
        TryTable(t, cs, b) => TryTable(t, cs, rewrite(b))
        _ => op
      }
    })
  }
  let codes = mod.codes.map(f => { ..f, body: rewrite(f.body), })
  let candidate = { ..mod, globals, codes, }
  validate_module(candidate) catch {
    _ => return mod
  }
  candidate
}
