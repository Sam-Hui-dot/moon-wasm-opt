///|
/// Mutable state of one instantiated module. Each host invocation receives fresh fuel.
pub struct InterpInstance {
  priv owner : Ref[Unit]
  priv types : ValidationTypes
  priv module_ : WasmModule
  priv limits : InterpLimits
  priv func_types : Array[UInt32]
  priv func_refs : Array[InterpValue]
  priv extern_refs : Map[String, InterpValue]
  priv hosts : Array[(Array[InterpValue]) -> Array[InterpValue] raise Trap]
  priv globals : Array[InterpValue]
  priv tables : Array[InterpTable]
  priv memories : Array[InterpMemory]
  priv elems : Array[Array[InterpValue]]
  priv data : Array[Bytes]
  priv exports : Map[String, Export]
}

///|
priv struct InterpControl {
  code : Array[Instr]
  mut pc : Int32
  base : Int32
  results : Int32
  loop_params : Int32?
  catches : Array[CatchClause]
}

///|
priv struct InterpFrame {
  locals : Array[InterpValue]
  stack : Array[InterpValue]
  controls : Array[InterpControl]
}

///|
priv struct Interpreter {
  instance : InterpInstance
  frames : Array[InterpFrame]
  mut fuel : UInt64
}

///|
fn Interpreter::charge(self : Interpreter, n : UInt64) -> Unit raise Trap {
  guard n <= self.fuel else { raise FuelExhausted }
  self.fuel -= n
}

///|
fn interp_take(stack : Array[InterpValue], n : Int32) -> Array[InterpValue] {
  let base = stack.length() - n
  let values = Array::makei(n, i => stack[base + i])
  stack.truncate(base)
  values
}

///|
fn interp_pop(stack : Array[InterpValue]) -> InterpValue {
  // The static validator guarantees stack and immediate indices for every
  // dispatched instruction, including constant expressions.
  let i = stack.length() - 1
  let v = stack[i]
  stack.truncate(i)
  v
}

///|
fn interp_push_all(
  out : Array[InterpValue],
  values : Array[InterpValue],
) -> Unit {
  for v in values {
    out.push(v)
  }
}

///|
fn InterpInstance::matches(
  self : InterpInstance,
  value : InterpValue,
  ty : ValType,
) -> Bool {
  match (value, ty) {
    (Int32(_), I32)
    | (Int64(_), I64)
    | (Float32(_), F32)
    | (Float64(_), F64)
    | (Vector128(_, _), V128) => true
    _ =>
      match validation_ref(ty) {
        Some((nullable, heap)) => self.ref_matches(value, nullable, heap)
        None => false
      }
  }
}

///|
fn InterpInstance::check_values(
  self : InterpInstance,
  values : Array[InterpValue],
  types : Array[ValType],
) -> Unit raise Trap {
  guard values.length() == types.length() else {
    raise InvalidArgument(
      "expected \{types.length()} values, got \{values.length()}",
    )
  }
  for i, ty in types {
    guard self.matches(values[i], ty) else {
      raise InvalidArgument("value \{i} has the wrong type")
    }
  }
}

///|
fn InterpInstance::signature(
  self : InterpInstance,
  tid : UInt32,
) -> (Array[ValType], Array[ValType]) raise Trap {
  self.types.func(tid) catch {
    _ => raise InvalidArgument("invalid function type")
  }
}

///|
fn InterpInstance::block_counts(
  self : InterpInstance,
  bt : BlockType,
) -> (Int32, Int32) raise Trap {
  match bt {
    Empty => (0, 0)
    Val(_) => (0, 1)
    TypeIdx(t) => {
      let (p, r) = self.signature(t)
      (p.length(), r.length())
    }
  }
}

///|
fn interp_frame(
  code : Array[Instr],
  results : Int32,
  locals : Array[InterpValue],
) -> InterpFrame {
  {
    locals,
    stack: [],
    controls: [
      { code, pc: 0, base: 0, results, loop_params: None, catches: [], },
    ],
  }
}

///|
fn Interpreter::enter(
  self : Interpreter,
  idx : UInt32,
  args : Array[InterpValue],
) -> Array[InterpValue]? raise Trap {
  let inst = self.instance
  let i = idx.reinterpret_as_int()
  let (_, results) = inst.signature(inst.func_types[i])
  if i < inst.hosts.length() {
    let returned = inst.hosts[i](args)
    inst.check_values(returned, results)
    return Some(returned)
  }
  guard self.frames.length() < inst.limits.call_depth else {
    raise StackExhausted
  }
  let body = inst.module_.codes[i - inst.hosts.length()]
  let locals = args.copy()
  for group in body.locals {
    let n = group.count.to_uint64()
    guard n + locals.length().to_uint64() <=
      inst.limits.max_elements.to_uint64() else {
      raise ResourceLimit
    }
    self.charge(n)
    let value = interp_default(group.val_type)
    for _ in 0U..<group.count {
      locals.push(value)
    }
  }
  self.frames.push(interp_frame(body.body, results.length(), locals))
  None
}

///|
fn interp_branch(frame : InterpFrame, depth : UInt32) -> Unit {
  let controls = frame.controls
  let index = controls.length() - 1 - depth.reinterpret_as_int()
  let target = controls[index]
  let values = interp_take(
    frame.stack,
    target.loop_params.unwrap_or(target.results),
  )
  frame.stack.truncate(target.base)
  interp_push_all(frame.stack, values)
  controls.truncate(index + 1)
  target.pc = match target.loop_params {
    Some(_) => 0
    None => target.code.length()
  }
}

///|
fn Interpreter::dispatch_exception(
  self : Interpreter,
  exception : InterpRef,
  tag : UInt32,
  values : Array[InterpValue],
) -> Unit raise Trap {
  for fi = self.frames.length() - 1; fi >= 0; fi = fi - 1 {
    let frame = self.frames[fi]
    let cs = frame.controls
    for ci = cs.length() - 1; ci >= 0; ci = ci - 1 {
      for clause in cs[ci].catches {
        let (target, has_values, has_ref) = match clause {
          Catch(t, l) if t == tag => (l, true, false)
          CatchRef(t, l) if t == tag => (l, true, true)
          CatchAll(l) => (l, false, false)
          CatchAllRef(l) => (l, false, true)
          _ => continue
        }
        frame.stack.truncate(cs[ci].base)
        cs.truncate(ci)
        self.frames.truncate(fi + 1)
        if has_values {
          interp_push_all(frame.stack, values)
        }
        if has_ref {
          frame.stack.push(Reference(exception))
        }
        interp_branch(frame, target)
        return
      }
    }
  }
  raise UncaughtException
}

///|
fn InterpInstance::resolve_call(
  self : InterpInstance,
  expected : UInt32,
  target : InterpValue,
  table : Bool,
) -> UInt32 raise Trap {
  guard target is Reference({ kind: Func(i), .. }) else {
    if target is Null {
      if table {
        raise IndirectCallNull
      }
      raise NullReference
    }
    raise IndirectCallTypeMismatch
  }
  guard self.types.heap_matches(
    Concrete(self.func_types[i.reinterpret_as_int()]),
    Concrete(expected),
  ) else {
    raise IndirectCallTypeMismatch
  }
  i
}

///|
fn Interpreter::execute(self : Interpreter) -> Array[InterpValue] raise Trap {
  let inst = self.instance
  for ;; {
    let frame = self.frames[self.frames.length() - 1]
    let stack = frame.stack
    let controls = frame.controls
    let control = controls[controls.length() - 1]
    if control.pc == control.code.length() {
      ignore(controls.pop())
      if controls.is_empty() {
        ignore(self.frames.pop())
        if self.frames.is_empty() {
          return stack
        }
        interp_push_all(self.frames[self.frames.length() - 1].stack, stack)
      }
      continue
    }
    self.charge(1UL)
    let ins = control.code[control.pc]
    control.pc += 1
    match ins {
      Unreachable => raise Unreachable
      Nop => ()
      Block(bt, body)
      | Loop(bt, body)
      | TryTable(bt, _, body)
      | If(bt, body, _) => {
        let (params, results) = inst.block_counts(bt)
        let code = match ins {
          If(_, _, otherwise) if interp_pop(stack).i32() == 0 => otherwise
          _ => body
        }
        let catches = match ins {
          TryTable(_, handlers, _) => handlers
          _ => []
        }
        controls.push({
          code,
          pc: 0,
          base: stack.length() - params,
          results,
          loop_params: if ins is Loop(_, _) {
            Some(params)
          } else {
            None
          },
          catches,
        })
      }
      Br(i) => interp_branch(frame, i)
      BrIf(i) => if interp_pop(stack).i32() != 0 { interp_branch(frame, i) }
      BrTable(labels, fallback) => {
        let i = interp_pop(stack).i32().reinterpret_as_uint()
        interp_branch(
          frame,
          if i < labels.length().reinterpret_as_uint() {
            labels[i.reinterpret_as_int()]
          } else {
            fallback
          },
        )
      }
      Return =>
        interp_branch(frame, (controls.length() - 1).reinterpret_as_uint())
      Call(_)
      | ReturnCall(_)
      | CallRef(_)
      | ReturnCallRef(_)
      | CallIndirect(_, _)
      | ReturnCallIndirect(_, _) => {
        let target = match ins {
          Call(i) | ReturnCall(i) => i
          CallRef(t) | ReturnCallRef(t) =>
            inst.resolve_call(t, interp_pop(stack), false)
          CallIndirect(t, table) | ReturnCallIndirect(t, table) => {
            let tab = inst.tables[table.reinterpret_as_int()]
            let i = interp_range(
              interp_index(stack),
              1UL,
              tab.values.length(),
              TableOutOfBounds,
            )
            inst.resolve_call(t, tab.values[i], true)
          }
          _ => raise Unsupported("call instruction")
        }
        let (params, _) = inst.signature(
          inst.func_types[target.reinterpret_as_int()],
        )
        let args = interp_take(stack, params.length())
        if ins is (ReturnCall(_) | ReturnCallRef(_) | ReturnCallIndirect(_, _)) {
          ignore(self.frames.pop())
        }
        if self.enter(target, args) is Some(returned) {
          if self.frames.is_empty() {
            return returned
          }
          interp_push_all(self.frames[self.frames.length() - 1].stack, returned)
        }
      }
      Throw(tag) => {
        let imports = inst.module_.tags
        let (params, _) = inst.signature(
          imports[tag.reinterpret_as_int()].type_idx,
        )
        let values = interp_take(stack, params.length())
        self.dispatch_exception(
          { owner: inst.owner, kind: Exception(tag, values), },
          tag,
          values,
        )
      }
      ThrowRef => {
        guard interp_pop(stack)
          is Reference({ kind: Exception(tag, values), .. } as exn) else {
          raise NullReference
        }
        self.dispatch_exception(exn, tag, values)
      }
      BrOnNull(i) => {
        let ref_ = interp_pop(stack)
        if ref_ is Null {
          interp_branch(frame, i)
        } else {
          stack.push(ref_)
        }
      }
      BrOnNonNull(i) => {
        let ref_ = interp_pop(stack)
        if !(ref_ is Null) {
          stack.push(ref_)
          interp_branch(frame, i)
        }
      }
      BrOnCast(flags, i, _, to) | BrOnCastFail(flags, i, _, to) => {
        let ref_ = stack[stack.length() - 1]
        let matches = inst.ref_matches(ref_, (flags.to_int() & 2) != 0, to)
        if matches != (ins is BrOnCastFail(_, _, _, _)) {
          interp_branch(frame, i)
        }
      }
      Drop => ignore(interp_pop(stack))
      Select | SelectTyped(_) => {
        let condition = interp_pop(stack).i32()
        let b = interp_pop(stack)
        let a = interp_pop(stack)
        stack.push(if condition == 0 { b } else { a })
      }
      LocalGet(i) => stack.push(frame.locals[i.reinterpret_as_int()])
      LocalSet(i) => frame.locals[i.reinterpret_as_int()] = interp_pop(stack)
      LocalTee(i) =>
        frame.locals[i.reinterpret_as_int()] = stack[stack.length() - 1]
      GlobalGet(i) => stack.push(inst.globals[i.reinterpret_as_int()])
      GlobalSet(i) => inst.globals[i.reinterpret_as_int()] = interp_pop(stack)
      I32Const(v) => stack.push(Int32(v))
      I64Const(v) => stack.push(Int64(v))
      F32Const(v) => stack.push(Float32(v))
      F64Const(v) => stack.push(Float64(v))
      NumOp(op) => interp_numeric(stack, op.to_int())
      MiscSatTrunc(op) => interp_trunc_op(stack, op.reinterpret_as_int(), true)
      RefNull(_) => stack.push(Null)
      RefFunc(i) => stack.push(inst.func_refs[i.reinterpret_as_int()])
      RefIsNull => stack.push(interp_bool(interp_pop(stack) is Null))
      RefEq => {
        let b = interp_pop(stack)
        stack.push(interp_bool(interp_ref_eq(interp_pop(stack), b)))
      }
      RefAsNonNull =>
        if stack[stack.length() - 1] is Null {
          raise NullReference
        }
      MemOp(_, _)
      | MemorySize(_)
      | MemoryGrow(_)
      | MemoryInit(_, _)
      | DataDrop(_)
      | MemoryCopy(_, _)
      | MemoryFill(_)
      | TableGet(_)
      | TableSet(_)
      | TableSize(_)
      | TableGrow(_)
      | TableFill(_)
      | TableCopy(_, _)
      | TableInit(_, _)
      | ElemDrop(_) => self.memory_instruction(stack, ins)
      SimdV128Const(_)
      | SimdShuffle(_)
      | SimdMemOp(_, _)
      | SimdMemLaneOp(_, _, _)
      | SimdLaneOp(_, _)
      | SimdSimpleOp(_) => self.simd_instruction(stack, ins)
      _ => self.gc_instruction(stack, ins)
    }
  }
}

///|
fn InterpInstance::vm(self : InterpInstance) -> Interpreter {
  { instance: self, frames: [], fuel: self.limits.fuel, }
}

///|
fn Interpreter::const_expr(
  self : Interpreter,
  body : Array[Instr],
) -> InterpValue raise Trap {
  self.frames.push(interp_frame(body, 1, []))
  self.execute()[0]
}

///|
fn instantiate_decoded(
  mod : WasmModule,
  limits : InterpLimits,
  resolve : (String, String) -> InterpImport?,
) -> InterpInstance raise {
  validate_module(mod)
  guard limits.call_depth > 0 &&
    limits.max_memory_pages >= 0 &&
    limits.max_memory_pages <= 16384 &&
    limits.max_elements > 0 else {
    raise Trap::InvalidArgument("invalid interpreter limits")
  }
  let owner : Ref[Unit] = { val: (), }
  let inst : InterpInstance = {
    owner,
    types: ValidationTypes::new(mod.type_groups),
    module_: mod,
    limits,
    func_types: [],
    func_refs: [],
    extern_refs: Map([]),
    hosts: [],
    globals: [],
    tables: [],
    memories: [],
    elems: [],
    data: [],
    exports: Map([]),
  }
  for imp in mod.imports {
    let name = "\{imp.mod_name}.\{imp.field_name}"
    let value = resolve(imp.mod_name, imp.field_name)
    match (imp.desc, value) {
      (Func(t), Some(Function(f))) => {
        inst.func_types.push(t)
        inst.hosts.push(f)
      }
      (Global(t), Some(Global(v))) if inst.matches(v, t.val_type) =>
        inst.globals.push(v)
      (Mem(_) | Table(_) | Tag(_), _) =>
        raise Trap::Unsupported("import \{name}")
      _ => raise Trap::LinkError("missing or incompatible import \{name}")
    }
  }
  for ty in mod.func_types {
    inst.func_types.push(ty)
  }
  for i in 0..<inst.func_types.length() {
    inst.func_refs.push(
      Reference({ owner, kind: Func(i.reinterpret_as_uint()), }),
    )
  }
  for exp in mod.exports {
    inst.exports[exp.name] = exp
  }
  let vm = inst.vm()
  for mem in mod.memories {
    inst.memories.push(vm.new_memory(mem))
  }
  for global in mod.globals {
    inst.globals.push(vm.const_expr(global.init))
  }
  for table in mod.tables {
    let initial = match table.init_expr {
      Some(code) => vm.const_expr(code)
      None => Null
    }
    inst.tables.push(vm.new_table(table.limits, initial))
  }
  for elem in mod.elements {
    let contents = if (elem.flags & 4U) != 0U {
      elem.init_exprs.map(code => vm.const_expr(code))
    } else {
      elem.func_indices.map(i => inst.func_refs[i.reinterpret_as_int()])
    }
    match elem.offset {
      Some(expression) => {
        let offset = vm
          .const_expr(expression)
          .i32()
          .reinterpret_as_uint()
          .to_uint64()
        let table = inst.tables[elem.table_idx.reinterpret_as_int()]
        let start = interp_range(
          offset,
          contents.length().to_uint64(),
          table.values.length(),
          TableOutOfBounds,
        )
        for i, value in contents {
          table.values[start + i] = value
        }
        inst.elems.push([])
      }
      None =>
        inst.elems.push(if (elem.flags & 3U) == 3U { [] } else { contents })
    }
  }
  for data in mod.datas {
    match data.offset {
      Some(expression) => {
        let offset = vm
          .const_expr(expression)
          .i32()
          .reinterpret_as_uint()
          .to_uint64()
        let mem = inst.memories[data.mem_idx.reinterpret_as_int()]
        let start = interp_range(
          offset,
          data.data.length().to_uint64(),
          mem.bytes.length(),
          MemoryOutOfBounds,
        )
        for i = 0; i < data.data.length(); i = i + 1 {
          mem.bytes[start + i] = data.data[i]
        }
        inst.data.push(b"")
      }
      None => inst.data.push(data.data)
    }
  }
  if mod.start_func is Some(i) {
    if vm.enter(i, []) is None {
      ignore(vm.execute())
    }
  }
  inst
}

///|
/// Instantiate an isolated snapshot of a decoded Core module and run its start function.
pub fn instantiate_module(
  mod : WasmModule,
  limits~ : InterpLimits = InterpLimits::default(),
  resolve~ : (String, String) -> InterpImport? = (_, _) => None,
) -> InterpInstance raise {
  validate_module(mod)
  instantiate_decoded(decode_module(encode_module(mod)), limits, resolve)
}

///|
/// Decode, validate and instantiate a Core Wasm binary.
pub fn instantiate_wasm_bytes(
  bytes : Bytes,
  limits~ : InterpLimits = InterpLimits::default(),
  resolve~ : (String, String) -> InterpImport? = (_, _) => None,
) -> InterpInstance raise {
  instantiate_decoded(decode_module(bytes), limits, resolve)
}

///|
/// Invoke a named function export on an existing instance.
pub fn invoke_export(
  instance : InterpInstance,
  name : String,
  args : Array[InterpValue],
) -> Array[InterpValue] raise Trap {
  guard instance.exports.get(name) is Some({ kind: Func, idx, .. }) else {
    raise InvalidArgument("unknown function export \{name}")
  }
  let (params, _) = instance.signature(
    instance.func_types[idx.reinterpret_as_int()],
  )
  instance.check_values(args, params)
  let vm = instance.vm()
  match vm.enter(idx, args.copy()) {
    Some(result) => result
    None => vm.execute()
  }
}

///|
/// Read the current value of a named global export.
pub fn InterpInstance::get_global(
  self : InterpInstance,
  name : String,
) -> InterpValue raise Trap {
  guard self.exports.get(name) is Some({ kind: Global, idx, .. }) else {
    raise InvalidArgument("unknown global export \{name}")
  }
  self.globals[idx.reinterpret_as_int()]
}

///|
/// Run an export on a fresh instance.
pub fn run_wasm_bytes(
  bytes : Bytes,
  name : String,
  args : Array[InterpValue],
  limits~ : InterpLimits = InterpLimits::default(),
  resolve~ : (String, String) -> InterpImport? = (_, _) => None,
) -> Array[InterpValue] raise {
  invoke_export(instantiate_wasm_bytes(bytes, limits~, resolve~), name, args)
}
