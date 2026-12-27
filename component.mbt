///|
#derive(Debug)
pub suberror ComponentError {
  ComponentDecodeError(Int32, String, String)
}

///|
pub fn ComponentError::offset(self : ComponentError) -> Int32 {
  let ComponentDecodeError(offset, _, _) = self
  offset
}

///|
pub fn ComponentError::section(self : ComponentError) -> String {
  let ComponentDecodeError(_, section, _) = self
  section
}

///|
pub fn ComponentError::message(self : ComponentError) -> String {
  let ComponentDecodeError(_, _, message) = self
  message
}

///|
#derive(Debug, ToJson)
pub(all) struct ComponentSection {
  id : Int32
  kind : String
  name : String?
  offset : Int32
  payload_offset : Int32
  payload_bytes : Int32
  count : Int32
}

///|
#derive(Debug, ToJson)
pub(all) struct ComponentMember {
  name : String
  kind : String
  signature : String
}

///|
#derive(Debug, ToJson)
pub(all) struct ComponentInterface {
  name : String
  kind : String
  index : UInt32
  signature : String
  members : Array[ComponentMember]
}

///|
#derive(Debug, ToJson)
pub(all) struct ComponentDependency {
  offset : Int32
  operation : String
  kind : String
  index : UInt32
  name : String?
  outer_depth : UInt32?
}

///|
#derive(Debug, ToJson)
pub(all) struct EmbeddedCoreReport {
  offset : Int32
  bytes : Int32
  index : UInt32
  valid : Bool
  error : String?
  report : ModuleReport
}

///|
#derive(Debug, ToJson)
pub(all) struct ComponentReport {
  offset : Int32
  total_bytes : Int32
  core_bytes : Int32
  core_module_count : Int32
  valid_core_modules : Int32
  child_component_count : Int32
  sections : Array[ComponentSection]
  imports : Array[ComponentInterface]
  exports : Array[ComponentInterface]
  dependencies : Array[ComponentDependency]
  core_modules : Array[EmbeddedCoreReport]
  children : Array[ComponentReport]
}

///|
pub fn is_component_binary(bytes : Bytes) -> Bool {
  bytes.length() >= 8 &&
  bytes[0] == b'\x00' &&
  bytes[1] == b'\x61' &&
  bytes[2] == b'\x73' &&
  bytes[3] == b'\x6d' &&
  bytes[4] == b'\x0d' &&
  bytes[5] == b'\x00' &&
  bytes[6] == b'\x01' &&
  bytes[7] == b'\x00'
}

///|
fn component_section_name(id : Int32) -> String {
  match id {
    0 => "custom"
    1 => "core:module"
    2 => "core:instance"
    3 => "core:type"
    4 => "component"
    5 => "instance"
    6 => "alias"
    7 => "type"
    8 => "canon"
    9 => "start"
    10 => "import"
    11 => "export"
    12 => "value"
    _ => "unknown"
  }
}

///|
fn component_kind(sort : Int32) -> String {
  match sort {
    1 => "func"
    2 => "value"
    3 => "type"
    4 => "component"
    5 => "instance"
    0x100 => "core:func"
    0x101 => "core:table"
    0x102 => "core:memory"
    0x103 => "core:global"
    0x104 => "core:tag"
    0x110 => "core:type"
    0x111 => "core:module"
    _ => "core:instance"
  }
}

///|
priv struct ComponentItem {
  signature : String
  members : Map[String, (Int32, ComponentItem)]?
  value_type : ComponentValueType?
  // Preserve the defining scope through aliases, including across components.
  resource_owner : Ref[Unit]?
}

///|
fn component_item(signature : String) -> ComponentItem {
  { signature, members: None, value_type: None, resource_owner: None, }
}

///|
priv struct ComponentScope {
  owner : Ref[Unit]
  counts : Map[Int32, Array[ComponentItem]]
  imports : Map[String, (Int32, ComponentItem)]
  type_names : Map[UInt32, String]
  exports : Map[String, (Int32, ComponentItem)]
}

///|
fn ComponentScope::new() -> ComponentScope {
  {
    owner: { val: (), },
    counts: Map([]),
    imports: Map([]),
    exports: Map([]),
    type_names: Map([]),
  }
}

///|
fn ComponentScope::add(
  self : ComponentScope,
  sort : Int32,
  item : ComponentItem,
) -> UInt32 {
  match self.counts.get(sort) {
    Some(items) => {
      let index = items.length().reinterpret_as_uint()
      items.push(item)
      index
    }
    None => {
      self.counts[sort] = [item]
      0U
    }
  }
}

///|
fn ComponentScope::get(
  self : ComponentScope,
  sort : Int32,
  index : UInt32,
) -> ComponentItem raise WasmError {
  if self.counts.get(sort) is Some(items) &&
    index < items.length().reinterpret_as_uint() {
    return items[index.reinterpret_as_int()]
  }
  raise InvalidBinary("unknown \{component_kind(sort)} index \{index}")
}

///|
fn component_external(
  name : String,
  sort : Int32,
  index : UInt32,
  item : ComponentItem,
) -> ComponentInterface {
  let members : Array[ComponentMember] = []
  if item.members is Some(exports) {
    for item_name, entry in exports {
      let (kind, value) = entry
      members.push({
        name: item_name,
        kind: component_kind(kind),
        signature: value.signature,
      })
    }
  }
  {
    name,
    kind: component_kind(sort),
    index,
    signature: item.signature,
    members,
  }
}

///|
fn component_core_report(
  bytes : Bytes,
  offset : Int32,
  index : UInt32,
  decoded : Map[Int32, (Bytes, WasmModule)]?,
) -> (EmbeddedCoreReport, ComponentItem) raise ComponentError {
  let offsets = []
  let body_lengths = []
  let core = decode_module_with_offsets(bytes, Some(offsets), body_lengths~) catch {
    err => raise ComponentDecodeError(offset, "core:module", error_message(err))
  }
  if decoded is Some(cache) {
    cache[offset] = (bytes, core)
  }
  let diagnostic = try {
    validate_decoded(core, Some(offsets))
    None
  } catch {
    err => Some(error_message(err))
  }
  let members : Map[String, (Int32, ComponentItem)] = Map([])
  for exported in core.exports {
    let sort = match exported.kind {
      Func => 0x100
      Table => 0x101
      Mem => 0x102
      Global => 0x103
      Tag => 0x104
    }
    members[exported.name] = (sort, component_item(component_kind(sort)))
  }
  // Decode records one location per instruction plus the final body end.
  // The binary measurements also avoid re-encoding deeply nested bodies.
  let body_metrics = body_lengths.mapi((i, bytes) => {
    (bytes, offsets[i].length() - 1)
  })
  let report = analyze_decoded_module(bytes, core, 1, body_metrics~)
  (
    {
      offset,
      bytes: bytes.length(),
      index,
      valid: diagnostic is None,
      error: diagnostic,
      report,
    },
    {
      signature: "core module",
      members: Some(members),
      value_type: None,
      resource_owner: None,
    },
  )
}

///|
fn decode_component_range_with_scope(
  r : BinReader,
  scopes : Array[ComponentScope],
  scope : ComponentScope,
  decoded : Map[Int32, (Bytes, WasmModule)]?,
) -> ComponentReport raise ComponentError {
  let start = r.pos
  guard scopes.length() < 64 else {
    raise ComponentDecodeError(start, "header", "component nesting exceeds 64")
  }
  scopes.push(scope)
  defer ignore(scopes.pop())
  let sections : Array[ComponentSection] = []
  let imports : Array[ComponentInterface] = []
  let exports : Array[ComponentInterface] = []
  let dependencies : Array[ComponentDependency] = []
  let core_modules : Array[EmbeddedCoreReport] = []
  let children : Array[ComponentReport] = []
  let mut saw_start = false
  let mut core_bytes = 0
  let mut core_module_count = 0
  let mut valid_core_modules = 0
  let mut child_component_count = 0
  let header = r.read_bytes(8) catch {
    err => raise ComponentDecodeError(start, "header", error_message(err))
  }
  guard is_component_binary(header) else {
    raise ComponentDecodeError(
      start, "header", "expected WebAssembly component version 0x0d, layer 1",
    )
  }
  while !r.eof() {
    let offset = r.pos
    let id = r.data[offset].to_int()
    let kind = component_section_name(id)
    let sr = try {
      ignore(r.read_byte())
      let size = r.read_u32()
      guard size <= r.remaining().reinterpret_as_uint() else {
        raise InvalidBinary(
          "section payload of \{size} bytes exceeds enclosing component",
        )
      }
      let end = r.pos + size.reinterpret_as_int()
      let sub = BinReader::slice(r.data, r.pos, end)
      r.pos = end
      sub
    } catch {
      err => raise ComponentDecodeError(r.pos, kind, error_message(err))
    }
    let payload_offset = sr.pos
    let payload_bytes = sr.remaining()
    let mut name = None
    let mut count = 1
    let decoder : ComponentReader = { r: sr, scope, scopes, dependencies, }
    try {
      match id {
        0 => {
          name = Some(sr.read_name())
          sr.pos = sr.end
        }
        1 => {
          let index = scope.counts.get(0x111).map_or(0, items => items.length())
          let (core, item) = component_core_report(
            sr.read_bytes(payload_bytes),
            payload_offset,
            index.reinterpret_as_uint(),
            decoded,
          )
          ignore(scope.add(0x111, item))
          core_modules.push(core)
          core_bytes += core.bytes
          core_module_count += 1
          if core.valid {
            valid_core_modules += 1
          }
        }
        4 => {
          let child_scope = ComponentScope::new()
          let child = decode_component_range_with_scope(
            sr, scopes, child_scope, decoded,
          )
          ignore(
            scope.add(4, {
              signature: "component",
              members: Some(child_scope.exports),
              value_type: None,
              resource_owner: None,
            }),
          )
          children.push(child)
          core_bytes += child.core_bytes
          core_module_count += child.core_module_count
          valid_core_modules += child.valid_core_modules
          child_component_count += child.child_component_count + 1
        }
        9 => {
          guard !saw_start else {
            raise InvalidBinary("duplicate start section")
          }
          saw_start = true
          decoder.start()
        }
        2 | 3 | 5 | 6 | 7 | 8 | 10 | 11 | 12 => {
          count = sr.read_count()
          for _ in 0..<count {
            match id {
              2 => decoder.instance(true)
              3 => decoder.core_type()
              5 => decoder.instance(false)
              6 => decoder.read_alias()
              7 => ignore(scope.add(3, decoder.component_type(0)))
              8 => decoder.canonical()
              10 => imports.push(decoder.import_decl())
              11 => exports.push(decoder.export_decl(false))
              _ => decoder.value()
            }
          }
        }
        _ => raise InvalidBinary("unknown component section id \{id}")
      }
      guard sr.eof() else {
        raise InvalidBinary("\{sr.remaining()} trailing payload bytes")
      }
    } catch {
      ComponentDecodeError(_, _, _) as err => raise err
      err => raise ComponentDecodeError(sr.pos, kind, error_message(err))
    }
    sections.push({
      id,
      kind,
      name,
      offset,
      payload_offset,
      payload_bytes,
      count,
    })
  }
  {
    offset: start,
    total_bytes: r.end - start,
    core_bytes,
    core_module_count,
    valid_core_modules,
    child_component_count,
    sections,
    imports,
    exports,
    dependencies,
    core_modules,
    children,
  }
}

///|
/// Decode the binary structure and recursively inspect embedded core modules.
/// Errors carry an absolute byte offset, section name and diagnostic.
pub fn decode_component(bytes : Bytes) -> ComponentReport raise ComponentError {
  decode_component_range_with_scope(
    BinReader::new(bytes),
    [],
    ComponentScope::new(),
    None,
  )
}

///|
/// Inspect section sizes, interface declarations and dependency edges.
pub fn inspect_component(bytes : Bytes) -> ComponentReport raise ComponentError {
  decode_component(bytes)
}

///|
fn validate_embedded_cores(
  report : ComponentReport,
) -> Unit raise ComponentError {
  for core in report.core_modules {
    if core.error is Some(message) {
      raise ComponentDecodeError(core.offset, "core:module", message)
    }
  }
  for child in report.children {
    validate_embedded_cores(child)
  }
}

///|
/// Check component structure, index references and embedded core modules.
pub fn validate_component(bytes : Bytes) -> Unit raise ComponentError {
  validate_embedded_cores(decode_component(bytes))
}

///|
fn component_wit_name(name : String) -> String {
  if !name.is_empty() &&
    name
    .iter()
    .all(c => {
      (c >= 'a' && c <= 'z') ||
      (c >= 'A' && c <= 'Z') ||
      (c >= '0' && c <= '9') ||
      c == '-' ||
      c == ':' ||
      c == '/' ||
      c == '@' ||
      c == '.' ||
      c == '+'
    }) {
    name
  } else {
    @json.ToJson::to_json(name).stringify()
  }
}

///|
fn write_component_interfaces(
  out : StringBuilder,
  side : String,
  interfaces : Array[ComponentInterface],
) -> Unit {
  for item in interfaces {
    let name = component_wit_name(item.name)
    if item.kind == "instance" && !item.members.is_empty() {
      out.write_string("  \{side} \{name}: interface {\n")
      for field in item.members {
        let field_name = component_wit_name(field.name)
        if field.kind == "type" {
          let sig = field.signature
          if sig.has_prefix("record ") ||
            sig.has_prefix("variant ") ||
            sig.has_prefix("enum ") ||
            sig.has_prefix("flags ") {
            let parts = sig.split_once(" ").unwrap_or((sig[:], ""[:]))
            out.write_string("    \{parts.0} \{field_name} \{parts.1}\n")
          } else if sig == "resource" {
            out.write_string("    resource \{field_name};\n")
          } else {
            out.write_string("    type \{field_name} = \{sig};\n")
          }
        } else {
          out.write_string("    \{field_name}: \{field.signature};\n")
        }
      }
      out.write_string("  }\n")
    } else {
      out.write_string("  \{side} \{name}: \{item.signature};\n")
    }
  }
}

///|
/// Render a WIT-style summary of the binary interface.
pub fn render_component_wit_summary(report : ComponentReport) -> String {
  let out = StringBuilder()
  out.write_string("world component {\n")
  write_component_interfaces(out, "import", report.imports)
  write_component_interfaces(out, "export", report.exports)
  out.write_string("}\n")
  out.to_string()
}

///|
fn write_component_markdown(
  out : StringBuilder,
  report : ComponentReport,
) -> Unit {
  out.write_string(
    "### Component at byte \{report.offset}\n\n" +
    "- Binary size \{report.total_bytes} B\n" +
    "- Embedded core modules \{report.core_module_count} (\{report.core_bytes} B, \{report.valid_core_modules} valid)\n" +
    "- Nested components \{report.child_component_count}\n\n" +
    "| Section | Offset | Payload B | Entries |\n|---|---:|---:|---:|\n",
  )
  for section in report.sections {
    out.write_string(
      "|\{section.kind}| \{section.offset} | \{section.payload_bytes} | \{section.count} |\n",
    )
  }
  for core in report.core_modules {
    let status = if core.valid { "valid" } else { "invalid" }
    out.write_string(
      "\n- Core module #\{core.index} at byte \{core.offset}, \{core.bytes} B, \{core.report.defined_func_count} functions, \{status}\n",
    )
  }
  if !report.dependencies.is_empty() {
    out.write_string(
      "\n| Operation | Offset | Target | Index | Outer depth |\n|---|---:|---|---:|---:|\n",
    )
    for dependency in report.dependencies {
      let depth = dependency.outer_depth.map_or("", d => d.to_string())
      out.write_string(
        "|\{dependency.operation}| \{dependency.offset} | \{dependency.kind} | \{dependency.index} | \{depth} |\n",
      )
    }
  }
  let wit = render_component_wit_summary(report)
  out.write_string("\n~~~wit\n\{wit}~~~\n\n")
  for child in report.children {
    write_component_markdown(out, child)
  }
}

///|
pub fn render_component_markdown(report : ComponentReport) -> String {
  let out = StringBuilder()
  out.write_string("# WebAssembly component\n\n")
  write_component_markdown(out, report)
  out.to_string()
}
