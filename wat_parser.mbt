///|
priv struct WatDecl {
  kind : String
  pos : WatPos
  items : Array[WatNode]
  from : (String, String)?
  exports : Array[String]
  index : UInt32
}

///|
fn wat_declaration(node : WatNode, ctx : WatContext) -> WatDecl raise WatError {
  let outer = WatCursor::new(node.list(), node.pos)
  let mut kind = outer.take().word()
  let mut from = None
  let c = if kind == "import" {
    from = Some((outer.take().name(), outer.take().name()))
    let desc = outer.take()
    outer.end()
    let c = WatCursor::new(desc.list(), desc.pos)
    kind = c.take().word()
    c
  } else {
    outer
  }
  let name = c.id()
  let exports = []
  if from is None {
    while c.take_group("export") is Some(e) {
      exports.push(e.take().name())
      e.end()
    }
    if c.take_group("import") is Some(i) {
      from = Some((i.take().name(), i.take().name()))
      i.end()
    }
  }
  let index = ctx.space(kind, node.pos).bind(name)
  let items = c.items[c.next:].to_owned()
  // Inline tables/memories introduce segment indices in source order.
  for item in items {
    if kind == "table" && item.head() == "elem" {
      ignore(ctx.elems.bind(None))
    }
    if kind == "memory" && item.head() == "data" {
      ignore(ctx.datas.bind(None))
    }
  }
  { kind, pos: node.pos, items, from, exports, index, }
}

///|
fn wat_limits(c : WatCursor) -> Limits raise WatError {
  let wide = c.take_word("i64")
  ignore(!wide && c.take_word("i32"))
  let width = if wide { 64 } else { 32 }
  let min = c.take().int_bits(width, false)
  let max = if wat_index_ahead(c) {
    Some(c.take().int_bits(width, false))
  } else {
    None
  }
  let shared = c.take_word("shared")
  let flags = (if wide { 4 } else { 0 }) |
    (if max is Some(_) { 1 } else { 0 }) |
    (if shared { 2 } else { 0 })
  { min, max, flags: flags.to_byte(), }
}

///|
fn wat_inline_limits(count : UInt64, wide : Bool) -> Limits {
  { min: count, max: Some(count), flags: if wide { b'\x05' } else { b'\x01' }, }
}

///|
fn wat_join_strings(c : WatCursor) -> Bytes raise WatError {
  let b = @buffer.Buffer()
  while c.peek() is Some(_) {
    let raw = c.take().bytes()
    b.write_bytesview(raw[:])
  }
  b.to_bytes()
}

///|
fn wat_offset(expr : WatExpr, node : WatNode) -> Array[Instr] raise WatError {
  if node.head() == "offset" {
    let c = { items: node.list(), pos: node.pos, next: 1, }
    expr.instructions(c)
  } else {
    let c = WatCursor::new([node], node.pos)
    expr.instructions(c)
  }
}

///|
fn WatContext::parse_data(
  self : WatContext,
  c : WatCursor,
) -> DataSegment raise WatError {
  let mem = if c.take_group("memory") is Some(desc) {
    let idx = self.memories.resolve(desc.take())
    desc.end()
    Some(idx)
  } else {
    None
  }
  let offset = if c.peek() is Some({ form: List(_), .. }) {
    Some(wat_offset(WatExpr::new(self), c.take()))
  } else {
    None
  }
  guard mem is None || offset is Some(_) else {
    c.here().fail("expected data offset")
  }
  let flags = if offset is None { 1U } else if mem is Some(_) { 2U } else { 0U }
  { flags, mem_idx: mem.unwrap_or(0U), offset, data: wat_join_strings(c), }
}

///|
fn WatContext::elem_items(
  self : WatContext,
  c : WatCursor,
  table : UInt32?,
  offset : Array[Instr]?,
  declared : Bool,
  inline_type : ValType?,
) -> ElemSegment raise WatError {
  let funcs = []
  let inits = []
  let mut ref_type = None
  let bare_indices = wat_index_ahead(c)
  let func_marker = c.take_word("func")
  if func_marker ||
    bare_indices ||
    (
      c.peek() is None &&
      (inline_type is Some(_) || (offset is Some(_) && table is None))
    ) {
    let typed = inline_type is Some(ty) &&
      wat_normalize_val(ty) != RefNull(Abstract(b'\x70'))
    if typed {
      ref_type = inline_type
    }
    while c.peek() is Some(_) {
      let idx = self.funcs.resolve(c.take())
      if typed {
        inits.push([RefFunc(idx)])
      } else {
        funcs.push(idx)
      }
    }
  } else {
    guard c.peek() is Some(_) else {
      c.here().fail("expected element payload type")
    }
    ref_type = if inline_type is Some(ty) {
      Some(ty)
    } else if c.peek() is Some(node) &&
      (node.form is Word(_) || node.head() == "ref") {
      Some(self.ref_value(c.take()))
    } else {
      Some(ShortRef(b'\x70'))
    }
    let expr = WatExpr::new(self)
    while c.peek() is Some(_) {
      let item = c.take()
      let inside = if item.head() == "item" {
        let item_cursor = { items: item.list(), pos: item.pos, next: 1, }
        expr.instructions(item_cursor)
      } else {
        expr.instructions(WatCursor::new([item], item.pos))
      }
      inits.push(inside)
    }
  }
  let uses_exprs = ref_type is Some(_)
  let flags = if offset is Some(_) {
    if table.unwrap_or(0U) != 0U ||
      table is Some(_) ||
      (uses_exprs && ref_type != Some(ShortRef(b'\x70'))) {
      if uses_exprs {
        6U
      } else {
        2U
      }
    } else if uses_exprs {
      4U
    } else {
      0U
    }
  } else if declared {
    if uses_exprs {
      7U
    } else {
      3U
    }
  } else if uses_exprs {
    5U
  } else {
    1U
  }
  {
    flags,
    table_idx: table.unwrap_or(0U),
    offset,
    elem_kind: b'\x00',
    ref_type: if flags >= 5U {
      ref_type
    } else {
      None
    },
    func_indices: funcs,
    init_exprs: inits,
  }
}

///|
fn WatContext::parse_elem(
  self : WatContext,
  c : WatCursor,
) -> ElemSegment raise WatError {
  let declared = c.take_word("declare")
  let table = if c.take_group("table") is Some(t) {
    let idx = self.tables.resolve(t.take())
    t.end()
    Some(idx)
  } else {
    None
  }
  let offset = if !declared &&
    c.peek() is Some(node) &&
    node.form is List(_) &&
    node.head() != "ref" {
    Some(wat_offset(WatExpr::new(self), c.take()))
  } else {
    None
  }
  guard table is None || offset is Some(_) else {
    c.here().fail("expected element offset")
  }
  self.elem_items(c, table, offset, declared, None)
}

///|
fn wat_export_kind(kind : String, pos : WatPos) -> ExportKind raise WatError {
  match kind {
    "func" => Func
    "table" => Table
    "memory" => Mem
    "tag" => Tag
    "global" => Global
    _ => pos.fail("expected an export kind")
  }
}

///|
fn WatContext::parse_export(
  self : WatContext,
  c : WatCursor,
) -> Export raise WatError {
  let name = c.take().name()
  let node = c.take()
  let desc = WatCursor::new(node.list(), node.pos)
  let label = desc.take().word()
  let kind = wat_export_kind(label, node.pos)
  let idx = self.space(label, node.pos).resolve(desc.take())
  desc.end()
  c.end()
  { name, kind, idx, }
}

///|
fn wat_blank_module(groups : Array[RecGroup]) -> WasmModule {
  {
    type_groups: groups,
    imports: [],
    func_types: [],
    tables: [],
    memories: [],
    tags: [],
    globals: [],
    exports: [],
    start_func: None,
    elements: [],
    has_data_count: false,
    codes: [],
    datas: [],
    custom_sections: [],
    module_name: "",
    func_names: Map([]),
  }
}

///|
fn wat_parse_func(
  ctx : WatContext,
  decl : WatDecl,
  c : WatCursor,
  mod : WasmModule,
) -> ImportDesc raise WatError {
  let sig = ctx.signature(c, true, true)
  let (idx, param_count) = ctx.type_use(sig, c.pos)
  let expr = WatExpr::new(ctx)
  for i in 0..<param_count {
    ignore(expr.locals.bind(sig.names.get(i).unwrap_or(None)))
  }
  if decl.from is None {
    let locals : Array[LocalGroup] = []
    while c.take_group("local") is Some(group) {
      let values = []
      let names = []
      ctx.bindings(group, true, values, names)
      for i, val_type in values {
        ignore(expr.locals.bind(names[i]))
        locals.push({ count: 1U, val_type, })
      }
    }
    mod.func_types.push(idx)
    mod.codes.push({ locals, body: expr.instructions(c), })
  }
  Func(idx)
}

///|
fn wat_parse_table(
  ctx : WatContext,
  decl : WatDecl,
  c : WatCursor,
  mod : WasmModule,
) -> ImportDesc raise WatError {
  // The table abbreviation may contain an explicit address width before reftype.
  let saved = c.next
  let wide = c.take_word("i64")
  ignore(!wide && c.take_word("i32"))
  if !wat_index_ahead(c) && decl.from is None {
    let elem_type = ctx.ref_value(c.take())
    guard c.take_group("elem") is Some(items) else {
      c.here().fail("expected inline elem")
    }
    let offset : Instr = if wide { I64Const(0L) } else { I32Const(0) }
    let elem = ctx.elem_items(
      items,
      Some(decl.index),
      Some([offset]),
      false,
      Some(elem_type),
    )
    let size = (elem.func_indices.length() + elem.init_exprs.length()).to_uint64()
    mod.elements.push(elem)
    let table = {
      elem_type,
      limits: wat_inline_limits(size, wide),
      init_expr: None,
    }
    mod.tables.push(table)
    return Table(table)
  }
  c.next = saved
  let limits = wat_limits(c)
  let elem_type = ctx.ref_value(c.take())
  let init_expr = if decl.from is None && c.peek() is Some(_) {
    Some(WatExpr::new(ctx).instructions(c))
  } else {
    None
  }
  let table = { elem_type, limits, init_expr, }
  if decl.from is None {
    mod.tables.push(table)
  }
  Table(table)
}

///|
fn wat_parse_memory(
  decl : WatDecl,
  c : WatCursor,
  mod : WasmModule,
) -> ImportDesc raise WatError {
  let saved = c.next
  let wide = c.take_word("i64")
  ignore(!wide && c.take_word("i32"))
  let limits = if decl.from is None && c.take_group("data") is Some(segment) {
    let data = wat_join_strings(segment)
    let offset : Instr = if wide { I64Const(0L) } else { I32Const(0) }
    mod.datas.push({
      flags: 2U,
      mem_idx: decl.index,
      offset: Some([offset]),
      data,
    })
    wat_inline_limits((data.length().to_uint64() + 65535UL) / 65536UL, wide)
  } else {
    c.next = saved
    wat_limits(c)
  }
  if decl.from is None {
    mod.memories.push(limits)
  }
  Mem(limits)
}

///|
fn wat_parse_decl(
  ctx : WatContext,
  decl : WatDecl,
  mod : WasmModule,
) -> Unit raise WatError {
  let c = WatCursor::new(decl.items, decl.pos)
  let desc : ImportDesc = match decl.kind {
    "func" => wat_parse_func(ctx, decl, c, mod)
    "table" => wat_parse_table(ctx, decl, c, mod)
    "memory" => wat_parse_memory(decl, c, mod)
    "tag" => {
      let sig = ctx.signature(c, true, false)
      let (type_idx, _) = ctx.type_use(sig, c.pos)
      let tag = { attr: b'\x00', type_idx, }
      if decl.from is None {
        mod.tags.push(tag)
      }
      Tag(tag)
    }
    "global" => {
      let global_type = ctx.globalsig(c.take())
      if decl.from is None {
        guard c.peek() is Some(_) else {
          c.here().fail("expected global initializer")
        }
        mod.globals.push({
          global_type,
          init: WatExpr::new(ctx).instructions(c),
        })
      }
      Global(global_type)
    }
    _ => decl.pos.fail("invalid external declaration")
  }
  c.end()
  if decl.from is Some((mod_name, field_name)) {
    mod.imports.push({ mod_name, field_name, desc, })
  }
  for name in decl.exports {
    mod.exports.push({
      name,
      kind: wat_export_kind(decl.kind, decl.pos),
      idx: decl.index,
    })
  }
}

///|
fn wat_declares_types(
  ctx : WatContext,
  fields : Array[WatNode],
) -> Unit raise WatError {
  let groups : Array[(Bool, Array[WatNode], WatPos)] = []
  for item in fields {
    match item.head() {
      "type" => groups.push((false, [item], item.pos))
      "rec" => groups.push((true, item.list()[1:].to_owned(), item.pos))
      _ => ()
    }
  }
  for (_, group, _) in groups {
    for field in group {
      guard field.head() == "type" else {
        field.pos.fail("expected a type declaration")
      }
      let c = { items: field.list(), pos: field.pos, next: 1, }
      ignore(ctx.types.bind(c.id()))
    }
  }
  for (explicit_rec, group, _) in groups {
    let subtypes = []
    for field in group {
      let c = { items: field.list(), pos: field.pos, next: 1, }
      let ty = ctx.type_decl(c, ctx.flat.length().reinterpret_as_uint())
      subtypes.push(ty)
      ctx.flat.push(ty)
    }
    ctx.groups.push({ explicit_rec, subtypes, })
  }
}

///|
fn wat_custom_position(node : WatNode) -> Byte raise WatError {
  let c = WatCursor::new(node.list(), node.pos)
  if c.take_word("before") {
    let section = c.take().word()
    c.end()
    match section {
      "first" | "type" => b'\x00'
      "import" => b'\x01'
      "func" => b'\x02'
      "table" => b'\x03'
      "memory" => b'\x04'
      "tag" => b'\x05'
      "global" => b'\x0D'
      "export" => b'\x06'
      "start" => b'\x07'
      "elem" => b'\x08'
      "code" => b'\x0C'
      "data" => b'\x0A'
      _ => node.pos.fail("unknown custom section placement")
    }
  } else {
    guard c.take_word("after") else {
      node.pos.fail("expected before or after")
    }
    let section = c.take().word()
    c.end()
    match section {
      "type" => b'\x01'
      "import" => b'\x02'
      "func" => b'\x03'
      "table" => b'\x04'
      "memory" => b'\x05'
      "tag" => b'\x0D'
      "global" => b'\x06'
      "export" => b'\x07'
      "start" => b'\x08'
      "elem" => b'\x09'
      "code" => b'\x0A'
      "data" | "last" => b'\x0B'
      _ => node.pos.fail("unknown custom section placement")
    }
  }
}

///|
fn wat_parse_fields(fields : Array[WatNode]) -> WasmModule raise WatError {
  let ctx = WatContext::new()
  wat_declares_types(ctx, fields)
  let mod = wat_blank_module(ctx.groups)
  let decls : Map[Int32, WatDecl] = Map([])
  let mut defined = false
  for i, field in fields {
    match field.head() {
      "type" | "rec" | "export" | "start" | "@custom" => ()
      "data" | "elem" => {
        let c = { items: field.list(), pos: field.pos, next: 1, }
        ignore(ctx.space(field.head(), field.pos).bind(c.id()))
      }
      _ => {
        let decl = wat_declaration(field, ctx)
        guard !defined || decl.from is None else {
          field.pos.fail("import follows a definition")
        }
        if decl.from is None {
          defined = true
        }
        decls[i] = decl
      }
    }
  }
  let mut start_func = None
  for i, field in fields {
    if decls.get(i) is Some(decl) {
      wat_parse_decl(ctx, decl, mod)
      continue
    }
    let kind = field.head()
    let c = { items: field.list(), pos: field.pos, next: 1, }
    match kind {
      "type" | "rec" => ()
      "export" => mod.exports.push(ctx.parse_export(c))
      "start" => {
        guard start_func is None else {
          field.pos.fail("duplicate start declaration")
        }
        start_func = Some(ctx.funcs.resolve(c.take()))
        c.end()
      }
      "data" => {
        ignore(c.id())
        mod.datas.push(ctx.parse_data(c))
      }
      "elem" => {
        ignore(c.id())
        mod.elements.push(ctx.parse_elem(c))
      }
      "@custom" => {
        let name = c.take().name()
        let after_section = if c.peek() is Some(placement) &&
          placement.form is List(_) {
          ignore(c.take())
          wat_custom_position(placement)
        } else {
          b'\x0B'
        }
        let payload = wat_join_strings(c)
        mod.custom_sections.push({ name, payload, after_section, })
      }
      _ => field.pos.fail("unknown module field \{kind}")
    }
  }
  { ..mod, start_func, has_data_count: ctx.data_count, }
}

///|
/// Parse a UTF-8 WAT core module. Static type checking is a separate operation.
pub fn parse_wat_module_bytes(bytes : Bytes) -> WasmModule raise WatError {
  let (nodes, eof) = wat_lex(bytes)
  if nodes.get(0) is Some(node) && node.head() == "module" {
    guard nodes.length() == 1 else {
      nodes[1].pos.fail("expected a single module")
    }
    let c = { items: node.list(), pos: node.pos, next: 1, }
    let id = c.id()
    let mod = wat_parse_fields(c.items[c.next:].to_owned())
    if id is Some(name) {
      { ..mod, module_name: name.word(), }
    } else {
      mod
    }
  } else {
    if nodes.get(0) is Some(node) && node.form is Word(_) {
      eof.fail("expected a module")
    }
    wat_parse_fields(nodes)
  }
}

///|
/// Parse a WAT core module from a MoonBit string.
pub fn parse_wat_module(source : String) -> WasmModule raise WatError {
  parse_wat_module_bytes(encode_utf8(source))
}

///|
/// Assemble WAT to a WebAssembly binary.
pub fn wat_to_wasm(source : String) -> Bytes raise WatError {
  encode_module(parse_wat_module(source))
}
