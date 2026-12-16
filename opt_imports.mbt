///|
// Imports form a prefix of each index space, even when their declarations
// are interleaved. Definitions retain their relative order.
priv struct ImportSpace {
  live : Array[Bool]
  dense : Map[UInt32, UInt32]
  mut removed : UInt32
}

///|
fn ImportSpace::new() -> ImportSpace {
  { live: [], dense: Map([]), removed: 0U, }
}

///|
fn ImportSpace::lookup(self : ImportSpace, i : UInt32) -> UInt32? {
  if i < self.live.length().reinterpret_as_uint() {
    self.dense.get(i)
  } else {
    Some(i - self.removed)
  }
}

///|
fn import_kind(desc : ImportDesc) -> ExportKind {
  match desc {
    Func(_) => Func
    Table(_) => Table
    Mem(_) => Mem
    Global(_) => Global
    Tag(_) => Tag
  }
}

///|
// Traverse the same set of reference sites for marking and rewriting.
// Data/element indices, type indices and branch depths are independent.
fn map_import_uses(
  mod : WasmModule,
  index : (ExportKind, UInt32) -> UInt32,
) -> WasmModule {
  fn mem(a : MemArg) -> MemArg {
    { ..a, mem_idx: index(Mem, a.mem_idx), }
  }
  fn seq(body : Array[Instr]) -> Array[Instr] {
    body.map(op => {
      match op {
        Block(t, b) => Block(t, seq(b))
        Loop(t, b) => Loop(t, seq(b))
        If(t, a, b) => If(t, seq(a), seq(b))
        TryTable(t, cs, b) =>
          TryTable(
            t,
            cs.map(c => {
              match c {
                Catch(i, d) => Catch(index(Tag, i), d)
                CatchRef(i, d) => CatchRef(index(Tag, i), d)
                _ => c
              }
            }),
            seq(b),
          )
        Throw(i) => Throw(index(Tag, i))
        Call(i) => Call(index(Func, i))
        ReturnCall(i) => ReturnCall(index(Func, i))
        RefFunc(i) => RefFunc(index(Func, i))
        CallIndirect(t, i) => CallIndirect(t, index(Table, i))
        ReturnCallIndirect(t, i) => ReturnCallIndirect(t, index(Table, i))
        GlobalGet(i) => GlobalGet(index(Global, i))
        GlobalSet(i) => GlobalSet(index(Global, i))
        TableGet(i) => TableGet(index(Table, i))
        TableSet(i) => TableSet(index(Table, i))
        TableSize(i) => TableSize(index(Table, i))
        TableGrow(i) => TableGrow(index(Table, i))
        TableFill(i) => TableFill(index(Table, i))
        TableInit(e, i) => TableInit(e, index(Table, i))
        TableCopy(a, b) => TableCopy(index(Table, a), index(Table, b))
        MemOp(o, a) => MemOp(o, mem(a))
        SimdMemOp(o, a) => SimdMemOp(o, mem(a))
        SimdMemLaneOp(o, a, l) => SimdMemLaneOp(o, mem(a), l)
        MemorySize(i) => MemorySize(index(Mem, i))
        MemoryGrow(i) => MemoryGrow(index(Mem, i))
        MemoryFill(i) => MemoryFill(index(Mem, i))
        MemoryInit(d, i) => MemoryInit(d, index(Mem, i))
        MemoryCopy(a, b) => MemoryCopy(index(Mem, a), index(Mem, b))
        _ => op
      }
    })
  }
  {
    ..mod,
    codes: mod.codes.map(f => { ..f, body: seq(f.body), }),
    exports: mod.exports.map(e => { ..e, idx: index(e.kind, e.idx), }),
    start_func: mod.start_func.map(i => index(Func, i)),
    tables: mod.tables.map(t => { ..t, init_expr: t.init_expr.map(seq), }),
    globals: mod.globals.map(g => { ..g, init: seq(g.init), }),
    elements: mod.elements.map(e => {
      ..e,
      table_idx: if e.offset is Some(_) {
        index(Table, e.table_idx)
      } else {
        e.table_idx
      },
      offset: e.offset.map(seq),
      func_indices: e.func_indices.map(i => index(Func, i)),
      init_exprs: e.init_exprs.map(seq),
    }),
    datas: mod.datas.map(d => {
      ..d,
      mem_idx: if d.offset is Some(_) {
        index(Mem, d.mem_idx)
      } else {
        d.mem_idx
      },
      offset: d.offset.map(seq),
    }),
  }
}

///|
// Local and label name maps have a function index as their outer key.
fn remap_import_names(
  payload : Bytes,
  space : (ExportKind) -> ImportSpace,
) -> Bytes raise WasmError {
  let r = BinReader::new(payload)
  let out = BinWriter::new()
  while !r.eof() {
    let id = r.read_byte()
    let data = r.read_bytes(r.read_u32().reinterpret_as_int())
    let kind : ExportKind = match id {
      b'\x01' | b'\x02' | b'\x03' => Func
      b'\x05' => Table
      b'\x06' => Mem
      b'\x07' => Global
      b'\x0b' => Tag
      _ => {
        out.write_byte(id)
        out.write_u32(data.length().reinterpret_as_uint())
        out.write_bytes(data)
        continue
      }
    }
    let sub = BinReader::new(data)
    let entries = BinWriter::new()
    let mut kept = 0U
    for _ in 0U..<sub.read_u32() {
      let idx = sub.read_u32()
      let start = sub.pos
      if id == b'\x02' || id == b'\x03' {
        for _ in 0U..<sub.read_u32() {
          ignore(sub.read_u32())
          ignore(sub.read_name())
        }
      } else {
        ignore(sub.read_name())
      }
      if space(kind).lookup(idx) is Some(next) {
        kept += 1U
        entries.write_u32(next)
        entries.write_bytes(data[start:sub.pos].to_owned())
      }
    }
    let section = BinWriter::new()
    section.write_u32(kept)
    section.write_bytes(entries.to_bytes())
    out.write_section(id, section)
  }
  out.to_bytes()
}

///|
// Requires a host that satisfied the original imports. Removing a declaration
// also removes its link-time check and any JS import-object property access.
fn pass_unused_imports(mod : WasmModule) -> WasmModule {
  if mod.imports.is_empty() || !can_renumber(mod, true) {
    return mod
  }
  let funcs = ImportSpace::new()
  let globals = ImportSpace::new()
  let tables = ImportSpace::new()
  let memories = ImportSpace::new()
  let tags = ImportSpace::new()
  fn space(k : ExportKind) -> ImportSpace {
    match k {
      Func => funcs
      Global => globals
      Table => tables
      Mem => memories
      Tag => tags
    }
  }
  let positions = mod.imports.map(imp => {
    let s = space(import_kind(imp.desc))
    let i = s.live.length()
    s.live.push(false)
    (s, i)
  })
  ignore(
    map_import_uses(mod, (k, i) => {
      let live = space(k).live
      if i < live.length().reinterpret_as_uint() {
        live[i.reinterpret_as_int()] = true
      }
      i
    }),
  )
  let imports = []
  for j, imp in mod.imports {
    let (s, i) = positions[j]
    if s.live[i] {
      s.dense[i.reinterpret_as_uint()] = i.reinterpret_as_uint() - s.removed
      imports.push(imp)
    } else {
      s.removed += 1U
    }
  }
  if imports.length() == mod.imports.length() {
    return mod
  }
  let next = map_import_uses(mod, (k, i) => space(k).lookup(i).unwrap_or(i))
  let func_names : Map[UInt32, String] = Map([])
  for i, nm in mod.func_names {
    if funcs.lookup(i) is Some(j) {
      func_names[j] = nm
    }
  }
  let custom_sections = []
  for cs in mod.custom_sections {
    if cs.name == "name" {
      let payload = remap_import_names(cs.payload, space) catch {
        _ => return mod
      }
      custom_sections.push({ ..cs, payload, })
    } else {
      custom_sections.push(cs)
    }
  }
  let reduced = { ..next, imports, func_names, custom_sections, }
  // Dropped descriptors can be the final roots of entire recursive groups.
  let candidate = if funcs.removed +
    tags.removed +
    globals.removed +
    tables.removed >
    0U {
    pass_module_dce(reduced)
  } else {
    reduced
  }
  validate_module(candidate) catch {
    _ => return mod
  }
  candidate
}
