///|
/// Mutable state of one instantiated module. Each host invocation receives fresh fuel.
pub struct InterpInstance {
  priv store : InterpStore
  priv state : InterpModule
}

///|
priv struct InterpModule {
  owner : Ref[Unit]
  types : ValidationTypes
  module_ : WasmModule
  limits : InterpLimits
  func_types : Array[UInt32]
  func_refs : Array[InterpValue]
  extern_refs : Map[String, InterpValue]
  hosts : Array[(Array[InterpValue]) -> Array[InterpValue] raise Trap]
  globals : Array[InterpGlobal]
  tags : Array[InterpTag]
  tables : Array[InterpTable]
  memories : Array[InterpMemory]
  elems : Array[Array[InterpValue]]
  data : Array[Bytes]
  exports : Map[String, Export]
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
  instance : InterpModule
  locals : Array[InterpValue]
  stack : Array[InterpValue]
  controls : Array[InterpControl]
}

///|
priv struct Interpreter {
  store : InterpStore
  mut instance : InterpModule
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
fn InterpModule::matches(
  self : InterpModule,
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
fn InterpModule::check_values(
  self : InterpModule,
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
fn InterpModule::signature(
  self : InterpModule,
  tid : UInt32,
) -> (Array[ValType], Array[ValType]) raise Trap {
  self.types.func(tid) catch {
    _ => raise InvalidArgument("invalid function type")
  }
}

///|
fn InterpModule::block_counts(
  self : InterpModule,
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
  instance : InterpModule,
  code : Array[Instr],
  results : Int32,
  locals : Array[InterpValue],
) -> InterpFrame {
  {
    instance,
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
  target : InterpFunction,
  args : Array[InterpValue],
) -> Array[InterpValue]? raise Trap {
  let inst = self.store.modules[target.module_id]
  let i = target.index
  let (_, results) = inst.signature(inst.func_types[i])
  if i < inst.hosts.length() {
    let returned = inst.hosts[i](args)
    inst.check_values(returned, results)
    return Some(returned)
  }
  guard self.frames.length() < inst.limits.call_depth else {
    raise StackExhausted
  }
  let body = inst.module_.codes[i -
    (inst.func_types.length() - inst.module_.codes.length())]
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
  self.frames.push(interp_frame(inst, body.body, results.length(), locals))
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
  tag : InterpTag,
  values : Array[InterpValue],
) -> Unit raise Trap {
  for fi = self.frames.length() - 1; fi >= 0; fi = fi - 1 {
    let frame = self.frames[fi]
    let cs = frame.controls
    for ci = cs.length() - 1; ci >= 0; ci = ci - 1 {
      for clause in cs[ci].catches {
        let (target, has_values, has_ref) = match clause {
          Catch(t, l) if physical_equal(
              frame.instance.tags[t.reinterpret_as_int()],
              tag,
            ) => (l, true, false)
          CatchRef(t, l) if physical_equal(
              frame.instance.tags[t.reinterpret_as_int()],
              tag,
            ) => (l, true, true)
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
fn InterpModule::resolve_call(
  self : InterpModule,
  expected : UInt32,
  target : InterpValue,
  table : Bool,
) -> InterpFunction raise Trap {
  guard target is Reference({ kind: Func(i), .. }) else {
    if target is Null {
      if table {
        raise IndirectCallNull
      }
      raise NullReference
    }
    raise IndirectCallTypeMismatch
  }
  guard interp_heap_matches(
    i.types,
    Concrete(i.tid),
    self.types,
    Concrete(expected),
  ) else {
    raise IndirectCallTypeMismatch
  }
  i
}

///|
fn Interpreter::execute(self : Interpreter) -> Array[InterpValue] raise Trap {
  for ;; {
    let frame = self.frames[self.frames.length() - 1]
    let inst = frame.instance
    self.instance = inst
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
          Call(i) | ReturnCall(i) => inst.function(i)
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
        let (params, _) = self.store.modules[target.module_id].signature(
          target.tid,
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
        let tag = inst.tags[tag.reinterpret_as_int()]
        let values = interp_take(stack, tag.arity)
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
      GlobalGet(i) => stack.push(inst.globals[i.reinterpret_as_int()].value)
      GlobalSet(i) =>
        inst.globals[i.reinterpret_as_int()].value = interp_pop(stack)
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
  {
    store: self.store,
    instance: self.state,
    frames: [],
    fuel: self.state.limits.fuel,
  }
}

///|
fn Interpreter::const_expr(
  self : Interpreter,
  body : Array[Instr],
) -> InterpValue raise Trap {
  self.frames.push(interp_frame(self.instance, body, 1, []))
  self.execute()[0]
}

///|
fn instantiate_decoded(
  store : InterpStore,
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
  let owner = store.owner
  let inst : InterpModule = {
    owner,
    types: ValidationTypes::new(mod.type_groups, pool=store.pool),
    module_: mod,
    limits,
    func_types: [],
    func_refs: [],
    extern_refs: store.extern_refs,
    tags: [],
    hosts: [],
    globals: [],
    tables: [],
    memories: [],
    elems: [],
    data: [],
    exports: Map([]),
  }
  let module_id = store.modules.length()
  for imp in mod.imports {
    if store.registered.get(imp.mod_name) is Some(source) {
      inst.link(source, imp)
      continue
    }
    let value = resolve(imp.mod_name, imp.field_name)
    match (imp.desc, value) {
      (Func(t), Some(Function(f))) => {
        inst.add_function(module_id, t)
        inst.hosts.push(f)
      }
      (Global(t), Some(Global(v))) if inst.matches(v, t.val_type) =>
        inst.globals.push({ types: inst.types, ty: t, value: v, })
      _ =>
        raise Trap::LinkError(
          "unknown import \{imp.mod_name}.\{imp.field_name}",
        )
    }
  }
  for ty in mod.func_types {
    inst.add_function(module_id, ty)
  }
  for tag in mod.tags {
    let (params, _) = inst.signature(tag.type_idx)
    inst.tags.push({
      types: inst.types,
      tid: tag.type_idx,
      arity: params.length(),
    })
  }
  let instance : InterpInstance = { store, state: inst, }
  for exp in mod.exports {
    inst.exports[exp.name] = exp
  }
  let vm = instance.vm()
  for mem in mod.memories {
    inst.memories.push(vm.new_memory(mem))
  }
  for global in mod.globals {
    inst.globals.push({
      types: inst.types,
      ty: global.global_type,
      value: vm.const_expr(global.init),
    })
  }
  for table in mod.tables {
    let initial = match table.init_expr {
      Some(code) => vm.const_expr(code)
      None => Null
    }
    inst.tables.push(vm.new_table(table, initial))
  }
  for elem in mod.elements {
    let contents = if (elem.flags & 4U) != 0U {
      elem.init_exprs.map(code => vm.const_expr(code))
    } else {
      elem.func_indices.map(i => inst.func_refs[i.reinterpret_as_int()])
    }
    inst.elems.push(if (elem.flags & 3U) == 3U { [] } else { contents })
  }
  for data in mod.datas {
    inst.data.push(data.data)
  }
  // An earlier active segment can publish a function before a later one
  // traps. Its module must already own all segment slots, including passive
  // segments following the trap. Drop active contents only after copying.
  store.modules.push(inst)
  for index, elem in mod.elements {
    match elem.offset {
      Some(expression) => {
        let contents = inst.elems[index]
        let offset = interp_offset(vm.const_expr(expression))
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
        inst.elems[index] = []
      }
      None => ()
    }
  }
  for index, data in mod.datas {
    match data.offset {
      Some(expression) => {
        let offset = interp_offset(vm.const_expr(expression))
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
        inst.data[index] = b""
      }
      None => ()
    }
  }
  if mod.start_func is Some(i) {
    if vm.enter(inst.function(i), []) is None {
      ignore(vm.execute())
    }
  }
  instance
}

///|
/// Instantiate an isolated snapshot of a decoded Core module and run its start function.
pub fn instantiate_module(
  mod : WasmModule,
  limits~ : InterpLimits = InterpLimits::default(),
  resolve~ : (String, String) -> InterpImport? = (_, _) => None,
) -> InterpInstance raise {
  validate_module(mod)
  instantiate_decoded(
    InterpStore::new(),
    decode_module(encode_module(mod)),
    limits,
    resolve,
  )
}

///|
/// Decode, validate and instantiate a Core Wasm binary.
pub fn instantiate_wasm_bytes(
  bytes : Bytes,
  limits~ : InterpLimits = InterpLimits::default(),
  resolve~ : (String, String) -> InterpImport? = (_, _) => None,
) -> InterpInstance raise {
  instantiate_decoded(InterpStore::new(), decode_module(bytes), limits, resolve)
}

///|
/// Invoke a named function export on an existing instance.
pub fn invoke_export(
  instance : InterpInstance,
  name : String,
  args : Array[InterpValue],
) -> Array[InterpValue] raise Trap {
  let inst = instance.state
  guard inst.exports.get(name) is Some({ kind: Func, idx, .. }) else {
    raise InvalidArgument("unknown function export \{name}")
  }
  let (params, _) = inst.signature(inst.func_types[idx.reinterpret_as_int()])
  inst.check_values(args, params)
  let vm = instance.vm()
  match vm.enter(inst.function(idx), args.copy()) {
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
  guard self.state.exports.get(name) is Some({ kind: Global, idx, .. }) else {
    raise InvalidArgument("unknown global export \{name}")
  }
  self.state.globals[idx.reinterpret_as_int()].value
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
