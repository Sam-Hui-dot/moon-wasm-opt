///|
priv struct ComponentReader {
  r : BinReader
  scope : ComponentScope
  scopes : Array[ComponentScope]
  dependencies : Array[ComponentDependency]
}

///|
fn BinReader::component_expect(
  self : BinReader,
  tag : Int32,
) -> Unit raise WasmError {
  let offset = self.pos
  let actual = self.read_byte().to_int()
  guard actual == tag else {
    raise InvalidBinary("expected tag \{tag}, got \{actual} at byte \{offset}")
  }
}

///|
fn BinReader::component_option(self : BinReader) -> Bool raise WasmError {
  match self.read_byte().to_int() {
    0 => false
    1 => true
    tag => raise InvalidBinary("invalid option tag \{tag}")
  }
}

///|
fn BinReader::component_sort(
  self : BinReader,
  core~ : Bool = false,
) -> Int32 raise WasmError {
  let tag = if core { 0 } else { self.read_byte().to_int() }
  if tag == 0 {
    match self.read_byte().to_int() {
      0 | 1 | 2 | 3 | 4 | 0x10 | 0x11 | 0x12 as n => 0x100 + n
      n => raise InvalidBinary("unknown core sort \{n}")
    }
  } else {
    guard tag <= 5 else { raise InvalidBinary("unknown component sort \{tag}") }
    tag
  }
}

///|
fn BinReader::component_name(self : BinReader) -> String raise WasmError {
  match self.read_byte().to_int() {
    0 | 1 => self.read_name()
    2 => {
      let name = self.read_name()
      let seen : Set[Int32] = Set([])
      for _ in 0..<self.read_count() {
        let tag = self.read_byte().to_int()
        guard tag <= 2 && !seen.contains(tag) else {
          raise InvalidBinary("invalid or repeated name attribute \{tag}")
        }
        seen.insert(tag)
        ignore(self.read_name())
      }
      name
    }
    tag => raise InvalidBinary("unknown name discriminator \{tag}")
  }
}

///|
fn ComponentReader::edge(
  self : ComponentReader,
  operation : String,
  sort : Int32,
  index : UInt32,
  name? : String,
  outer_depth? : UInt32,
) -> Unit {
  self.dependencies.push({
    offset: self.r.pos,
    operation,
    kind: component_kind(sort),
    index,
    name,
    outer_depth,
  })
}

///|
fn component_insert_member(
  members : Map[String, (Int32, ComponentItem)],
  name : String,
  sort : Int32,
  item : ComponentItem,
) -> Unit raise WasmError {
  guard !members.contains(name) else {
    raise InvalidBinary("duplicate declaration name '\{name}'")
  }
  members[name] = (sort, item)
}

///|
fn ComponentReader::instance(
  self : ComponentReader,
  core : Bool,
) -> Unit raise WasmError {
  let r = self.r
  let kind = if core { 0x112 } else { 5 }
  let signature = component_kind(kind)
  let members = match r.read_byte().to_int() {
    0 => {
      let target = if core { 0x111 } else { 4 }
      let index = r.read_u32()
      let item = self.scope.get(target, index)
      self.edge("instantiate", target, index)
      let seen : Set[String] = Set([])
      for _ in 0..<r.read_count() {
        let name = r.read_name()
        guard !seen.contains(name) else {
          raise InvalidBinary("duplicate instantiation argument '\{name}'")
        }
        seen.insert(name)
        let sort = r.component_sort(core~)
        guard !core || sort == 0x112 else {
          raise InvalidBinary(
            "core instantiation expects a core instance argument",
          )
        }
        let arg = r.read_u32()
        ignore(self.scope.get(sort, arg))
        self.edge("with", sort, arg, name~)
      }
      item.members
    }
    1 => {
      let members : Map[String, (Int32, ComponentItem)] = Map([])
      for _ in 0..<r.read_count() {
        let name = if core { r.read_name() } else { r.component_name() }
        let sort = r.component_sort(core~)
        let index = r.read_u32()
        component_insert_member(
          members,
          name,
          sort,
          self.scope.get(sort, index),
        )
        self.edge("inline-export", sort, index, name~)
      }
      Some(members)
    }
    tag => raise InvalidBinary("unknown instance form \{tag}")
  }
  ignore(
    self.scope.add(kind, {
      signature,
      members,
      value_type: None,
      resource_owner: None,
    }),
  )
}

///|
fn ComponentReader::read_alias(self : ComponentReader) -> Unit raise WasmError {
  let r = self.r
  let sort = r.component_sort()
  let mode = r.read_byte().to_int()
  let item = match mode {
    0 | 1 => {
      let target = if mode == 0 { 5 } else { 0x112 }
      guard (mode == 0 && sort < 0x100) || (mode == 1 && sort >= 0x100) else {
        raise InvalidBinary("alias export sort does not match instance layer")
      }
      let index = r.read_u32()
      let name = r.read_name()
      let instance = self.scope.get(target, index)
      self.edge("alias-export", target, index, name~)
      if instance.members is Some(members) {
        guard members.get(name) is Some((actual, result)) && actual == sort else {
          raise InvalidBinary(
            "missing \{component_kind(sort)} export '\{name}'",
          )
        }
        result
      } else {
        component_item(component_kind(sort))
      }
    }
    2 => {
      guard sort == 3 || sort == 4 || sort == 0x110 || sort == 0x111 else {
        raise InvalidBinary("invalid outer alias sort \{component_kind(sort)}")
      }
      let depth = r.read_u32()
      let index = r.read_u32()
      guard depth < self.scopes.length().reinterpret_as_uint() else {
        raise InvalidBinary(
          "outer alias depth \{depth} exceeds enclosing scopes",
        )
      }
      self.edge("alias-outer", sort, index, outer_depth=depth)
      self.scopes[self.scopes.length() - 1 - depth.reinterpret_as_int()].get(
        sort, index,
      )
    }
    _ => raise InvalidBinary("unknown alias form \{mode}")
  }
  ignore(self.scope.add(sort, item))
}

///|
fn component_primitive(tag : Int32) -> String? {
  match tag {
    0x7f => Some("bool")
    0x7e => Some("s8")
    0x7d => Some("u8")
    0x7c => Some("s16")
    0x7b => Some("u16")
    0x7a => Some("s32")
    0x79 => Some("u32")
    0x78 => Some("s64")
    0x77 => Some("u64")
    0x76 => Some("f32")
    0x75 => Some("f64")
    0x74 => Some("char")
    0x73 => Some("string")
    0x64 => Some("error-context")
    _ => None
  }
}

///|
fn ComponentReader::valtype(self : ComponentReader) -> String raise WasmError {
  self.typed_value().0
}

///|
fn ComponentReader::typed_value(
  self : ComponentReader,
) -> (String, ComponentValueType) raise WasmError {
  let r = self.r
  let tag = r.peek_byte().to_int()
  if component_primitive(tag) is Some(name) {
    ignore(r.read_byte())
    return (name, Primitive(tag))
  }
  let index = r.read_i33()
  guard index >= 0L else {
    raise InvalidBinary("invalid component value type \{index}")
  }
  let idx = index.to_uint()
  let item = self.scope.get(3, idx)
  guard item.value_type is Some(value_type) else {
    raise InvalidBinary("type \{idx} is not a component value type")
  }
  let signature = match self.scope.type_names.get(idx) {
    Some(name) => component_wit_name(name)
    None if item.signature.length() <= 160 &&
      component_inline_type(item.signature) => item.signature
    None => "type-\{index}"
  }
  (signature, value_type)
}

///|
fn component_inline_type(signature : String) -> Bool {
  !signature.contains(" {") && signature != "resource"
}

///|
fn ComponentReader::optional_typed_value(
  self : ComponentReader,
) -> (String, ComponentValueType)? raise WasmError {
  if self.r.component_option() {
    Some(self.typed_value())
  } else {
    None
  }
}

///|
fn ComponentReader::optional_valtype(
  self : ComponentReader,
) -> String? raise WasmError {
  if self.r.component_option() {
    Some(self.valtype())
  } else {
    None
  }
}

///|
fn ComponentReader::result_type(
  self : ComponentReader,
) -> String? raise WasmError {
  match self.r.read_byte().to_int() {
    0 => Some(self.valtype())
    1 => {
      self.r.component_expect(0)
      None
    }
    tag => raise InvalidBinary("unknown result form \{tag}")
  }
}

///|
fn ComponentReader::defined_type(
  self : ComponentReader,
  tag : Int32,
) -> ComponentItem raise WasmError {
  let r = self.r
  if component_primitive(tag) is Some(name) {
    return component_value_item(name, Primitive(tag))
  }
  match tag {
    0x72 | 0x71 | 0x6e | 0x6d => {
      let fields : Array[String] = []
      let record : Array[ComponentValueType] = []
      let cases : Array[ComponentValueType?] = []
      let count = r.read_count()
      guard count > 0 && (tag != 0x6e || count <= 32) else {
        raise InvalidBinary("invalid field count \{count}")
      }
      let labels : Set[String] = Set([])
      for _ in 0..<count {
        let raw_label = r.read_name()
        guard !labels.contains(raw_label) else {
          raise InvalidBinary("duplicate field label '\{raw_label}'")
        }
        labels.insert(raw_label)
        let label = component_wit_name(raw_label)
        let field = match tag {
          0x72 => {
            let (ty, shape) = self.typed_value()
            record.push(shape)
            "\{label}: \{ty}"
          }
          0x71 => {
            let ty = self.optional_typed_value()
            r.component_expect(0)
            cases.push(ty.map(t => t.1))
            ty.map_or(label, t => "\{label}(\{t.0})")
          }
          _ => label
        }
        fields.push(field)
      }
      let (kind, value_type) = match tag {
        0x72 => ("record", Fields(record))
        0x71 => ("variant", Cases(cases))
        0x6e => ("flags", Flags(count))
        _ => ("enum", Enum(count))
      }
      component_value_item("\{kind} { \{fields.join(", ")} }", value_type)
    }
    0x70 => {
      let (ty, shape) = self.typed_value()
      component_value_item("list<\{ty}>", List(shape, None))
    }
    0x67 => {
      let (ty, shape) = self.typed_value()
      let size = r.read_u32()
      guard size != 0U else { raise InvalidBinary("zero fixed-list length") }
      component_value_item("list<\{ty}, \{size}>", List(shape, Some(size)))
    }
    0x6f => {
      let entries : Array[String] = []
      let shapes : Array[ComponentValueType] = []
      let count = r.read_count()
      guard count > 0 else { raise InvalidBinary("empty tuple") }
      for _ in 0..<count {
        let (ty, shape) = self.typed_value()
        entries.push(ty)
        shapes.push(shape)
      }
      component_value_item("tuple<\{entries.join(", ")}>", Fields(shapes))
    }
    0x6b => {
      let (ty, shape) = self.typed_value()
      component_value_item("option<\{ty}>", Tagged(None, Some(shape)))
    }
    0x6a => {
      let ok = self.optional_typed_value()
      let err = self.optional_typed_value()
      let signature = match (ok, err) {
        (None, None) => "result"
        (Some((t, _)), None) => "result<\{t}>"
        (_, Some((e, _))) => "result<\{ok.map_or("_", t => t.0)}, \{e}>"
      }
      component_value_item(
        signature,
        Tagged(ok.map(t => t.1), err.map(t => t.1)),
      )
    }
    0x69 | 0x68 => {
      let idx = r.read_u32()
      let resource = self.scope.get(3, idx)
      guard resource.signature == "resource" else {
        raise InvalidBinary("handle does not reference a resource")
      }
      let handle = if tag == 0x69 { "own" } else { "borrow" }
      component_value_item(
        "\{handle}<\{self.scope.type_names.get(idx).unwrap_or("type-\{idx}")}>",
        Uninhabitable,
      )
    }
    0x66 | 0x65 => {
      let kind = if tag == 0x66 { "stream" } else { "future" }
      component_value_item(
        self.optional_valtype().map_or(kind, t => "\{kind}<\{t}>"),
        Uninhabitable,
      )
    }
    0x63 => {
      let (key, key_shape) = self.typed_value()
      let (value, value_shape) = self.typed_value()
      component_value_item(
        "map<\{key}, \{value}>",
        List(Fields([key_shape, value_shape]), None),
      )
    }
    _ => raise InvalidBinary("unknown component type opcode \{tag}")
  }
}

///|
fn ComponentReader::component_type(
  self : ComponentReader,
  depth : Int32,
) -> ComponentItem raise WasmError {
  guard depth < 64 else {
    raise InvalidBinary("component type nesting exceeds 64")
  }
  let r = self.r
  let tag = r.read_byte().to_int()
  match tag {
    0x40 | 0x43 => {
      let params : Array[String] = []
      let names : Set[String] = Set([])
      for _ in 0..<r.read_count() {
        let name = r.read_name()
        guard !names.contains(name) else {
          raise InvalidBinary("duplicate parameter name '\{name}'")
        }
        names.insert(name)
        params.push("\{component_wit_name(name)}: \{self.valtype()}")
      }
      let result = self.result_type().map_or("", t => " -> \{t}")
      let kind = if tag == 0x43 { "async func" } else { "func" }
      component_item("\{kind}(\{params.join(", ")})\{result}")
    }
    0x41 | 0x42 => {
      let scope = ComponentScope::new()
      self.scopes.push(scope)
      defer ignore(self.scopes.pop())
      let nested = { ..self, scope, }
      for _ in 0..<r.read_count() {
        match r.read_byte().to_int() {
          0 => nested.core_type()
          1 => ignore(scope.add(3, nested.component_type(depth + 1)))
          2 => nested.read_alias()
          3 if tag == 0x41 => ignore(nested.import_decl())
          4 => ignore(nested.export_decl(true))
          form => raise InvalidBinary("unknown scoped type declaration \{form}")
        }
      }
      let signature = if tag == 0x41 { "component" } else { "interface" }
      {
        signature,
        members: Some(scope.exports),
        value_type: None,
        resource_owner: None,
      }
    }
    0x3f => {
      guard depth == 0 else {
        raise InvalidBinary(
          "resource definition inside a component or instance type",
        )
      }
      guard r.read_byte() == b'\x7f' else {
        raise InvalidBinary("resource representation must be i32")
      }
      if r.component_option() {
        let destructor = r.read_u32()
        ignore(self.scope.get(0x100, destructor))
        self.edge("resource-destructor", 0x100, destructor)
      }
      { ..component_item("resource"), resource_owner: Some(self.scope.owner), }
    }
    _ => self.defined_type(tag)
  }
}

///|
fn BinReader::component_core_rectype(self : BinReader) -> Int32 raise WasmError {
  let count = if self.peek_byte() == b'\x4e' {
    ignore(self.read_byte())
    self.read_count()
  } else {
    1
  }
  for _ in 0..<count {
    ignore(read_sub_type(self))
  }
  count
}

///|
fn BinReader::component_core_external(
  self : BinReader,
) -> Int32 raise WasmError {
  let kind = self.read_byte().to_int()
  match kind {
    0 => ignore(self.read_u32())
    1 => ignore(read_table_type(self, false))
    2 => ignore(read_limits(self))
    3 => ignore(read_global_type(self))
    4 => ignore(read_tag_type(self))
    _ => raise InvalidBinary("unknown core module type external kind \{kind}")
  }
  0x100 + kind
}

///|
fn ComponentReader::core_type(self : ComponentReader) -> Unit raise WasmError {
  let r = self.r
  if r.peek_byte() == b'\x50' {
    ignore(r.read_byte())
    let members : Map[String, (Int32, ComponentItem)] = Map([])
    for _ in 0..<r.read_count() {
      match r.read_byte().to_int() {
        0 => {
          ignore(r.read_name())
          ignore(r.read_name())
          ignore(r.component_core_external())
        }
        1 => ignore(r.component_core_rectype())
        2 => {
          r.component_expect(0x10)
          r.component_expect(1)
          let depth = r.read_u32()
          let idx = r.read_u32()
          self.edge("core-type-alias-outer", 0x110, idx, outer_depth=depth)
        }
        3 => {
          let name = r.read_name()
          let kind = r.component_core_external()
          component_insert_member(
            members,
            name,
            kind,
            component_item(component_kind(kind)),
          )
        }
        tag =>
          raise InvalidBinary("unknown core module type declaration \{tag}")
      }
    }
    ignore(
      self.scope.add(0x110, {
        signature: "core module",
        members: Some(members),
        value_type: None,
        resource_owner: None,
      }),
    )
  } else {
    if r.peek_byte() == b'\x00' {
      ignore(r.read_byte())
      guard r.peek_byte() == b'\x50' else {
        raise InvalidBinary("expected non-final core subtype after 0x00")
      }
    }
    for _ in 0..<r.component_core_rectype() {
      ignore(self.scope.add(0x110, component_item("core type")))
    }
  }
}

///|
fn ComponentReader::external_type(
  self : ComponentReader,
) -> (Int32, ComponentItem, UInt32?) raise WasmError {
  let r = self.r
  let sort = r.component_sort()
  let mut type_alias = None
  let item = match sort {
    0x111 => {
      let module_type = self.scope.get(0x110, r.read_u32())
      guard module_type.signature == "core module" else {
        raise InvalidBinary("expected a core module type")
      }
      module_type
    }
    1 | 4 | 5 => {
      let item = self.scope.get(3, r.read_u32())
      check_component_external_kind(sort, item)
      item
    }
    3 =>
      if r.component_option() {
        component_item("resource")
      } else {
        let idx = r.read_u32()
        type_alias = Some(idx)
        self.scope.get(3, idx)
      }
    2 =>
      if r.component_option() {
        component_item(self.valtype())
      } else {
        self.scope.get(2, r.read_u32())
      }
    _ => raise InvalidBinary("invalid external sort \{component_kind(sort)}")
  }
  (sort, item, type_alias)
}

///|
fn ComponentReader::bind_type_name(
  self : ComponentReader,
  name : String,
  index : UInt32,
  original : UInt32?,
) -> Unit {
  self.scope.type_names[index] = name
  if original is Some(old) && !self.scope.type_names.contains(old) {
    self.scope.type_names[old] = name
  }
}

///|
fn ComponentReader::import_decl(
  self : ComponentReader,
) -> ComponentInterface raise WasmError {
  let name = self.r.component_name()
  let (sort, item, original) = self.external_type()
  component_insert_member(self.scope.imports, name, sort, item)
  let index = self.scope.add(sort, item)
  if sort == 3 {
    self.bind_type_name(name, index, original)
  }
  component_external(name, sort, index, item)
}

///|
fn ComponentReader::export_decl(
  self : ComponentReader,
  type_decl : Bool,
) -> ComponentInterface raise WasmError {
  let r = self.r
  let name = r.component_name()
  if type_decl {
    let (sort, item, original) = self.external_type()
    component_insert_member(self.scope.exports, name, sort, item)
    let index = self.scope.add(sort, item)
    if sort == 3 {
      self.bind_type_name(name, index, original)
    }
    return component_external(name, sort, index, item)
  }
  let sort = r.component_sort()
  guard sort < 0x100 || sort == 0x111 else {
    raise InvalidBinary("invalid component export sort \{component_kind(sort)}")
  }
  let index = r.read_u32()
  let inferred = self.scope.get(sort, index)
  let item = if r.component_option() {
    let (declared, item, _) = self.external_type()
    guard declared == sort else {
      raise InvalidBinary("export type has wrong sort")
    }
    item
  } else {
    inferred
  }
  component_insert_member(self.scope.exports, name, sort, item)
  let alias_index = self.scope.add(sort, item)
  if sort == 3 {
    self.bind_type_name(name, alias_index, Some(index))
  }
  self.edge("export", sort, index, name~)
  component_external(name, sort, index, item)
}

///|
fn check_component_external_kind(
  sort : Int32,
  item : ComponentItem,
) -> Unit raise WasmError {
  let valid = match sort {
    1 =>
      item.signature.has_prefix("func(") ||
      item.signature.has_prefix("async func(")
    4 => item.signature == "component"
    5 => item.signature == "interface"
    _ => true
  }
  guard valid else {
    raise InvalidBinary("expected a \{component_kind(sort)} type")
  }
}

///|
fn ComponentReader::canonical_options(
  self : ComponentReader,
) -> Unit raise WasmError {
  let r = self.r
  let seen : Set[Int32] = Set([])
  for _ in 0..<r.read_count() {
    let tag = r.read_byte().to_int()
    let key = if tag <= 2 { 0 } else { tag }
    guard !seen.contains(key) else {
      raise InvalidBinary("duplicate canonical option \{tag}")
    }
    seen.insert(key)
    let sort = match tag {
      0 | 1 | 2 | 6 | 9 => continue
      3 => 0x102
      4 | 5 | 7 => 0x100
      8 => 0x110
      _ => raise InvalidBinary("unknown canonical option \{tag}")
    }
    let idx = r.read_u32()
    ignore(self.scope.get(sort, idx))
    self.edge("canonical-option", sort, idx)
  }
}

///|
fn ComponentReader::canonical_index(
  self : ComponentReader,
  operation : String,
  sort : Int32,
) -> ComponentItem raise WasmError {
  let idx = self.r.read_u32()
  let item = self.scope.get(sort, idx)
  self.edge(operation, sort, idx)
  item
}

///|
fn ComponentReader::canonical(self : ComponentReader) -> Unit raise WasmError {
  let r = self.r
  let tag = r.read_byte().to_int()
  match tag {
    0 => {
      r.component_expect(0)
      ignore(self.canonical_index("lift", 0x100))
      self.canonical_options()
      let item = self.canonical_index("lift-type", 3)
      check_component_external_kind(1, item)
      ignore(self.scope.add(1, item))
      return
    }
    1 => {
      r.component_expect(0)
      ignore(self.canonical_index("lower", 1))
      self.canonical_options()
    }
    2 | 3 | 4 => {
      let resource = self.canonical_index("canonical-type", 3)
      guard resource.signature == "resource" else {
        raise InvalidBinary(
          "canonical resource operation requires a resource type",
        )
      }
      if tag != 3 {
        guard resource.resource_owner is Some(owner) &&
          physical_equal(owner, self.scope.owner) else {
          raise InvalidBinary(
            "resource.new and resource.rep require a locally defined resource",
          )
        }
      }
    }
    0x0e | 0x13 | 0x14 | 0x15 | 0x1a | 0x1b | 0x2e | 0x2f =>
      ignore(self.canonical_index("canonical-type", 3))
    0x05 | 0x0d | 0x1e | 0x1f | 0x22 | 0x23 | 0x24 | 0x25 | 0x26 | 0x28 => ()
    0x06 => ignore(r.component_option())
    0x09 => {
      ignore(self.result_type())
      self.canonical_options()
    }
    0x0a | 0x0b => {
      ignore(read_val_type(r))
      ignore(r.read_u32())
    }
    0x0c | 0x29 | 0x2a | 0x2b | 0x2c | 0x2d => r.component_expect(0)
    0x0f | 0x10 | 0x16 | 0x17 => {
      ignore(self.canonical_index("canonical-type", 3))
      self.canonical_options()
    }
    0x11 | 0x12 | 0x18 | 0x19 => {
      ignore(self.canonical_index("canonical-type", 3))
      ignore(r.component_option())
    }
    0x1c | 0x1d => self.canonical_options()
    0x20 | 0x21 => {
      r.component_expect(0)
      ignore(self.canonical_index("canonical-memory", 0x102))
    }
    0x27 => {
      ignore(self.canonical_index("canonical-core-type", 0x110))
      ignore(self.canonical_index("canonical-table", 0x101))
    }
    0x40 | 0x41 | 0x42 => {
      ignore(r.component_option())
      if tag != 0x42 {
        ignore(self.canonical_index("canonical-core-type", 0x110))
      }
      if tag == 0x41 {
        ignore(self.canonical_index("canonical-table", 0x101))
      }
    }
    _ => raise InvalidBinary("unknown canonical function opcode \{tag}")
  }
  ignore(self.scope.add(0x100, component_item("core func")))
}

///|
fn ComponentReader::start(self : ComponentReader) -> Unit raise WasmError {
  ignore(self.canonical_index("start", 1))
  for _ in 0..<self.r.read_count() {
    ignore(self.canonical_index("start-arg", 2))
  }
  let results = self.r.read_u32()
  guard results <= 1U else {
    raise InvalidBinary("start result count exceeds one")
  }
  if results == 1U {
    ignore(self.scope.add(2, component_item("value")))
  }
}

///|
fn ComponentReader::value(self : ComponentReader) -> Unit raise WasmError {
  let (signature, value_type) = self.typed_value()
  let size = self.r.read_u32()
  guard size <= self.r.remaining().reinterpret_as_uint() else {
    raise InvalidBinary("value payload exceeds section bounds")
  }
  let end = self.r.pos + size.reinterpret_as_int()
  let payload = BinReader::slice(self.r.data, self.r.pos, end)
  errdefer {
    self.r.pos = payload.pos
  }
  read_component_value(payload, value_type, 0)
  self.r.pos = payload.pos
  guard payload.eof() else {
    raise InvalidBinary("trailing bytes in value payload")
  }
  ignore(self.scope.add(2, component_item(signature)))
}
