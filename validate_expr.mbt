///|
priv enum ValidationOperand {
  Known(ValType)
  Bottom
  UnknownRef(HeapType?)
}

///|
priv struct ValidationFrame {
  height : Int32
  init_height : Int32
  params : Array[ValType]
  results : Array[ValType]
  label : Array[ValType]
  instrs : Array[Instr]
  else_body : Array[Instr]?
  location : InstructionLocation?
  mut next : Int32
  mut is_unreachable : Bool
}

///|
priv struct ValidationExpr {
  ctx : ValidationModule
  results : Array[ValType]
  locals : Array[ValType]
  initialized : Array[Bool]
  init_log : Array[Int32]
  op_stack : Array[ValidationOperand]
  frames : Array[ValidationFrame]
  const_expr : Bool
  missing_inputs : Array[ValType]?
}

///|
fn ValidationExpr::new(
  ctx : ValidationModule,
  results : Array[ValType],
  locals : Array[ValType],
  initialized : Array[Bool],
  const_expr : Bool,
) -> ValidationExpr {
  {
    ctx,
    results,
    locals,
    initialized,
    const_expr,
    init_log: [],
    op_stack: [],
    frames: [],
    missing_inputs: None,
  }
}

///|
fn ValidationExpr::frame(self : ValidationExpr) -> ValidationFrame {
  self.frames[self.frames.length() - 1]
}

///|
fn ValidationExpr::push(self : ValidationExpr, ty : ValType) -> Unit {
  self.op_stack.push(Known(ty))
}

///|
fn ValidationExpr::push_types(
  self : ValidationExpr,
  types : Array[ValType],
) -> Unit {
  for ty in types {
    self.push(ty)
  }
}

///|
fn ValidationExpr::at_top(
  self : ValidationExpr,
  depth : Int32,
) -> ValidationOperand raise WasmError {
  let frame = self.frame()
  let i = self.op_stack.length() - 1 - depth
  if i >= frame.height {
    self.op_stack[i]
  } else if frame.is_unreachable {
    Bottom
  } else {
    raise InvalidInput("operand stack underflow")
  }
}

///|
fn ValidationExpr::take(
  self : ValidationExpr,
) -> ValidationOperand raise WasmError {
  let value = self.at_top(0)
  if self.op_stack.length() > self.frame().height {
    ignore(self.op_stack.pop())
  }
  value
}

///|
fn ValidationExpr::require_operand(
  self : ValidationExpr,
  value : ValidationOperand,
  ty : ValType,
) -> Unit raise WasmError {
  match value {
    Bottom => if self.missing_inputs is Some(inputs) { inputs.push(ty) }
    Known(actual) => self.ctx.types.require(actual, ty)
    UnknownRef(heap) => {
      guard validation_ref(ty) is Some(_) else {
        raise InvalidInput(
          "type mismatch: expected \{@debug.to_string(ty)}, found reference",
        )
      }
      if heap is Some(h) {
        self.ctx.types.require(Ref(h), ty)
      }
    }
  }
}

///|
fn ValidationExpr::pop(
  self : ValidationExpr,
  ty : ValType,
) -> Unit raise WasmError {
  self.require_operand(self.take(), ty)
}

///|
fn ValidationExpr::pop_ref(
  self : ValidationExpr,
) -> ValidationOperand raise WasmError {
  match self.take() {
    Bottom => UnknownRef(None)
    UnknownRef(_) as value => value
    Known(ty) as value => {
      guard validation_ref(ty) is Some(_) else {
        raise InvalidInput(
          "type mismatch: expected reference, found \{@debug.to_string(ty)}",
        )
      }
      value
    }
  }
}

///|
fn validation_non_null(value : ValidationOperand) -> ValidationOperand {
  match value {
    Known(ShortRef(b)) => Known(Ref(Abstract(b)))
    Known(RefNull(h)) => Known(Ref(h))
    _ => value
  }
}

///|
fn ValidationExpr::pop_types(
  self : ValidationExpr,
  types : Array[ValType],
  count : Int32,
) -> Unit raise WasmError {
  for i = count - 1; i >= 0; i = i - 1 {
    self.pop(types[i])
  }
}

///|
fn ValidationExpr::check_branch(
  self : ValidationExpr,
  types : Array[ValType],
) -> Unit raise WasmError {
  for i, ty in types {
    self.require_operand(self.at_top(types.length() - 1 - i), ty)
  }
}

///|
fn ValidationExpr::branch_types(
  self : ValidationExpr,
  depth : UInt32,
) -> Array[ValType] raise WasmError {
  guard depth < self.frames.length().reinterpret_as_uint() else {
    raise InvalidInput("unknown label index \{depth}")
  }
  self.frames[self.frames.length() - 1 - depth.reinterpret_as_int()].label
}

///|
fn ValidationExpr::polymorphic(self : ValidationExpr) -> Unit {
  let frame = self.frame()
  self.op_stack.truncate(frame.height)
  frame.is_unreachable = true
}

///|
fn ValidationExpr::effect(
  self : ValidationExpr,
  params : Array[ValType],
  results : Array[ValType],
) -> Unit raise WasmError {
  self.pop_types(params, params.length())
  self.push_types(results)
}

///|
fn ValidationExpr::call(
  self : ValidationExpr,
  idx : UInt32,
  tail : Bool,
) -> Unit raise WasmError {
  let (params, results) = self.ctx.types.func(idx)
  self.pop_types(params, params.length())
  if tail {
    guard self.ctx.types.match_list(results, self.results) else {
      raise InvalidInput("tail call results do not match function results")
    }
    self.polymorphic()
  } else {
    self.push_types(results)
  }
}

///|
fn ValidationExpr::branch_fallthrough(
  self : ValidationExpr,
  label : Array[ValType],
  count : Int32,
) -> Unit raise WasmError {
  self.pop_types(label, count)
  for i in 0..<count {
    self.push(label[i])
  }
}

///|
fn ValidationExpr::open(
  self : ValidationExpr,
  params : Array[ValType],
  results : Array[ValType],
  label : Array[ValType],
  instrs : Array[Instr],
  else_body : Array[Instr]?,
  location : InstructionLocation?,
) -> Unit {
  self.frames.push({
    params,
    results,
    label,
    instrs,
    else_body,
    location,
    height: self.op_stack.length(),
    init_height: self.init_log.length(),
    next: 0,
    is_unreachable: false,
  })
  self.push_types(params)
}

///|
fn ValidationExpr::close(self : ValidationExpr) -> Unit raise WasmError {
  let frame = self.frame()
  self.pop_types(frame.results, frame.results.length())
  guard self.op_stack.length() == frame.height else {
    raise InvalidInput(
      "block exit has \{self.op_stack.length() - frame.height} unexpected operands",
    )
  }
  ignore(self.frames.pop())
  while self.init_log.length() > frame.init_height {
    let idx = self.init_log.pop().unwrap()
    self.initialized[idx] = false
  }
  match frame.else_body {
    Some(other) =>
      self.open(
        frame.params,
        frame.results,
        frame.label,
        other,
        None,
        frame.location,
      )
    None => self.push_types(frame.results)
  }
}

///|
fn ValidationExpr::block_type(
  self : ValidationExpr,
  ty : BlockType,
) -> (Array[ValType], Array[ValType]) raise WasmError {
  match ty {
    Empty => ([], [])
    Val(ty) => {
      self.ctx.types.check_val(ty)
      ([], [ty])
    }
    TypeIdx(idx) => self.ctx.types.func(idx)
  }
}

///|
fn ValidationExpr::check_catch(
  self : ValidationExpr,
  clause : CatchClause,
) -> Unit raise WasmError {
  let exn : ValType = Ref(Abstract(b'\x69'))
  let (params, depth, with_ref) = match clause {
    Catch(tag, label) => (self.tag_params(tag), label, false)
    CatchRef(tag, label) => (self.tag_params(tag), label, true)
    CatchAll(label) => ([], label, false)
    CatchAllRef(label) => ([], label, true)
  }
  let target = self.branch_types(depth)
  let count = params.length() + (if with_ref { 1 } else { 0 })
  guard target.length() == count else {
    raise InvalidInput(
      "try_table catch label arity \{target.length()} does not match payload arity \{count}",
    )
  }
  for i, ty in params {
    self.ctx.types.require(ty, target[i])
  }
  if with_ref {
    self.ctx.types.require(exn, target[count - 1])
  }
}

///|
fn ValidationExpr::tag_params(
  self : ValidationExpr,
  idx : UInt32,
) -> Array[ValType] raise WasmError {
  let (params, _) = self.ctx.types.func(
    validation_at(self.ctx.tags, idx, "tag"),
  )
  params
}

///|
fn ValidationExpr::check_const_operator(instr : Instr) -> Unit raise WasmError {
  match instr {
    I32Const(_)
    | I64Const(_)
    | F32Const(_)
    | F64Const(_)
    | SimdV128Const(_)
    | RefNull(_)
    | RefFunc(_)
    | GlobalGet(_)
    | StructNew(_)
    | StructNewDefault(_)
    | ArrayNew(_)
    | ArrayNewDefault(_)
    | ArrayNewFixed(_, _)
    | RefI31
    | AnyConvertExtern
    | ExternConvertAny => ()
    NumOp(b'\x6A' | b'\x6B' | b'\x6C' | b'\x7C' | b'\x7D' | b'\x7E') => ()
    _ =>
      raise InvalidInput(
        "instruction is not permitted in a constant expression",
      )
  }
}

///|
fn ValidationExpr::step(
  self : ValidationExpr,
  instr : Instr,
  location : InstructionLocation?,
) -> Unit raise WasmError {
  if self.const_expr {
    ValidationExpr::check_const_operator(instr)
  }
  let ctx = self.ctx
  match instr {
    Unreachable => self.polymorphic()
    Nop => ()
    Block(bt, body)
    | Loop(bt, body)
    | If(bt, body, _)
    | TryTable(bt, _, body) => {
      let (params, results) = self.block_type(bt)
      let else_body = match instr {
        If(_, _, other) => {
          self.pop(I32)
          Some(other)
        }
        _ => None
      }
      self.pop_types(params, params.length())
      if instr is TryTable(_, clauses, _) {
        for clause in clauses {
          self.check_catch(clause)
        }
      }
      let label = if instr is Loop(_, _) { params } else { results }
      self.open(params, results, label, body, else_body, location)
    }
    Br(depth) => {
      let label = self.branch_types(depth)
      self.pop_types(label, label.length())
      self.polymorphic()
    }
    BrIf(depth) => {
      self.pop(I32)
      let label = self.branch_types(depth)
      self.branch_fallthrough(label, label.length())
    }
    BrTable(targets, fallback) => {
      self.pop(I32)
      let default_types = self.branch_types(fallback)
      for depth in targets {
        let target = self.branch_types(depth)
        guard target.length() == default_types.length() else {
          raise InvalidInput("br_table target arities differ")
        }
        self.check_branch(target)
      }
      self.pop_types(default_types, default_types.length())
      self.polymorphic()
    }
    Return => {
      self.pop_types(self.results, self.results.length())
      self.polymorphic()
    }
    Call(idx) | ReturnCall(idx) =>
      self.call(
        validation_at(ctx.funcs, idx, "function"),
        instr is ReturnCall(_),
      )
    CallIndirect(idx, table) | ReturnCallIndirect(idx, table) => {
      let tab = validation_at(ctx.tables, table, "table")
      ctx.types.require(tab.elem_type, ShortRef(b'\x70'))
      self.pop(validation_index_type(tab.limits))
      self.call(idx, instr is ReturnCallIndirect(_, _))
    }
    CallRef(idx) | ReturnCallRef(idx) => {
      ignore(ctx.types.func(idx))
      self.pop(RefNull(Concrete(idx)))
      self.call(idx, instr is ReturnCallRef(_))
    }
    BrOnNull(depth) => {
      let value = validation_non_null(self.pop_ref())
      let target = self.branch_types(depth)
      self.branch_fallthrough(target, target.length())
      self.op_stack.push(value)
    }
    BrOnNonNull(depth) => {
      let target = self.branch_types(depth)
      let last = target.length() - 1
      guard last >= 0 && validation_ref(target[last]) is Some((_, heap)) else {
        raise InvalidInput("br_on_non_null target must end with a reference")
      }
      self.pop(RefNull(heap))
      self.branch_fallthrough(target, last)
    }
    Throw(idx) => {
      let params = self.tag_params(idx)
      self.pop_types(params, params.length())
      self.polymorphic()
    }
    ThrowRef => {
      self.pop(ShortRef(b'\x69'))
      self.polymorphic()
    }
    Drop => ignore(self.take())
    Select => self.select()
    SelectTyped(types) => {
      guard types.length() == 1 else {
        raise InvalidInput("typed select requires exactly one result type")
      }
      let t = types[0]
      ctx.types.check_val(t)
      self.effect([t, t, I32], [t])
    }
    LocalGet(idx) => {
      let t = validation_at(self.locals, idx, "local")
      guard self.initialized[idx.reinterpret_as_int()] else {
        raise InvalidInput("local \{idx} is read before initialization")
      }
      self.push(t)
    }
    LocalSet(idx) | LocalTee(idx) => {
      let t = validation_at(self.locals, idx, "local")
      self.pop(t)
      let i = idx.reinterpret_as_int()
      if !self.initialized[i] {
        self.initialized[i] = true
        self.init_log.push(i)
      }
      if instr is LocalTee(_) {
        self.push(t)
      }
    }
    GlobalGet(idx) => {
      let global = validation_at(ctx.globals, idx, "global")
      guard !self.const_expr || !global.mutable else {
        raise InvalidInput(
          "constant expression cannot read mutable global \{idx}",
        )
      }
      self.push(global.val_type)
    }
    GlobalSet(idx) => {
      let global = validation_at(ctx.globals, idx, "global")
      guard global.mutable else {
        raise InvalidInput("global \{idx} is immutable")
      }
      self.pop(global.val_type)
    }
    I32Const(_) => self.push(I32)
    I64Const(_) => self.push(I64)
    F32Const(_) => self.push(F32)
    F64Const(_) => self.push(F64)
    NumOp(op) => self.numeric(op.to_int())
    RefNull(h) => {
      ctx.types.check_val(RefNull(h))
      self.push(RefNull(h))
    }
    RefIsNull => {
      ignore(self.pop_ref())
      self.push(I32)
    }
    RefFunc(idx) => {
      let ty = validation_at(ctx.funcs, idx, "function")
      if self.const_expr {
        ctx.declared_funcs[idx] = ()
      } else {
        guard ctx.declared_funcs.get(idx) is Some(_) else {
          raise InvalidInput("undeclared function reference \{idx}")
        }
      }
      self.push(Ref(Concrete(ty)))
    }
    RefEq => self.effect([ShortRef(b'\x6D'), ShortRef(b'\x6D')], [I32])
    RefAsNonNull => {
      let value = self.pop_ref()
      self.op_stack.push(validation_non_null(value))
    }
    TableGet(_)
    | TableSet(_)
    | TableInit(_, _)
    | ElemDrop(_)
    | TableCopy(_, _)
    | TableGrow(_)
    | TableSize(_)
    | TableFill(_) => self.table_instr(instr)
    MemOp(_, _)
    | MemorySize(_)
    | MemoryGrow(_)
    | MemoryInit(_, _)
    | DataDrop(_)
    | MemoryCopy(_, _)
    | MemoryFill(_)
    | MiscSatTrunc(_) => self.memory_instr(instr)
    SimdV128Const(_)
    | SimdShuffle(_)
    | SimdMemOp(_, _)
    | SimdMemLaneOp(_, _, _)
    | SimdLaneOp(_, _)
    | SimdSimpleOp(_) => self.simd(instr)
    StructNew(_)
    | StructNewDefault(_)
    | StructGet(_, _)
    | StructGetS(_, _)
    | StructGetU(_, _)
    | StructSet(_, _)
    | ArrayNew(_)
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
    | ArrayInitElem(_, _)
    | RefTest(_)
    | RefTestNull(_)
    | RefCast(_)
    | RefCastNull(_)
    | BrOnCast(_, _, _, _)
    | BrOnCastFail(_, _, _, _)
    | AnyConvertExtern
    | ExternConvertAny
    | RefI31
    | I31GetS
    | I31GetU => self.gc(instr)
  }
}

///|
fn ValidationExpr::select(self : ValidationExpr) -> Unit raise WasmError {
  self.pop(I32)
  let right = self.take()
  let left = self.take()
  let result = match (left, right) {
    (UnknownRef(_), _) | (_, UnknownRef(_)) =>
      raise InvalidInput("untyped select requires numeric or vector operands")
    (Known(t), Bottom) | (Bottom, Known(t)) => Known(t)
    (Bottom, Bottom) => Bottom
    (Known(a), Known(b)) => {
      self.ctx.types.require(a, b)
      Known(a)
    }
  }
  if result is Known(ty) {
    guard validation_ref(ty) is None else {
      raise InvalidInput("untyped select requires numeric or vector operands")
    }
  }
  self.op_stack.push(result)
}

///|
fn ValidationExpr::run(
  self : ValidationExpr,
  body : Array[Instr],
  offsets : Array[InstructionLocation]?,
) -> Unit raise WasmError {
  let end = match offsets {
    Some(xs) => xs.get(xs.length() - 1)
    None => None
  }
  self.open([], self.results, self.results, body, None, end)
  let mut ordinal = 0
  while !self.frames.is_empty() {
    let frame = self.frame()
    let closing = frame.next == frame.instrs.length()
    let location = if closing {
      frame.location
    } else {
      match offsets {
        Some(xs) => xs.get(ordinal)
        None => None
      }
    }
    try {
      if closing {
        self.close()
      } else {
        // The binary body limit is 128 KiB. The same instruction ceiling also
        // bounds traversal of ASTs built with cyclic mutable instruction arrays.
        guard ordinal < 128 * 1024 else {
          raise InvalidInput(
            "function instruction count exceeds the implementation limit",
          )
        }
        let instr = frame.instrs[frame.next]
        frame.next += 1
        self.step(instr, location)
        ordinal += 1
      }
    } catch {
      e => {
        let position = match location {
          Some(loc) if !closing => "byte \{loc.start}"
          Some(loc) if frame.else_body is Some(_) && loc.else_ is Some(pos) =>
            "byte \{pos}"
          Some(loc) => "byte \{loc.end}"
          None => "instruction \{ordinal}"
        }
        raise InvalidInput("\{position}: \{error_message(e)}")
      }
    }
  }
}

///|
fn validation_const(
  ctx : ValidationModule,
  body : Array[Instr],
  expected : ValType,
) -> Unit raise WasmError {
  ValidationExpr::new(ctx, [expected], [], [], true).run(body, None)
}

///|
fn validate_function(
  ctx : ValidationModule,
  sig : UInt32,
  code : FuncBody,
  offsets : Array[InstructionLocation]?,
) -> Unit raise WasmError {
  let (params, results) = ctx.types.func(sig)
  let locals = params.copy()
  let initialized = Array::make(params.length(), true)
  for group in code.locals {
    ctx.types.check_val(group.val_type)
    guard group.count.to_uint64() + locals.length().to_uint64() <= 50000UL else {
      raise InvalidInput(
        "local declarations exceed the 50000-local implementation limit",
      )
    }
    let init = validation_defaultable(group.val_type)
    for _ in 0..<group.count.reinterpret_as_int() {
      locals.push(group.val_type)
      initialized.push(init)
    }
  }
  ValidationExpr::new(ctx, results, locals, initialized, false).run(
    code.body,
    offsets,
  )
}
