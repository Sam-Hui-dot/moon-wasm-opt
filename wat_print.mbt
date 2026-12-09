///|
fn wat_quote(raw : Bytes) -> String {
  let out = StringBuilder()
  out.write_char('"')
  let hex = "0123456789abcdef".to_array()
  for b in raw {
    let n = b.to_int()
    if n >= 32 && n < 127 && n != 34 && n != 92 {
      out.write_char(n.unsafe_to_char())
    } else {
      out.write_char('\\')
      out.write_char(hex[n / 16])
      out.write_char(hex[n % 16])
    }
  }
  out.write_char('"')
  out.to_string()
}

///|
fn wat_quote_name(name : String) -> String {
  wat_quote(encode_utf8(name))
}

///|
fn wat_print_field(field : FieldType) -> String {
  let storage = match field.storage {
    I8 => "i8"
    I16 => "i16"
    Val(ty) => format_val_type(ty)
  }
  if field.mutable {
    "(mut \{storage})"
  } else {
    storage
  }
}

///|
fn wat_print_values(keyword : String, types : Array[ValType]) -> String {
  if types.is_empty() {
    ""
  } else {
    " (\{keyword} \{types.map(format_val_type).join(" ")})"
  }
}

///|
fn wat_print_subtype(ty : SubType) -> String {
  let inner = match ty.comp {
    Func(params, results) =>
      "(func\{wat_print_values("param", params)}\{wat_print_values("result", results)})"
    Struct(fields) => {
      let entries = fields
        .map(field => " (field \{wat_print_field(field)})")
        .join("")
      "(struct\{entries})"
    }
    Array(field) => "(array \{wat_print_field(field)})"
  }
  if !ty.explicit_sub && ty.is_final && ty.supers.is_empty() {
    inner
  } else {
    let final_ = if ty.is_final { " final" } else { "" }
    let supers = ty.supers.map(idx => " \{idx}").join("")
    "(sub\{final_}\{supers} \{inner})"
  }
}

///|
fn wat_print_limits(lim : Limits) -> String {
  let wide = if (lim.flags.to_int() & 4) != 0 { "i64 " } else { "" }
  let max = match lim.max {
    Some(max) => " \{max}"
    None => ""
  }
  let shared = if (lim.flags.to_int() & 2) != 0 { " shared" } else { "" }
  "\{wide}\{lim.min}\{max}\{shared}"
}

///|
fn wat_print_global(ty : GlobalType) -> String {
  let text = format_val_type(ty.val_type)
  if ty.mutable {
    "(mut \{text})"
  } else {
    text
  }
}

///|
fn wat_print_import(desc : ImportDesc) -> String {
  match desc {
    Func(t) => "(func (type \{t}))"
    Table(t) =>
      "(table \{wat_print_limits(t.limits)} \{format_val_type(t.elem_type)})"
    Mem(lim) => "(memory \{wat_print_limits(lim)})"
    Global(g) => "(global \{wat_print_global(g)})"
    Tag(tag) => "(tag (type \{tag.type_idx}))"
  }
}

///|
fn wat_print_expression(
  out : StringBuilder,
  head : String,
  body : Array[Instr],
  depth : Int32,
) -> Unit {
  let pad = indent_str(depth)
  out.write_string("\{pad}(\{head}\n")
  write_wat_instrs(out, body, depth + 1)
  out.write_string("\{pad})\n")
}

///|
fn wat_print_element(out : StringBuilder, elem : ElemSegment) -> Unit {
  out.write_string("  (elem")
  if elem.flags == 3U || elem.flags == 7U {
    out.write_string(" declare")
  }
  if elem.flags == 2U || elem.flags == 6U {
    out.write_string(" (table \{elem.table_idx})")
  }
  if elem.offset is Some(body) {
    out.write_char('\n')
    wat_print_expression(out, "offset", body, 2)
    out.write_string("   ")
  }
  if (elem.flags & 4U) != 0U {
    let ty = elem.ref_type.unwrap_or(ShortRef(b'\x70'))
    out.write_string(" \{format_val_type(ty)}\n")
    for body in elem.init_exprs {
      wat_print_expression(out, "item", body, 2)
    }
    out.write_string("  )\n")
  } else {
    out.write_string(" func")
    for idx in elem.func_indices {
      out.write_string(" \{idx}")
    }
    out.write_string(")\n")
  }
}

///|
/// Print a core module as standalone, reassemblable WAT.
pub fn print_wat_module(mod : WasmModule) -> String raise WasmError {
  validate_module(mod)
  let out = StringBuilder()
  out.write_string("(module\n")
  for group in mod.type_groups {
    if group.explicit_rec {
      out.write_string("  (rec\n")
    }
    for ty in group.subtypes {
      let pad = if group.explicit_rec { "    " } else { "  " }
      out.write_string("\{pad}(type \{wat_print_subtype(ty)})\n")
    }
    if group.explicit_rec {
      out.write_string("  )\n")
    }
  }
  for imp in mod.imports {
    out.write_string(
      "  (import \{wat_quote_name(imp.mod_name)} \{wat_quote_name(imp.field_name)} \{wat_print_import(imp.desc)})\n",
    )
  }
  for i, code in mod.codes {
    out.write_string("  (func (type \{mod.func_types[i]})\n")
    for group in code.locals {
      for _ in 0U..<group.count {
        out.write_string("    (local \{format_val_type(group.val_type)})\n")
      }
    }
    write_wat_instrs(out, code.body, 2)
    out.write_string("  )\n")
  }
  for table in mod.tables {
    let header = "table \{wat_print_limits(table.limits)} \{format_val_type(table.elem_type)}"
    match table.init_expr {
      None => out.write_string("  (\{header})\n")
      Some(body) => wat_print_expression(out, header, body, 1)
    }
  }
  for memory in mod.memories {
    out.write_string("  (memory \{wat_print_limits(memory)})\n")
  }
  for tag in mod.tags {
    out.write_string("  (tag (type \{tag.type_idx}))\n")
  }
  for global in mod.globals {
    wat_print_expression(
      out,
      "global \{wat_print_global(global.global_type)}",
      global.init,
      1,
    )
  }
  for exp in mod.exports {
    let kind = match exp.kind {
      Func => "func"
      Table => "table"
      Mem => "memory"
      Tag => "tag"
      Global => "global"
    }
    out.write_string(
      "  (export \{wat_quote_name(exp.name)} (\{kind} \{exp.idx}))\n",
    )
  }
  if mod.start_func is Some(start) {
    out.write_string("  (start \{start})\n")
  }
  for elem in mod.elements {
    wat_print_element(out, elem)
  }
  for data in mod.datas {
    out.write_string("  (data")
    if data.flags == 2U {
      out.write_string(" (memory \{data.mem_idx})")
    }
    if data.offset is Some(body) {
      out.write_char('\n')
      wat_print_expression(out, "offset", body, 2)
      out.write_string("   ")
    }
    out.write_string(" \{wat_quote(data.data)})\n")
  }
  for custom in mod.custom_sections {
    out.write_string(
      "  (@custom \{wat_quote_name(custom.name)} \{wat_quote(custom.payload)})\n",
    )
  }
  out.write_string(")\n")
  out.to_string()
}

///|
/// Decode and print a WebAssembly core binary as WAT.
pub fn wasm_to_wat(bytes : Bytes) -> String raise WasmError {
  print_wat_module(decode_module(bytes))
}
