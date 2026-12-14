///|
fn InterpModule::ref_matches(
  self : InterpModule,
  value : InterpValue,
  nullable : Bool,
  heap : HeapType,
) -> Bool {
  match value {
    Null => nullable
    I31(v) =>
      v >= -1073741824 &&
      v <= 1073741823 &&
      self.types.heap_matches(Abstract(b'\x6C'), heap)
    Reference(r) if physical_equal(r.owner, self.owner) => {
      let actual : HeapType = match r.kind {
        Func(f) =>
          return interp_heap_matches(f.types, Concrete(f.tid), self.types, heap)
        Object(types, t, _) =>
          return interp_heap_matches(types, Concrete(t), self.types, heap)
        Exception(_, _) => Abstract(b'\x69')
        Extern(_) | HostExtern(_) => Abstract(b'\x6F')
        HostAny(_) => Abstract(b'\x6E')
      }
      self.types.heap_matches(actual, heap)
    }
    _ => false
  }
}

///|
/// Create or retrieve an opaque host externref with a store-local identity.
pub fn InterpInstance::extern_reference(
  self : InterpInstance,
  id : String,
) -> InterpValue {
  let self = self.state
  match self.extern_refs.get(id) {
    Some(value) => value
    None => {
      let value : InterpValue = Reference({
        owner: self.owner,
        kind: HostExtern(id),
      })
      self.extern_refs[id] = value
      value
    }
  }
}

///|
fn interp_object(value : InterpValue) -> Array[InterpValue] raise Trap {
  guard value is Reference({ kind: Object(_, _, values), .. }) else {
    raise NullReference
  }
  values
}

///|
fn InterpModule::new_object(
  self : InterpModule,
  t : UInt32,
  values : Array[InterpValue],
) -> InterpValue {
  Reference({ owner: self.owner, kind: Object(self.types, t, values), })
}

///|
fn interp_pack(value : InterpValue, storage : StorageType) -> InterpValue {
  match storage {
    I8 => Int32(value.i32() & 255)
    I16 => Int32(value.i32() & 65535)
    Val(_) => value
  }
}

///|
fn interp_unpack(
  value : InterpValue,
  storage : StorageType,
  signed : Bool,
) -> InterpValue {
  match storage {
    I8 if signed => Int32(value.i32() << 24 >> 24)
    I16 if signed => Int32(value.i32() << 16 >> 16)
    _ => value
  }
}

///|
fn InterpModule::array_storage(
  self : InterpModule,
  t : UInt32,
) -> StorageType raise Trap {
  guard self.types.defs[t.reinterpret_as_int()].comp is Array(field) else {
    raise InvalidArgument("expected array type")
  }
  field.storage
}

///|
fn InterpModule::struct_fields(
  self : InterpModule,
  t : UInt32,
) -> Array[FieldType] raise Trap {
  guard self.types.defs[t.reinterpret_as_int()].comp is Struct(fields) else {
    raise InvalidArgument("expected struct type")
  }
  fields
}

///|
fn Interpreter::allocation(self : Interpreter, n : UInt64) -> Unit raise Trap {
  guard n <= self.instance.limits.max_elements.to_uint64() else {
    raise ResourceLimit
  }
  self.charge(n)
}

///|
fn interp_storage_width(storage : StorageType) -> Int32 {
  match storage {
    I8 => 1
    I16 => 2
    Val(I32 | F32) => 4
    Val(I64 | F64) => 8
    Val(_) => 16
  }
}

///|
fn interp_data_value(
  data : Bytes,
  offset : Int32,
  width : Int32,
  storage : StorageType,
) -> InterpValue {
  fn read(start : Int32, n : Int32) -> UInt64 {
    let mut bits = 0UL
    for k in 0..<n {
      bits = bits | (data[start + k].to_int().to_uint64() << (8 * k))
    }
    bits
  }
  let lo = read(offset, width.min(8))
  match storage {
    Val(I64) => Int64(lo.reinterpret_as_int64())
    Val(F32) => Float32(lo.to_uint())
    Val(F64) => Float64(lo)
    Val(V128) => Vector128(lo, read(offset + 8, 8))
    _ => Int32(lo.to_int())
  }
}

///|
fn Interpreter::gc_instruction(
  self : Interpreter,
  stack : Array[InterpValue],
  ins : Instr,
) -> Unit raise Trap {
  let inst = self.instance
  match ins {
    StructNew(t) | StructNewDefault(t) => {
      let fields = inst.struct_fields(t)
      self.allocation(fields.length().to_uint64())
      let values = if ins is StructNewDefault(_) {
        fields.map(f => interp_default(validation_unpack(f.storage)))
      } else {
        let values = interp_take(stack, fields.length())
        for i, f in fields {
          values[i] = interp_pack(values[i], f.storage)
        }
        values
      }
      stack.push(inst.new_object(t, values))
    }
    StructGet(t, i) | StructGetS(t, i) | StructGetU(t, i) => {
      let fields = inst.struct_fields(t)
      let values = interp_object(interp_pop(stack))
      let j = i.reinterpret_as_int()
      stack.push(
        interp_unpack(values[j], fields[j].storage, ins is StructGetS(_, _)),
      )
    }
    StructSet(t, i) => {
      let field = inst.struct_fields(t)[i.reinterpret_as_int()]
      let value = interp_pack(interp_pop(stack), field.storage)
      let values = interp_object(interp_pop(stack))
      values[i.reinterpret_as_int()] = value
    }
    ArrayNew(t) | ArrayNewDefault(t) => {
      let storage = inst.array_storage(t)
      let n = interp_index(stack)
      self.allocation(n)
      let value = if ins is ArrayNewDefault(_) {
        interp_default(validation_unpack(storage))
      } else {
        interp_pack(interp_pop(stack), storage)
      }
      stack.push(inst.new_object(t, Array::make(n.to_int(), value)))
    }
    ArrayNewFixed(t, n) => {
      let storage = inst.array_storage(t)
      self.allocation(n.to_uint64())
      let values = interp_take(stack, n.reinterpret_as_int())
      for i, value in values {
        values[i] = interp_pack(value, storage)
      }
      stack.push(inst.new_object(t, values))
    }
    ArrayNewData(t, segment) | ArrayInitData(t, segment) => {
      let storage = inst.array_storage(t)
      let width = interp_storage_width(storage)
      let data = inst.data[segment.reinterpret_as_int()]
      let n = interp_index(stack)
      let offset = interp_index(stack)
      let is_init = ins is ArrayInitData(_, _)
      let (values, dst) = if is_init {
        let dst = interp_index(stack)
        let values = interp_object(interp_pop(stack))
        (values, interp_range(dst, n, values.length(), ArrayOutOfBounds))
      } else {
        ([], 0)
      }
      let from = interp_range(
        offset,
        n * width.to_uint64(),
        data.length(),
        MemoryOutOfBounds,
      )
      self.allocation(n)
      if is_init {
        for i in 0..<n.to_int() {
          values[dst + i] = interp_data_value(
            data,
            from + i * width,
            width,
            storage,
          )
        }
      } else {
        let values = Array::makei(n.to_int(), i => {
          interp_data_value(data, from + i * width, width, storage)
        })
        stack.push(inst.new_object(t, values))
      }
    }
    ArrayNewElem(t, segment) | ArrayInitElem(t, segment) => {
      let src = inst.elems[segment.reinterpret_as_int()]
      let n = interp_index(stack)
      let si = interp_index(stack)
      let is_init = ins is ArrayInitElem(_, _)
      let (values, to) = if is_init {
        let dst = interp_index(stack)
        let values = interp_object(interp_pop(stack))
        (values, interp_range(dst, n, values.length(), ArrayOutOfBounds))
      } else {
        ([], 0)
      }
      let from = interp_range(si, n, src.length(), TableOutOfBounds)
      self.allocation(n)
      if is_init {
        interp_copy(values, to, src, from, n.to_int())
      } else {
        stack.push(
          inst.new_object(t, Array::makei(n.to_int(), i => src[from + i])),
        )
      }
    }
    ArrayGet(t) | ArrayGetS(t) | ArrayGetU(t) => {
      let i = interp_index(stack)
      let values = interp_object(interp_pop(stack))
      let i = interp_range(i, 1UL, values.length(), ArrayOutOfBounds)
      let storage = inst.array_storage(t)
      stack.push(interp_unpack(values[i], storage, ins is ArrayGetS(_)))
    }
    ArraySet(t) => {
      let value = interp_pack(interp_pop(stack), inst.array_storage(t))
      let i = interp_index(stack)
      let values = interp_object(interp_pop(stack))
      let i = interp_range(i, 1UL, values.length(), ArrayOutOfBounds)
      values[i] = value
    }
    ArrayLen => stack.push(Int32(interp_object(interp_pop(stack)).length()))
    ArrayFill(t) => {
      let n = interp_index(stack)
      let value = interp_pack(interp_pop(stack), inst.array_storage(t))
      let i = interp_index(stack)
      let values = interp_object(interp_pop(stack))
      let to = interp_range(i, n, values.length(), ArrayOutOfBounds)
      self.charge(n)
      for j in 0..<n.to_int() {
        values[to + j] = value
      }
    }
    ArrayCopy(_, _) => {
      let n = interp_index(stack)
      let si = interp_index(stack)
      let src = interp_object(interp_pop(stack))
      let di = interp_index(stack)
      let dst = interp_object(interp_pop(stack))
      let from = interp_range(si, n, src.length(), ArrayOutOfBounds)
      let to = interp_range(di, n, dst.length(), ArrayOutOfBounds)
      self.charge(n)
      interp_copy(dst, to, src, from, n.to_int())
    }
    RefTest(t) | RefTestNull(t) => {
      let value = interp_pop(stack)
      stack.push(interp_bool(inst.ref_matches(value, ins is RefTestNull(_), t)))
    }
    RefCast(t) | RefCastNull(t) => {
      guard inst.ref_matches(
        stack[stack.length() - 1],
        ins is RefCastNull(_),
        t,
      ) else {
        raise CastFailure
      }
    }
    RefI31 => {
      let v = interp_pop(stack).i32()
      stack.push(I31(v << 1 >> 1))
    }
    I31GetS | I31GetU => {
      guard interp_pop(stack) is I31(v) else { raise NullReference }
      stack.push(Int32(if ins is I31GetS { v } else { v & 0x7FFFFFFF }))
    }
    ExternConvertAny => {
      let v = interp_pop(stack)
      stack.push(
        match v {
          Null => Null
          Reference({ kind: HostAny(r), .. }) => Reference(r)
          _ => Reference({ owner: inst.owner, kind: Extern(v), })
        },
      )
    }
    AnyConvertExtern => {
      let v = interp_pop(stack)
      stack.push(
        match v {
          Null => Null
          Reference({ kind: Extern(original), .. }) => original
          Reference({ kind: HostExtern(_), .. } as r) =>
            Reference({ owner: inst.owner, kind: HostAny(r), })
          _ => raise InvalidArgument("expected extern reference")
        },
      )
    }
    _ => raise Unsupported("GC instruction")
  }
}
