///|
/// A shared address space for linked modules. Registration changes future
/// lookups only. Existing imports retain the original function or cell.
pub struct InterpStore {
  priv owner : Ref[Unit]
  priv pool : TypeInterner
  priv modules : Array[InterpModule]
  priv registered : Map[String, InterpModule]
  priv extern_refs : Map[String, InterpValue]
}

///|
pub fn InterpStore::new() -> InterpStore {
  {
    owner: { val: (), },
    pool: { groups: Map([]), next: 0U, },
    modules: [],
    registered: Map([]),
    extern_refs: Map([]),
  }
}

///|
pub fn InterpStore::instantiate(
  self : InterpStore,
  bytes : Bytes,
  limits~ : InterpLimits = InterpLimits::default(),
) -> InterpInstance raise {
  instantiate_decoded(self, decode_module(bytes), limits, (_, _) => None)
}

///|
pub fn InterpStore::register(
  self : InterpStore,
  name : String,
  instance : InterpInstance,
) -> Unit raise Trap {
  guard physical_equal(self.owner, instance.state.owner) else {
    raise LinkError("instance belongs to another store")
  }
  self.registered[name] = instance.state
}

///|
/// Install typed no-op print functions so script output stays machine readable.
pub fn InterpStore::install_spectest(self : InterpStore) -> Unit raise {
  let bytes = wat_to_wasm(
    (
      #|(module
      #| (func (export "print"))
      #| (func (export "print_i32") (param i32))
      #| (func (export "print_i64") (param i64))
      #| (func (export "print_f32") (param f32))
      #| (func (export "print_f64") (param f64))
      #| (func (export "print_i32_f32") (param i32 f32))
      #| (func (export "print_f64_f64") (param f64 f64))
      #| (global (export "global_i32") i32 (i32.const 666))
      #| (global (export "global_i64") i64 (i64.const 666))
      #| (global (export "global_f32") f32 (f32.const 666.6))
      #| (global (export "global_f64") f64 (f64.const 666.6))
      #| (table (export "table") 10 20 funcref)
      #| (table (export "table64") i64 10 20 funcref)
      #| (memory (export "memory") 1 2))
    ),
  )
  self.register("spectest", self.instantiate(bytes))
}

///|
// Store indices avoid cycles between a module and its own function references.
priv struct InterpFunction {
  module_id : Int32
  index : Int32
  types : ValidationTypes
  tid : UInt32
}

///|
priv struct InterpTag {
  types : ValidationTypes
  tid : UInt32
  arity : Int32
}

///|
priv struct InterpGlobal {
  types : ValidationTypes
  ty : GlobalType
  mut value : InterpValue
}

///|
fn InterpModule::add_function(
  self : InterpModule,
  module_id : Int32,
  tid : UInt32,
) -> Unit {
  let f : InterpFunction = {
    module_id,
    index: self.func_refs.length(),
    types: self.types,
    tid,
  }
  self.func_refs.push(Reference({ owner: self.owner, kind: Func(f), }))
  self.func_types.push(tid)
}

///|
fn InterpModule::function(
  self : InterpModule,
  i : UInt32,
) -> InterpFunction raise Trap {
  guard self.func_refs[i.reinterpret_as_int()]
    is Reference({ kind: Func(f), .. }) else {
    raise InvalidArgument("expected function reference")
  }
  f
}

///|
// Only canonical IDs are comparable across modules. Follow declared parents
// using the defining module's local type indices.
fn interp_heap_matches(
  a : ValidationTypes,
  from : HeapType,
  b : ValidationTypes,
  to : HeapType,
) -> Bool {
  match (from, to) {
    (Concrete(x), Concrete(y)) => {
      let id = b.canonical[y.reinterpret_as_int()]
      for i = x.reinterpret_as_int() {
        if a.canonical[i] == id {
          return true
        }
        match a.defs[i].supers.get(0) {
          None => return false
          Some(parent) => continue parent.reinterpret_as_int()
        }
      }
    }
    (Abstract(_), _) => b.heap_matches(from, to)
    _ => a.heap_matches(from, to)
  }
}

///|
fn interp_type_matches(
  a : ValidationTypes,
  from : ValType,
  b : ValidationTypes,
  to : ValType,
) -> Bool {
  match (validation_ref(from), validation_ref(to)) {
    (Some((n, x)), Some((m, y))) => (!n || m) && interp_heap_matches(a, x, b, y)
    _ => from == to
  }
}

///|
fn interp_limits_match(
  actual : Limits,
  size : Int32,
  expected : Limits,
) -> Bool {
  (actual.flags.to_int() & 6) == (expected.flags.to_int() & 6) &&
  size.to_uint64() >= expected.min &&
  (match (actual.max, expected.max) {
    (_, None) => true
    (Some(a), Some(b)) => a <= b
    _ => false
  })
}

///|
fn InterpModule::link(
  self : InterpModule,
  source : InterpModule,
  imp : Import,
) -> Unit raise Trap {
  let name = "\{imp.mod_name}.\{imp.field_name}"
  guard source.exports.get(imp.field_name) is Some(exp) else {
    raise LinkError("unknown import \{name}")
  }
  let i = exp.idx.reinterpret_as_int()
  let error = Trap::LinkError("incompatible import type \{name}")
  match (imp.desc, exp.kind) {
    (Func(t), Func) => {
      let f = source.function(exp.idx)
      guard interp_heap_matches(
        f.types,
        Concrete(f.tid),
        self.types,
        Concrete(t),
      ) else {
        raise error
      }
      self.func_refs.push(source.func_refs[i])
      self.func_types.push(t)
    }
    (Global(t), Global) => {
      let g = source.globals[i]
      guard g.ty.mutable == t.mutable &&
        interp_type_matches(g.types, g.ty.val_type, self.types, t.val_type) &&
        (
          !t.mutable ||
          interp_type_matches(self.types, t.val_type, g.types, g.ty.val_type)
        ) else {
        raise error
      }
      self.globals.push(g)
    }
    (Table(t), Table) => {
      let tab = source.tables[i]
      guard interp_limits_match(tab.ty.limits, tab.values.length(), t.limits) &&
        interp_type_matches(
          tab.types,
          tab.ty.elem_type,
          self.types,
          t.elem_type,
        ) &&
        interp_type_matches(
          self.types,
          t.elem_type,
          tab.types,
          tab.ty.elem_type,
        ) else {
        raise error
      }
      self.tables.push(tab)
    }
    (Mem(t), Mem) => {
      let mem = source.memories[i]
      guard interp_limits_match(mem.ty, mem.bytes.length() / 65536, t) else {
        raise error
      }
      self.memories.push(mem)
    }
    (Tag(t), Tag) => {
      let tag = source.tags[i]
      guard tag.types.canonical[tag.tid.reinterpret_as_int()] ==
        self.types.canonical[t.type_idx.reinterpret_as_int()] else {
        raise error
      }
      self.tags.push(tag)
    }
    _ => raise error
  }
}

///|
pub fn InterpInstance::any_reference(
  self : InterpInstance,
  id : String,
) -> InterpValue {
  match self.extern_reference(id) {
    Reference(r) => Reference({ owner: self.state.owner, kind: HostAny(r), })
    _ => Null
  }
}
