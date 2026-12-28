///|
/// Offsets refer to the original binary, including all enclosing headers.
#derive(Debug, ToJson)
pub(all) struct EmbeddedCoreOptReport {
  offset : Int32
  index : UInt32
  is_wasmgc : Bool
  before_bytes : Int32
  after_bytes : Int32
  saved_bytes : Int32
  skip_reason : String?
}

///|
/// Counts include descendants. Each module appears only in its owning component.
#derive(Debug, ToJson)
pub(all) struct ComponentOptReport {
  offset : Int32
  before_bytes : Int32
  after_bytes : Int32
  saved_bytes : Int32
  core_module_count : Int32
  linear_count : Int32
  wasmgc_count : Int32
  core_before_bytes : Int32
  core_after_bytes : Int32
  optimized_count : Int32
  skipped_count : Int32
  child_component_count : Int32
  core_modules : Array[EmbeddedCoreOptReport]
  children : Array[ComponentOptReport]
}

///|
// Intern whole recursive groups across both modules. Local type numbers can
// change during DCE / packing, but each public type must retain its group
// and position, including supertypes and references to earlier groups.
fn component_core_abi(
  mod : WasmModule,
  groups : Map[String, UInt32],
  next : Ref[UInt32],
) -> (Array[Import], Array[Import]) {
  let ids : Map[UInt32, UInt32] = Map([])
  let mut start = 0U
  for group in mod.type_groups {
    let key = canon_rec_group_key(group, start, ids)
    let n = group.subtypes.length().reinterpret_as_uint()
    let base = match groups.get(key) {
      Some(id) => id
      None => {
        let id = next.val
        groups[key] = id
        next.val += n
        id
      }
    }
    for i in 0U..<n {
      ids[start + i] = base + i
    }
    start += n
  }
  let funcs = []
  let tables = []
  let memories = []
  let globals = []
  let tags = []
  fn add(desc : ImportDesc) -> ImportDesc {
    let (entries, signature) : (Array[ImportDesc], ImportDesc) = match desc {
      Func(i) => (funcs, Func(ids[i]))
      Table(t) =>
        (
          tables,
          Table({
            ..t,
            elem_type: remap_val_type(t.elem_type, ids),
            init_expr: None,
          }),
        )
      Mem(limits) => (memories, Mem(limits))
      Global(g) =>
        (globals, Global({ ..g, val_type: remap_val_type(g.val_type, ids), }))
      Tag(t) => (tags, Tag({ ..t, type_idx: ids[t.type_idx], }))
    }
    entries.push(signature)
    signature
  }
  let imports = mod.imports.map(imp => { ..imp, desc: add(imp.desc), })
  for f in mod.func_types {
    ignore(add(Func(f)))
  }
  for t in mod.tables {
    ignore(add(Table(t)))
  }
  for m in mod.memories {
    ignore(add(Mem(m)))
  }
  for g in mod.globals {
    ignore(add(Global(g.global_type)))
  }
  for t in mod.tags {
    ignore(add(Tag(t)))
  }
  let exports : Array[Import] = mod.exports.map(e => {
    let entries = match e.kind {
      Func => funcs
      Table => tables
      Mem => memories
      Global => globals
      Tag => tags
    }
    {
      mod_name: "",
      field_name: e.name,
      desc: entries[e.idx.reinterpret_as_int()],
    }
  })
  (imports, exports)
}

///|
fn optimize_embedded_core(
  raw : Bytes,
  before : WasmModule,
  config : OptConfig,
) -> (Bytes, String?) {
  try {
    if !config.strip_custom && !can_renumber(before, true) {
      return (raw, Some("opaque core custom section"))
    }
    let (candidate, after, _) = optimize_decoded(raw, before, config)
    if candidate.length() >= raw.length() {
      return (raw, Some("no size reduction"))
    }
    validate_module(after)
    let groups = Map([])
    let next : Ref[UInt32] = { val: 0U, }
    let original = component_core_abi(before, groups, next)
    if component_core_abi(after, groups, next) != original {
      return (raw, Some("core import or export ABI changed"))
    }
    (candidate, None)
  } catch {
    err => (raw, Some(error_message(err)))
  }
}

///|
fn rewrite_component(
  bytes : Bytes,
  node : ComponentReport,
  config : OptConfig,
  inherited : String?,
  decoded : Map[Int32, (Bytes, WasmModule)],
) -> (Bytes, ComponentOptReport) {
  let mut blocked = inherited
  if !config.strip_custom && blocked is None {
    // Binary.md#name-section maps sorts to indices in this component,
    // never to offsets or private indices in a core module. Rewriting
    // a payload leaves every declaration in the same index space.
    for section in node.sections {
      if section.name is Some(name) &&
        !(name
        is ("component-name"
        | "name"
        | "producers"
        | "license"
        | "target_features")) {
        blocked = Some(
          "opaque component custom section '\{name}' at byte \{section.offset}",
        )
        break
      }
    }
  }
  let out = BinWriter::new()
  let cores : Array[EmbeddedCoreOptReport] = []
  let children = []
  let mut optimized = 0
  let mut gc_count = 0
  let mut core_after = 0
  let mut cursor = node.offset
  for section in node.sections {
    let start = section.payload_offset
    let end = start + section.payload_bytes
    // Remove only known, non-executable component metadata. Unknown
    // annotations and legal notices stay byte-for-byte intact.
    if config.strip_custom &&
      (
        section.name is Some("producers") ||
        (!config.keep_names && section.name is Some("component-name"))
      ) {
      out.write_bytes(bytes[cursor:section.offset].to_owned())
      cursor = end
      continue
    }
    let replacement = match section.id {
      1 => {
        let core = node.core_modules[cores.length()]
        let (raw, before) = decoded[start]
        decoded.remove(start)
        let (result, skip_reason) = if blocked is Some(_) {
          (raw, blocked)
        } else {
          optimize_embedded_core(raw, before, config)
        }
        cores.push({
          offset: start,
          index: core.index,
          is_wasmgc: core.report.is_wasmgc,
          before_bytes: core.bytes,
          after_bytes: result.length(),
          saved_bytes: core.bytes - result.length(),
          skip_reason,
        })
        core_after += result.length()
        if core.report.is_wasmgc {
          gc_count += 1
        }
        if skip_reason is None {
          optimized += 1
        }
        result
      }
      4 => {
        let (result, child) = rewrite_component(
          bytes,
          node.children[children.length()],
          config,
          blocked,
          decoded,
        )
        children.push(child)
        gc_count += child.wasmgc_count
        core_after += child.core_after_bytes
        optimized += child.optimized_count
        result
      }
      _ => continue
    }
    if replacement.length() < section.payload_bytes {
      // Copy through the section id. Even padded LEBs of unaffected
      // sections remain part of the original byte span.
      out.write_bytes(bytes[cursor:section.offset + 1].to_owned())
      out.write_u32(replacement.length().reinterpret_as_uint())
      out.write_bytes(replacement)
      cursor = end
    }
  }
  let end = node.offset + node.total_bytes
  let result = if cursor == node.offset {
    bytes[cursor:end].to_owned()
  } else {
    out.write_bytes(bytes[cursor:end].to_owned())
    out.to_bytes()
  }
  (
    result,
    {
      offset: node.offset,
      before_bytes: node.total_bytes,
      after_bytes: result.length(),
      saved_bytes: node.total_bytes - result.length(),
      core_module_count: node.core_module_count,
      linear_count: node.core_module_count - gc_count,
      wasmgc_count: gc_count,
      core_before_bytes: node.core_bytes,
      core_after_bytes: core_after,
      optimized_count: optimized,
      skipped_count: node.core_module_count - optimized,
      child_component_count: node.child_component_count,
      core_modules: cores,
      children,
    },
  )
}

///|
/// Validate the original tree before trying any individual core rewrite.
/// Strip producers and, unless requested, component names in strip mode. Import pruning is never enabled.
pub fn optimize_component_bytes(
  bytes : Bytes,
  config~ : OptConfig = opt_config(),
) -> (Bytes, ComponentOptReport) raise ComponentError {
  // Absolute payload offsets distinguish nested modules with equal indices.
  let decoded = Map([])
  let node = decode_component_range_with_scope(
    BinReader::new(bytes),
    [],
    ComponentScope::new(),
    Some(decoded),
  )
  validate_embedded_cores(node)
  rewrite_component(
    bytes,
    node,
    { ..config, prune_unused_imports: false, },
    None,
    decoded,
  )
}

///|
pub fn render_component_opt_text(report : ComponentOptReport) -> String {
  let out = StringBuilder()
  fn visit(r : ComponentOptReport) -> Unit {
    out.write_string(
      "Component at \{r.offset}: \{r.before_bytes} B -> \{r.after_bytes} B (saved \{r.saved_bytes} B), \{r.core_module_count} cores (\{r.linear_count} Linear, \{r.wasmgc_count} WasmGC, \{r.core_before_bytes} B -> \{r.core_after_bytes} B), \{r.optimized_count} optimized, \{r.skipped_count} skipped, \{r.child_component_count} nested\n",
    )
    for core in r.core_modules {
      let kind = if core.is_wasmgc { "WasmGC" } else { "Linear" }
      let reason = core.skip_reason.map_or("", s => " (skipped: \{s})")
      out.write_string(
        "  \{kind} #\{core.index} at \{core.offset}: \{core.before_bytes} B -> \{core.after_bytes} B (saved \{core.saved_bytes} B)\{reason}\n",
      )
    }
    for child in r.children {
      visit(child)
    }
  }
  visit(report)
  out.to_string()
}
