///|
priv struct ValidationTypes {
  defs : Array[SubType]
  // Each recursive group is interned using relative indices for its members.
  canonical : Array[UInt32]
}

///|
fn[A] validation_at(
  items : Array[A],
  idx : UInt32,
  space : String,
) -> A raise WasmError {
  guard idx < items.length().reinterpret_as_uint() else {
    raise InvalidInput("unknown \{space} index \{idx} (size \{items.length()})")
  }
  items[idx.reinterpret_as_int()]
}

///|
fn validation_ref(ty : ValType) -> (Bool, HeapType)? {
  match ty {
    Ref(h) => Some((false, h))
    RefNull(h) => Some((true, h))
    ShortRef(b) => Some((true, Abstract(b)))
    _ => None
  }
}

///|
fn validation_ref_type(nullable : Bool, heap : HeapType) -> ValType {
  if nullable {
    RefNull(heap)
  } else {
    Ref(heap)
  }
}

///|
fn validation_check_heap(h : HeapType, end : UInt32) -> Unit raise WasmError {
  match h {
    Concrete(i) if i < end => ()
    Concrete(i) =>
      raise InvalidInput("unknown type index \{i} (visible types \{end})")
    Abstract(b) if is_short_ref_byte(b) => ()
    Abstract(b) =>
      raise InvalidInput("invalid abstract heap type \{b.to_int()}")
  }
}

///|
fn ValidationTypes::check_val(
  self : ValidationTypes,
  val : ValType,
) -> Unit raise WasmError {
  if validation_ref(val) is Some((_, heap)) {
    validation_check_heap(heap, self.defs.length().reinterpret_as_uint())
  }
}

///|
fn validation_defaultable(ty : ValType) -> Bool {
  !(ty is Ref(_))
}

///|
fn validation_unpack(ty : StorageType) -> ValType {
  match ty {
    Val(v) => v
    I8 | I16 => I32
  }
}

///|
fn ValidationTypes::heap_root(self : ValidationTypes, h : HeapType) -> Byte {
  match h {
    Concrete(i) =>
      match self.defs[i.reinterpret_as_int()].comp {
        Func(_, _) => b'\x70'
        Struct(_) | Array(_) => b'\x6E'
      }
    Abstract(b'\x70' | b'\x73') => b'\x70' // func, nofunc
    Abstract(b'\x6F' | b'\x72') => b'\x6F' // extern, noextern
    Abstract(b'\x69' | b'\x74') => b'\x69' // exn, noexn
    Abstract(_) => b'\x6E' // any and its subtypes
  }
}

///|
fn ValidationTypes::heap_matches(
  self : ValidationTypes,
  actual : HeapType,
  expected : HeapType,
) -> Bool {
  match (actual, expected) {
    (Abstract(a), Abstract(b)) =>
      a == b ||
      (match b {
        b'\x6E' =>
          a == b'\x6D' ||
          a == b'\x6C' ||
          a == b'\x6B' ||
          a == b'\x6A' ||
          a == b'\x71'
        b'\x6D' => a == b'\x6C' || a == b'\x6B' || a == b'\x6A' || a == b'\x71'
        b'\x6C' | b'\x6B' | b'\x6A' => a == b'\x71'
        b'\x70' => a == b'\x73'
        b'\x6F' => a == b'\x72'
        b'\x69' => a == b'\x74'
        _ => false
      })
    (Abstract(a), Concrete(_)) =>
      (a == b'\x71' && self.heap_root(expected) == b'\x6E') ||
      (a == b'\x73' && self.heap_root(expected) == b'\x70')
    (Concrete(i), Abstract(b)) => {
      let root : HeapType = match self.defs[i.reinterpret_as_int()].comp {
        Func(_, _) => Abstract(b'\x70')
        Struct(_) => Abstract(b'\x6B')
        Array(_) => Abstract(b'\x6A')
      }
      self.heap_matches(root, Abstract(b))
    }
    (Concrete(a), Concrete(b)) => {
      let expected_id = self.canonical[b.reinterpret_as_int()]
      for idx = a.reinterpret_as_int() {
        if self.canonical[idx] == expected_id {
          return true
        }
        match self.defs[idx].supers.get(0) {
          Some(parent) => continue parent.reinterpret_as_int()
          None => return false
        }
      }
    }
  }
}

///|
fn ValidationTypes::matches(
  self : ValidationTypes,
  actual : ValType,
  expected : ValType,
) -> Bool {
  if actual == expected {
    return true
  }
  match (validation_ref(actual), validation_ref(expected)) {
    (Some((an, a)), Some((bn, b))) => (!an || bn) && self.heap_matches(a, b)
    _ => false
  }
}

///|
fn ValidationTypes::require(
  self : ValidationTypes,
  actual : ValType,
  expected : ValType,
) -> Unit raise WasmError {
  guard self.matches(actual, expected) else {
    raise InvalidInput(
      "type mismatch: expected \{@debug.to_string(expected)}, found \{@debug.to_string(actual)}",
    )
  }
}

///|
fn ValidationTypes::match_list(
  self : ValidationTypes,
  actual : Array[ValType],
  expected : Array[ValType],
) -> Bool {
  if actual.length() != expected.length() {
    return false
  }
  for i, t in actual {
    if !self.matches(t, expected[i]) {
      return false
    }
  }
  true
}

///|
fn ValidationTypes::match_storage(
  self : ValidationTypes,
  actual : StorageType,
  expected : StorageType,
) -> Bool {
  match (actual, expected) {
    (Val(a), Val(b)) => self.matches(a, b)
    _ => actual == expected
  }
}

///|
fn ValidationTypes::match_field(
  self : ValidationTypes,
  actual : FieldType,
  expected : FieldType,
) -> Bool {
  actual.mutable == expected.mutable &&
  self.match_storage(actual.storage, expected.storage) &&
  (!actual.mutable || self.match_storage(expected.storage, actual.storage))
}

///|
fn ValidationTypes::match_composite(
  self : ValidationTypes,
  actual : CompType,
  expected : CompType,
) -> Bool {
  match (actual, expected) {
    (Func(ap, ar), Func(bp, br)) =>
      self.match_list(bp, ap) && self.match_list(ar, br)
    (Array(a), Array(b)) => self.match_field(a, b)
    (Struct(a), Struct(b)) => {
      if a.length() < b.length() {
        return false
      }
      for i, field in b {
        if !self.match_field(a[i], field) {
          return false
        }
      }
      true
    }
    _ => false
  }
}

///|
fn ValidationTypes::write_index_key(
  self : ValidationTypes,
  w : BinWriter,
  idx : UInt32,
  start : UInt32,
) -> Unit {
  if idx < start {
    w.write_byte(b'\x00')
    w.write_u32(self.canonical[idx.reinterpret_as_int()])
  } else {
    w.write_byte(b'\x01')
    w.write_u32(idx - start)
  }
}

///|
fn ValidationTypes::write_val_key(
  self : ValidationTypes,
  w : BinWriter,
  ty : ValType,
  start : UInt32,
  end : UInt32,
) -> Unit raise WasmError {
  match ty {
    I32 => w.write_byte(b'\x7F')
    I64 => w.write_byte(b'\x7E')
    F32 => w.write_byte(b'\x7D')
    F64 => w.write_byte(b'\x7C')
    V128 => w.write_byte(b'\x7B')
    ShortRef(_) | RefNull(_) | Ref(_) => {
      guard validation_ref(ty) is Some((nullable, h)) else {
        raise InvalidInput("expected reference type")
      }
      validation_check_heap(h, end)
      w.write_byte(if nullable { b'\x63' } else { b'\x64' })
      match h {
        Abstract(b) => w.write_byte(b)
        Concrete(i) => self.write_index_key(w, i, start)
      }
    }
  }
}

///|
fn ValidationTypes::write_field_key(
  self : ValidationTypes,
  w : BinWriter,
  ty : FieldType,
  start : UInt32,
  end : UInt32,
) -> Unit raise WasmError {
  w.write_byte(if ty.mutable { b'\x01' } else { b'\x00' })
  match ty.storage {
    I8 => w.write_byte(b'\x78')
    I16 => w.write_byte(b'\x77')
    Val(v) => self.write_val_key(w, v, start, end)
  }
}

///|
fn ValidationTypes::write_sub_key(
  self : ValidationTypes,
  w : BinWriter,
  ty : SubType,
  start : UInt32,
  end : UInt32,
  idx : UInt32,
) -> Unit raise WasmError {
  guard ty.supers.length() <= 1 else {
    raise InvalidInput("multiple declared supertypes")
  }
  w.write_byte(if ty.is_final { b'\x01' } else { b'\x00' })
  w.write_u32(ty.supers.length().reinterpret_as_uint())
  for parent in ty.supers {
    guard parent < idx else {
      raise InvalidInput("supertype \{parent} must precede subtype \{idx}")
    }
    self.write_index_key(w, parent, start)
  }
  match ty.comp {
    Func(params, results) => {
      w.write_byte(b'\x60')
      for list in [params, results] {
        w.write_u32(list.length().reinterpret_as_uint())
        for val in list {
          self.write_val_key(w, val, start, end)
        }
      }
    }
    Struct(fields) => {
      w.write_byte(b'\x5F')
      w.write_u32(fields.length().reinterpret_as_uint())
      for field in fields {
        self.write_field_key(w, field, start, end)
      }
    }
    Array(field) => {
      w.write_byte(b'\x5E')
      self.write_field_key(w, field, start, end)
    }
  }
}

///|
priv struct TypeInterner {
  groups : Map[Bytes, UInt32]
  mut next : UInt32
}

///|
fn ValidationTypes::new(
  groups : Array[RecGroup],
  pool~ : TypeInterner = { groups: Map([]), next: 0U, },
) -> ValidationTypes raise WasmError {
  let self : ValidationTypes = { defs: [], canonical: [], }
  let group_ids = pool.groups
  let depths : Array[Int32] = []
  for group in groups {
    let start = self.defs.length().reinterpret_as_uint()
    let size = group.subtypes.length().reinterpret_as_uint()
    let end = start + size
    let w = BinWriter::new()
    w.write_u32(size)
    for i, ty in group.subtypes {
      let idx = start + i.reinterpret_as_uint()
      try self.write_sub_key(w, ty, start, end, idx) catch {
        e =>
          raise InvalidInput("type section, type \{idx}: \{error_message(e)}")
      } noraise {
        _ => self.defs.push(ty)
      }
    }
    let key = w.to_bytes()
    let id = match group_ids.get(key) {
      Some(id) => id
      None => {
        let base = pool.next
        pool.next += size
        group_ids[key] = base
        base
      }
    }
    for i in 0U..<size {
      self.canonical.push(id + i)
    }
    for i, ty in group.subtypes {
      let idx = start + i.reinterpret_as_uint()
      let depth = match ty.supers.get(0) {
        None => 0
        Some(parent) => {
          let p = parent.reinterpret_as_int()
          let supertype = self.defs[p]
          guard !supertype.is_final else {
            raise InvalidInput(
              "type section, type \{idx}: supertype \{parent} is final",
            )
          }
          guard self.match_composite(ty.comp, supertype.comp) else {
            raise InvalidInput(
              "type section, type \{idx}: incompatible composite type for supertype \{parent}",
            )
          }
          depths[p] + 1
        }
      }
      guard depth <= 63 else {
        raise InvalidInput(
          "type section, type \{idx}: subtyping depth exceeds 63",
        )
      }
      depths.push(depth)
    }
  }
  self
}

///|
fn ValidationTypes::func(
  self : ValidationTypes,
  idx : UInt32,
) -> (Array[ValType], Array[ValType]) raise WasmError {
  let ty = validation_at(self.defs, idx, "type")
  guard ty.comp is Func(params, results) else {
    raise InvalidInput("type \{idx} is not a function type")
  }
  (params, results)
}

///|
fn ValidationTypes::struct_fields(
  self : ValidationTypes,
  idx : UInt32,
) -> Array[FieldType] raise WasmError {
  let ty = validation_at(self.defs, idx, "type")
  guard ty.comp is Struct(fields) else {
    raise InvalidInput("type \{idx} is not a struct type")
  }
  fields
}

///|
fn ValidationTypes::array_field(
  self : ValidationTypes,
  idx : UInt32,
) -> FieldType raise WasmError {
  let ty = validation_at(self.defs, idx, "type")
  guard ty.comp is Array(field) else {
    raise InvalidInput("type \{idx} is not an array type")
  }
  field
}
