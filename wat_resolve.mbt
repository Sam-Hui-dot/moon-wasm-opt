///|
priv struct WatIndex {
  names : Map[String, UInt32]
  kind : String
  mut count : UInt32
}

///|
fn WatIndex::new(kind : String) -> WatIndex {
  { names: Map([]), kind, count: 0U, }
}

///|
fn WatIndex::bind(self : WatIndex, name : WatNode?) -> UInt32 raise WatError {
  let idx = self.count
  if name is Some(node) {
    let key = node.word()
    guard self.names.get(key) is None else {
      node.pos.fail("duplicate \{self.kind} identifier \{key}")
    }
    self.names[key] = idx
  }
  self.count += 1U
  idx
}

///|
fn WatIndex::resolve(self : WatIndex, node : WatNode) -> UInt32 raise WatError {
  let word = node.word()
  if word.has_prefix("$") {
    guard self.names.get(word) is Some(index) else {
      node.pos.fail("unknown \{self.kind} identifier \{word}")
    }
    index
  } else {
    node.u32()
  }
}

///|
priv struct WatContext {
  types : WatIndex
  funcs : WatIndex
  tables : WatIndex
  memories : WatIndex
  tags : WatIndex
  globals : WatIndex
  elems : WatIndex
  datas : WatIndex
  groups : Array[RecGroup]
  flat : Array[SubType]
  fields : Map[UInt32, WatIndex]
  // Used by instruction parsers when the binary format requires DataCount.
  mut data_count : Bool
}

///|
fn WatContext::new() -> WatContext {
  {
    types: WatIndex::new("type"),
    funcs: WatIndex::new("function"),
    tables: WatIndex::new("table"),
    memories: WatIndex::new("memory"),
    tags: WatIndex::new("tag"),
    globals: WatIndex::new("global"),
    elems: WatIndex::new("element"),
    datas: WatIndex::new("data"),
    groups: [],
    flat: [],
    fields: Map([]),
    data_count: false,
  }
}

///|
fn WatContext::space(
  self : WatContext,
  kind : String,
  pos : WatPos,
) -> WatIndex raise WatError {
  match kind {
    "type" => self.types
    "func" => self.funcs
    "table" => self.tables
    "memory" => self.memories
    "tag" => self.tags
    "global" => self.globals
    "elem" => self.elems
    "data" => self.datas
    _ => pos.fail("unknown declaration \{kind}")
  }
}

///|
fn wat_heap_name(word : String) -> Byte? {
  match word {
    "func" | "funcref" => Some(b'\x70')
    "extern" | "externref" => Some(b'\x6F')
    "any" | "anyref" => Some(b'\x6E')
    "eq" | "eqref" => Some(b'\x6D')
    "i31" | "i31ref" => Some(b'\x6C')
    "struct" | "structref" => Some(b'\x6B')
    "array" | "arrayref" => Some(b'\x6A')
    "none" | "nullref" => Some(b'\x71')
    "noextern" | "nullexternref" => Some(b'\x72')
    "nofunc" | "nullfuncref" => Some(b'\x73')
    "exn" | "exnref" => Some(b'\x69')
    "noexn" | "nullexnref" => Some(b'\x74')
    _ => None
  }
}

///|
fn WatContext::heap(
  self : WatContext,
  node : WatNode,
) -> HeapType raise WatError {
  let word = node.word()
  match wat_heap_name(word) {
    Some(b) if !word.has_suffix("ref") => Abstract(b)
    _ => Concrete(self.types.resolve(node))
  }
}

///|
fn WatContext::value(
  self : WatContext,
  node : WatNode,
) -> ValType raise WatError {
  match node.form {
    Word("i32") => I32
    Word("i64") => I64
    Word("f32") => F32
    Word("f64") => F64
    Word("v128") => V128
    Word(word) if word.has_suffix("ref") && wat_heap_name(word) is Some(b) =>
      ShortRef(b)
    List(items) if node.head() == "ref" => {
      let c = { items, pos: node.pos, next: 1, }
      let nullable = c.take_word("null")
      let h = self.heap(c.take())
      c.end()
      if nullable {
        RefNull(h)
      } else {
        Ref(h)
      }
    }
    _ => node.pos.fail("expected a value type")
  }
}

///|
fn WatContext::ref_value(
  self : WatContext,
  node : WatNode,
) -> ValType raise WatError {
  let ty = self.value(node)
  guard validation_ref(ty) is Some(_) else {
    node.pos.fail("expected a reference type")
  }
  ty
}

///|
fn WatContext::storage(
  self : WatContext,
  node : WatNode,
) -> StorageType raise WatError {
  match node.form {
    Word("i8") => I8
    Word("i16") => I16
    _ => Val(self.value(node))
  }
}

///|
fn WatContext::field(
  self : WatContext,
  node : WatNode,
) -> FieldType raise WatError {
  if node.form is List(items) && node.head() == "mut" {
    let c = { items, pos: node.pos, next: 1, }
    let storage = self.storage(c.take())
    c.end()
    { mutable: true, storage, }
  } else {
    { mutable: false, storage: self.storage(node), }
  }
}

///|
fn WatContext::globalsig(
  self : WatContext,
  node : WatNode,
) -> GlobalType raise WatError {
  if node.form is List(items) && node.head() == "mut" {
    let c = { items, pos: node.pos, next: 1, }
    let val_type = self.value(c.take())
    c.end()
    { mutable: true, val_type, }
  } else {
    { mutable: false, val_type: self.value(node), }
  }
}

///|
priv struct WatSignature {
  params : Array[ValType]
  names : Array[WatNode?]
  results : Array[ValType]
  index : UInt32?
}

///|
fn WatContext::bindings(
  self : WatContext,
  c : WatCursor,
  allow_name : Bool,
  types : Array[ValType],
  names : Array[WatNode?],
) -> Unit raise WatError {
  if allow_name && c.id() is Some(name) {
    types.push(self.value(c.take()))
    names.push(Some(name))
    c.end()
  } else {
    while c.peek() is Some(_) {
      types.push(self.value(c.take()))
      names.push(None)
    }
  }
}

///|
fn WatContext::signature(
  self : WatContext,
  c : WatCursor,
  allow_type : Bool,
  allow_names : Bool,
) -> WatSignature raise WatError {
  let index = if allow_type && c.take_group("type") is Some(t) {
    let index = self.types.resolve(t.take())
    t.end()
    Some(index)
  } else {
    None
  }
  let params = []
  let names = []
  let results = []
  while c.take_group("param") is Some(p) {
    self.bindings(p, allow_names, params, names)
  }
  while c.take_group("result") is Some(r) {
    self.bindings(r, false, results, [])
  }
  { params, names, results, index, }
}

///|
fn wat_normalize_val(ty : ValType) -> ValType {
  match ty {
    ShortRef(b) => RefNull(Abstract(b))
    _ => ty
  }
}

///|
fn wat_equal_values(lhs : Array[ValType], rhs : Array[ValType]) -> Bool {
  if lhs.length() != rhs.length() {
    return false
  }
  for i, ty in lhs {
    if wat_normalize_val(ty) != wat_normalize_val(rhs[i]) {
      return false
    }
  }
  true
}

///|
fn WatContext::type_use(
  self : WatContext,
  sig : WatSignature,
  pos : WatPos,
) -> (UInt32, Int32) raise WatError {
  if sig.index is Some(idx) {
    let actual = self.flat.get(idx.reinterpret_as_int())
    if actual is Some({ comp: Func(p, r), .. }) {
      guard (sig.params.is_empty() && sig.results.is_empty()) ||
        (wat_equal_values(p, sig.params) && wat_equal_values(r, sig.results)) else {
        pos.fail("inline signature conflicts with the referenced type")
      }
      return (idx, p.length())
    }
    // Keep a raw explicit index for the static validator to diagnose.
    guard sig.params.is_empty() && sig.results.is_empty() else {
      pos.fail("type use must reference a function signature")
    }
    return (idx, 0)
  }
  let mut idx = 0U
  for group in self.groups {
    // A matching signature within a multi-member recursion group has a
    // different defined type from the implicit singleton function type.
    if group.subtypes is [{ is_final: true, supers: [], comp: Func(p, r), .. }] &&
      wat_equal_values(p, sig.params) &&
      wat_equal_values(r, sig.results) {
      return (idx, p.length())
    }
    idx += group.subtypes.length().reinterpret_as_uint()
  }
  let ty = {
    is_final: true,
    explicit_sub: false,
    supers: [],
    comp: Func(sig.params, sig.results),
  }
  self.flat.push(ty)
  self.groups.push({ explicit_rec: false, subtypes: [ty], })
  (idx, sig.params.length())
}

///|
fn WatContext::block_signature(
  self : WatContext,
  c : WatCursor,
) -> BlockType raise WatError {
  let sig = self.signature(c, true, false)
  if sig.index is None && sig.params.is_empty() {
    match sig.results {
      [] => return Empty
      [ty] => return Val(ty)
      _ => ()
    }
  }
  let (idx, _) = self.type_use(sig, c.pos)
  TypeIdx(idx)
}

///|
fn WatContext::type_decl(
  self : WatContext,
  c : WatCursor,
  index : UInt32,
) -> SubType raise WatError {
  ignore(c.id())
  let first = c.take()
  c.end()
  let explicit_sub = first.head() == "sub"
  let supers : Array[UInt32] = []
  let (final_, node) = if explicit_sub {
    let inner = { items: first.list(), pos: first.pos, next: 1, }
    let final_ = inner.take_word("final")
    while wat_index_ahead(inner) {
      supers.push(self.types.resolve(inner.take()))
    }
    let body = inner.take()
    inner.end()
    (final_, body)
  } else {
    (true, first)
  }
  let inner = { items: node.list(), pos: node.pos, next: 1, }
  let comp : CompType = match node.head() {
    "func" => {
      let sig = self.signature(inner, false, true)
      let names = WatIndex::new("parameter")
      for name in sig.names {
        ignore(names.bind(name))
      }
      Func(sig.params, sig.results)
    }
    "struct" => {
      let fields = WatIndex::new("field")
      let definitions = []
      while inner.take_group("field") is Some(f) {
        let name = f.id()
        if name is Some(_) {
          ignore(fields.bind(name))
          definitions.push(self.field(f.take()))
          f.end()
        } else {
          while f.peek() is Some(_) {
            ignore(fields.bind(None))
            definitions.push(self.field(f.take()))
          }
        }
      }
      self.fields[index] = fields
      Struct(definitions)
    }
    "array" => Array(self.field(inner.take()))
    _ => node.pos.fail("expected func, struct, or array type")
  }
  inner.end()
  { comp, is_final: final_, explicit_sub, supers, }
}
