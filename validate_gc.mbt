///|
fn validation_default_field(field : FieldType) -> Unit raise WasmError {
  guard validation_defaultable(validation_unpack(field.storage)) else {
    raise InvalidInput(
      "field requires an explicit value because its type is non-nullable",
    )
  }
}

///|
fn validation_mutable_field(field : FieldType) -> Unit raise WasmError {
  guard field.mutable else { raise InvalidInput("field is immutable") }
}

///|
fn validation_get_field(
  field : FieldType,
  packed : Bool,
) -> ValType raise WasmError {
  let is_packed = !(field.storage is Val(_))
  guard is_packed == packed else {
    raise InvalidInput("field get opcode does not match field packing")
  }
  validation_unpack(field.storage)
}

///|
fn ValidationExpr::struct_instr(
  self : ValidationExpr,
  instr : Instr,
) -> Unit raise WasmError {
  let ctx = self.ctx
  match instr {
    StructNew(idx) | StructNewDefault(idx) => {
      let fields = ctx.types.struct_fields(idx)
      if instr is StructNew(_) {
        for i = fields.length() - 1; i >= 0; i = i - 1 {
          self.pop(validation_unpack(fields[i].storage))
        }
      } else {
        for field in fields {
          validation_default_field(field)
        }
      }
      self.push(Ref(Concrete(idx)))
    }
    StructGet(idx, field_idx)
    | StructGetS(idx, field_idx)
    | StructGetU(idx, field_idx)
    | StructSet(idx, field_idx) => {
      let field = validation_at(
        ctx.types.struct_fields(idx),
        field_idx,
        "struct field",
      )
      let ref_ty : ValType = RefNull(Concrete(idx))
      if instr is StructSet(_, _) {
        validation_mutable_field(field)
        self.effect([ref_ty, validation_unpack(field.storage)], [])
      } else {
        let result = validation_get_field(field, !(instr is StructGet(_, _)))
        self.effect([ref_ty], [result])
      }
    }
    _ => raise InvalidInput("expected a struct instruction")
  }
}

///|
fn ValidationExpr::array_segment(
  self : ValidationExpr,
  idx : UInt32,
  segment : UInt32,
  is_data : Bool,
  init : Bool,
) -> Unit raise WasmError {
  let field = self.ctx.types.array_field(idx)
  let elem = validation_unpack(field.storage)
  if is_data {
    guard validation_ref(elem) is None else {
      raise InvalidInput(
        "data segment requires a numeric, vector or packed array element",
      )
    }
    self.check_data_index(segment)
  } else {
    let actual = validation_at(self.ctx.elems, segment, "element segment")
    self.ctx.types.require(actual, elem)
  }
  if init {
    validation_mutable_field(field)
    self.effect([RefNull(Concrete(idx)), I32, I32, I32], [])
  } else {
    self.effect([I32, I32], [Ref(Concrete(idx))])
  }
}

///|
fn ValidationExpr::array_instr(
  self : ValidationExpr,
  instr : Instr,
) -> Unit raise WasmError {
  let types = self.ctx.types
  match instr {
    ArrayNew(idx) | ArrayNewDefault(idx) | ArrayNewFixed(idx, _) => {
      let field = types.array_field(idx)
      let elem = validation_unpack(field.storage)
      match instr {
        ArrayNew(_) => {
          self.pop(I32)
          self.pop(elem)
        }
        ArrayNewDefault(_) => {
          validation_default_field(field)
          self.pop(I32)
        }
        ArrayNewFixed(_, count) => {
          // Only the finite portion of a polymorphic stack needs to be popped.
          let available = self.op_stack.length() - self.frame().height
          let actual = if count > available.reinterpret_as_uint() {
            guard self.frame().is_unreachable else {
              raise InvalidInput(
                "array.new_fixed requires \{count} values, found \{available}",
              )
            }
            available
          } else {
            count.reinterpret_as_int()
          }
          for _ in 0..<actual {
            self.pop(elem)
          }
        }
        _ => ()
      }
      self.push(Ref(Concrete(idx)))
    }
    ArrayGet(idx) | ArrayGetS(idx) | ArrayGetU(idx) => {
      let field = types.array_field(idx)
      let elem = validation_get_field(field, !(instr is ArrayGet(_)))
      self.effect([RefNull(Concrete(idx)), I32], [elem])
    }
    ArraySet(idx) | ArrayFill(idx) => {
      let field = types.array_field(idx)
      validation_mutable_field(field)
      let elem = validation_unpack(field.storage)
      let ref_ty : ValType = RefNull(Concrete(idx))
      if instr is ArraySet(_) {
        self.effect([ref_ty, I32, elem], [])
      } else {
        self.effect([ref_ty, I32, elem, I32], [])
      }
    }
    ArrayLen => self.effect([ShortRef(b'\x6A')], [I32])
    ArrayCopy(dst, src) => {
      let d = types.array_field(dst)
      let s = types.array_field(src)
      validation_mutable_field(d)
      guard types.match_storage(s.storage, d.storage) else {
        raise InvalidInput(
          "array.copy source storage does not match destination storage",
        )
      }
      self.effect(
        [RefNull(Concrete(dst)), I32, RefNull(Concrete(src)), I32, I32],
        [],
      )
    }
    ArrayNewData(idx, seg) => self.array_segment(idx, seg, true, false)
    ArrayNewElem(idx, seg) => self.array_segment(idx, seg, false, false)
    ArrayInitData(idx, seg) => self.array_segment(idx, seg, true, true)
    ArrayInitElem(idx, seg) => self.array_segment(idx, seg, false, true)
    _ => raise InvalidInput("expected an array instruction")
  }
}

///|
fn ValidationExpr::br_on_cast(
  self : ValidationExpr,
  flags : Byte,
  depth : UInt32,
  from : HeapType,
  to : HeapType,
  on_fail : Bool,
) -> Unit raise WasmError {
  let bits = flags.to_int()
  guard bits <= 3 else {
    raise InvalidInput("invalid br_on_cast flags \{bits}")
  }
  let src_null = (bits & 1) != 0
  let dst_null = (bits & 2) != 0
  let src = validation_ref_type(src_null, from)
  let dst = validation_ref_type(dst_null, to)
  let diff = validation_ref_type(src_null && !dst_null, from)
  let types = self.ctx.types
  types.check_val(src)
  types.check_val(dst)
  types.require(dst, src)
  let label = self.branch_types(depth)
  let last = label.length() - 1
  guard last >= 0 else {
    raise InvalidInput("br_on_cast target has no result for the reference")
  }
  types.require(if on_fail { diff } else { dst }, label[last])
  self.pop(src)
  self.branch_fallthrough(label, last)
  self.push(if on_fail { dst } else { diff })
}

///|
fn ValidationExpr::convert_ref(
  self : ValidationExpr,
  from : Byte,
  to : Byte,
) -> Unit raise WasmError {
  let value = self.pop_ref()
  self.require_operand(value, ShortRef(from))
  let result : ValidationOperand = match value {
    Known(Ref(_)) => Known(Ref(Abstract(to)))
    Known(_) => Known(RefNull(Abstract(to)))
    _ => UnknownRef(Some(Abstract(to)))
  }
  self.op_stack.push(result)
}

///|
fn ValidationExpr::gc(
  self : ValidationExpr,
  instr : Instr,
) -> Unit raise WasmError {
  match instr {
    StructNew(_)
    | StructNewDefault(_)
    | StructGet(_, _)
    | StructGetS(_, _)
    | StructGetU(_, _)
    | StructSet(_, _) => self.struct_instr(instr)
    ArrayNew(_)
    | ArrayNewDefault(_)
    | ArrayNewFixed(_, _)
    | ArrayNewData(_, _)
    | ArrayNewElem(_, _)
    | ArrayGet(_)
    | ArrayGetS(_)
    | ArrayGetU(_)
    | ArraySet(_)
    | ArrayLen
    | ArrayFill(_)
    | ArrayCopy(_, _)
    | ArrayInitData(_, _)
    | ArrayInitElem(_, _) => self.array_instr(instr)
    RefTest(heap) | RefTestNull(heap) | RefCast(heap) | RefCastNull(heap) => {
      let types = self.ctx.types
      types.check_val(RefNull(heap))
      self.pop(ShortRef(types.heap_root(heap)))
      match instr {
        RefCast(_) => self.push(Ref(heap))
        RefCastNull(_) => self.push(RefNull(heap))
        _ => self.push(I32)
      }
    }
    BrOnCast(flags, depth, from, to) =>
      self.br_on_cast(flags, depth, from, to, false)
    BrOnCastFail(flags, depth, from, to) =>
      self.br_on_cast(flags, depth, from, to, true)
    AnyConvertExtern => self.convert_ref(b'\x6F', b'\x6E')
    ExternConvertAny => self.convert_ref(b'\x6E', b'\x6F')
    RefI31 => self.effect([I32], [Ref(Abstract(b'\x6C'))])
    I31GetS | I31GetU => self.effect([ShortRef(b'\x6C')], [I32])
    _ => raise InvalidInput("expected a WasmGC instruction")
  }
}
