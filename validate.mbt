///|
priv struct ValidationModule {
  types : ValidationTypes
  funcs : Array[UInt32]
  tables : Array[TableType]
  memories : Array[Limits]
  globals : Array[GlobalType]
  tags : Array[UInt32]
  elems : Array[ValType]
  declared_funcs : Map[UInt32, Unit]
  data_count : Int32?
}

///|
/// Decode and statically validate a WebAssembly core binary without instantiating it.
/// Instruction diagnostics for function bodies include the binary byte offset.
pub fn validate_bytes(bytes : Bytes) -> Unit raise WasmError {
  let offsets = []
  let mod = decode_module_with_offsets(bytes, Some(offsets))
  validate_decoded(mod, Some(offsets))
}

///|
/// Validate the static types and structure of an in-memory module.
/// Use validate_bytes to also validate binary encodings and section order.
pub fn validate_module(mod : WasmModule) -> Unit raise WasmError {
  validate_decoded(mod, None)
}

///|
fn validation_index_type(limits : Limits) -> ValType {
  if (limits.flags.to_int() & 4) != 0 {
    I64
  } else {
    I32
  }
}

///|
fn validation_limits(limits : Limits, memory : Bool) -> Unit raise WasmError {
  let bits = limits.flags.to_int()
  let mask = if memory { 7 } else { 5 }
  let has_max = limits.max is Some(_)
  guard (bits & mask) == bits && ((bits & 1) != 0) == has_max else {
    raise InvalidInput("invalid limits flags \{bits}")
  }
  guard (bits & 2) == 0 || has_max else {
    raise InvalidInput("shared memory requires a maximum")
  }
  let maximum = if memory {
    if validation_index_type(limits) == I64 {
      0x1_0000_0000_0000UL
    } else {
      65536UL
    }
  } else if validation_index_type(limits) == I64 {
    0xFFFF_FFFF_FFFF_FFFFUL
  } else {
    0xFFFF_FFFFUL
  }
  guard limits.min <= maximum else {
    raise InvalidInput("minimum size \{limits.min} exceeds limit \{maximum}")
  }
  if limits.max is Some(max) {
    guard limits.min <= max && max <= maximum else {
      raise InvalidInput("maximum \{max} is outside \{limits.min}..\{maximum}")
    }
  }
}

///|
fn ValidationModule::add_table(
  self : ValidationModule,
  table : TableType,
  imported : Bool,
) -> Unit raise WasmError {
  self.types.check_val(table.elem_type)
  guard validation_ref(table.elem_type) is Some(_) else {
    raise InvalidInput("table element type must be a reference")
  }
  validation_limits(table.limits, false)
  match table.init_expr {
    Some(_) if imported =>
      raise InvalidInput("imported table has an initializer")
    Some(expr) => validation_const(self, expr, table.elem_type)
    None =>
      if !imported && !validation_defaultable(table.elem_type) {
        raise InvalidInput("non-nullable table requires an initializer")
      }
  }
  self.tables.push(table)
}

///|
fn ValidationModule::add_tag(
  self : ValidationModule,
  tag : TagType,
) -> Unit raise WasmError {
  guard tag.attr == b'\x00' else {
    raise InvalidInput("invalid tag attribute \{tag.attr.to_int()}")
  }
  let (_, results) = self.types.func(tag.type_idx)
  guard results.is_empty() else {
    raise InvalidInput("tag type must have no results")
  }
  self.tags.push(tag.type_idx)
}

///|
fn ValidationModule::add_import(
  self : ValidationModule,
  desc : ImportDesc,
) -> Unit raise WasmError {
  match desc {
    Func(idx) => {
      ignore(self.types.func(idx))
      self.funcs.push(idx)
    }
    Table(table) => self.add_table(table, true)
    Mem(limits) => {
      validation_limits(limits, true)
      self.memories.push(limits)
    }
    Global(global) => {
      self.types.check_val(global.val_type)
      self.globals.push(global)
    }
    Tag(tag) => self.add_tag(tag)
  }
}

///|
fn ValidationModule::add_export(
  self : ValidationModule,
  entry : Export,
  names : Map[String, Unit],
) -> Unit raise WasmError {
  guard names.get(entry.name) is None else {
    raise InvalidInput("duplicate export name \{entry.name}")
  }
  names[entry.name] = ()
  let idx = entry.idx
  match entry.kind {
    Func => {
      ignore(validation_at(self.funcs, idx, "function"))
      self.declared_funcs[idx] = ()
    }
    Table => ignore(validation_at(self.tables, idx, "table"))
    Mem => ignore(validation_at(self.memories, idx, "memory"))
    Global => ignore(validation_at(self.globals, idx, "global"))
    Tag => ignore(validation_at(self.tags, idx, "tag"))
  }
}

///|
fn ValidationModule::add_elem(
  self : ValidationModule,
  elem : ElemSegment,
) -> Unit raise WasmError {
  guard elem.flags <= 7U && elem.elem_kind == b'\x00' else {
    raise InvalidInput("invalid element segment encoding")
  }
  let uses_exprs = (elem.flags & 4U) != 0U
  let active = (elem.flags & 1U) == 0U
  let explicit_table = elem.flags == 2U || elem.flags == 6U
  guard explicit_table || elem.table_idx == 0U else {
    raise InvalidInput("unexpected element table index")
  }
  let ty = match elem.ref_type {
    Some(ty) if elem.flags >= 5U => ty
    None if !uses_exprs => Ref(Abstract(b'\x70'))
    None if elem.flags == 4U => ShortRef(b'\x70')
    _ => raise InvalidInput("unexpected element segment reference type")
  }
  self.types.check_val(ty)
  guard validation_ref(ty) is Some(_) else {
    raise InvalidInput("element segment type must be a reference")
  }
  match elem.offset {
    Some(offset) if active => {
      let table = validation_at(self.tables, elem.table_idx, "table")
      self.types.require(ty, table.elem_type)
      validation_const(self, offset, validation_index_type(table.limits))
    }
    None if !active => ()
    _ => raise InvalidInput("unexpected element segment offset")
  }
  if uses_exprs {
    guard elem.func_indices.is_empty() else {
      raise InvalidInput("unexpected element function indices")
    }
    for expr in elem.init_exprs {
      validation_const(self, expr, ty)
    }
  } else {
    guard elem.init_exprs.is_empty() else {
      raise InvalidInput("unexpected element initializer expressions")
    }
    for idx in elem.func_indices {
      ignore(validation_at(self.funcs, idx, "function"))
      self.declared_funcs[idx] = ()
    }
  }
  self.elems.push(ty)
}

///|
fn ValidationModule::check_data(
  self : ValidationModule,
  data : DataSegment,
) -> Unit raise WasmError {
  guard data.flags <= 2U && (data.flags == 2U || data.mem_idx == 0U) else {
    raise InvalidInput("invalid data segment encoding")
  }
  match data.offset {
    Some(offset) if data.flags != 1U => {
      let mem = validation_at(self.memories, data.mem_idx, "memory")
      validation_const(self, offset, validation_index_type(mem))
    }
    None if data.flags == 1U => ()
    _ => raise InvalidInput("unexpected data segment offset")
  }
}

///|
fn validate_decoded(
  mod : WasmModule,
  code_offsets : Array[Array[InstructionLocation]]?,
  // Internal only: callers may append definitions, but must preserve the
  // entire old index space, signatures and declarations of retained bodies.
  unchanged_from~ : Array[FuncBody] = [],
) -> Unit raise WasmError {
  guard mod.func_types.length() == mod.codes.length() else {
    raise InvalidInput("function and code section counts differ")
  }
  let ctx : ValidationModule = {
    types: ValidationTypes::new(mod.type_groups),
    funcs: [],
    tables: [],
    memories: [],
    globals: [],
    tags: [],
    elems: [],
    declared_funcs: Map([]),
    data_count: if mod.has_data_count {
      Some(mod.datas.length())
    } else {
      None
    },
  }
  for i, entry in mod.imports {
    ctx.add_import(entry.desc) catch {
      e =>
        raise InvalidInput("import section, import \{i}: \{error_message(e)}")
    }
  }
  let imported_funcs = ctx.funcs.length()
  for i, idx in mod.func_types {
    ignore(ctx.types.func(idx)) catch {
      e =>
        raise InvalidInput(
          "function section, function \{imported_funcs + i}: \{error_message(e)}",
        )
    }
    ctx.funcs.push(idx)
  }
  for i, table in mod.tables {
    ctx.add_table(table, false) catch {
      e => raise InvalidInput("table section, table \{i}: \{error_message(e)}")
    }
  }
  for i, mem in mod.memories {
    validation_limits(mem, true) catch {
      e =>
        raise InvalidInput("memory section, memory \{i}: \{error_message(e)}")
    }
    ctx.memories.push(mem)
  }
  for i, tag in mod.tags {
    ctx.add_tag(tag) catch {
      e => raise InvalidInput("tag section, tag \{i}: \{error_message(e)}")
    }
  }
  for i, global in mod.globals {
    try {
      ctx.types.check_val(global.global_type.val_type)
      validation_const(ctx, global.init, global.global_type.val_type)
    } catch {
      e =>
        raise InvalidInput(
          "global section, global \{ctx.globals.length()} (definition \{i}): \{error_message(e)}",
        )
    }
    ctx.globals.push(global.global_type)
  }
  let names : Map[String, Unit] = Map([])
  for i, entry in mod.exports {
    ctx.add_export(entry, names) catch {
      e =>
        raise InvalidInput("export section, export \{i}: \{error_message(e)}")
    }
  }
  if mod.start_func is Some(idx) {
    try {
      let (params, results) = ctx.types.func(
        validation_at(ctx.funcs, idx, "function"),
      )
      guard params.is_empty() && results.is_empty() else {
        raise InvalidInput("start function must have type [] -> []")
      }
    } catch {
      e =>
        raise InvalidInput(
          "start section, function \{idx}: \{error_message(e)}",
        )
    }
  }
  for i, elem in mod.elements {
    ctx.add_elem(elem) catch {
      e =>
        raise InvalidInput("element section, segment \{i}: \{error_message(e)}")
    }
  }
  for i, data in mod.datas {
    ctx.check_data(data) catch {
      e => raise InvalidInput("data section, segment \{i}: \{error_message(e)}")
    }
  }
  for i, code in mod.codes {
    if i < unchanged_from.length() && physical_equal(code, unchanged_from[i]) {
      continue
    }
    let offsets = match code_offsets {
      Some(all) => all.get(i)
      None => None
    }
    validate_function(ctx, mod.func_types[i], code, offsets) catch {
      e =>
        raise InvalidInput(
          "code section, function \{imported_funcs + i}: \{error_message(e)}",
        )
    }
  }
}
