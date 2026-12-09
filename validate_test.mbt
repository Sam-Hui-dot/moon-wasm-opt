///|
fn validator_type(
  comp : @moon-wasm-opt.CompType,
  final_~ : Bool = true,
  supers~ : Array[UInt32] = [],
) -> @moon-wasm-opt.SubType {
  {
    comp,
    is_final: final_,
    explicit_sub: !final_ || !supers.is_empty(),
    supers,
  }
}

///|
fn validator_module(
  instrs : Array[@moon-wasm-opt.Instr],
  params~ : Array[@moon-wasm-opt.ValType] = [],
  results~ : Array[@moon-wasm-opt.ValType] = [],
  locals~ : Array[@moon-wasm-opt.LocalGroup] = [],
) -> @moon-wasm-opt.WasmModule {
  {
    type_groups: [
      {
        explicit_rec: false,
        subtypes: [validator_type(Func(params, results))],
      },
    ],
    imports: [],
    func_types: [0U],
    tables: [],
    memories: [],
    tags: [],
    globals: [],
    exports: [],
    start_func: None,
    elements: [],
    has_data_count: false,
    codes: [{ locals, body: instrs, }],
    datas: [],
    custom_sections: [],
    module_name: "",
    func_names: Map([]),
  }
}

///|
fn validator_reject(bytes : Bytes, message : String) -> Unit raise {
  let result = try {
    @moon-wasm-opt.validate_bytes(bytes)
    ""
  } catch {
    e => @moon-wasm-opt.error_message(e)
  }
  assert_true(
    result.contains(message),
    msg="expected '\{message}', got '\{result}'",
  )
}

///|
fn validator_reject_module(
  mod : @moon-wasm-opt.WasmModule,
  message : String,
) -> Unit raise {
  let result = try {
    @moon-wasm-opt.validate_module(mod)
    ""
  } catch {
    e => @moon-wasm-opt.error_message(e)
  }
  assert_true(
    result.contains(message),
    msg="expected '\{message}', got '\{result}'",
  )
}

///|
test "validator checks block boundaries on a polymorphic stack" {
  let pass = validator_module([
    Block(Val(I32), [Unreachable, NumOp(b'\x6A')]),
    Drop,
    Br(0U),
    Drop,
  ])
  @moon-wasm-opt.validate_bytes(@moon-wasm-opt.encode_module(pass))
  let extra = validator_module([Unreachable, I64Const(0)])
  validator_reject_module(extra, "block exit has 1 unexpected operands")
  let type_mismatch = validator_module([
    Unreachable,
    RefAsNonNull,
    NumOp(b'\x45'),
    Drop,
  ])
  validator_reject_module(type_mismatch, "found reference")
  let nested = validator_module([Unreachable, Block(Empty, [Drop])])
  validator_reject_module(nested, "operand stack underflow")
}

///|
test "validator checks both arms and implicit else for multivalue if" {
  let mod = validator_module(
    [I64Const(4), I32Const(1), If(TypeIdx(1U), [I32Const(6)], [I32Const(7)])],
    results=[I64, I32],
  )
  mod.type_groups.push({
    explicit_rec: false,
    subtypes: [validator_type(Func([I64], [I64, I32]))],
  })
  @moon-wasm-opt.validate_module(mod)
  validator_reject_module(
    {
      ..mod,
      codes: [
        {
          locals: [],
          body: [I64Const(4), I32Const(1), If(TypeIdx(1U), [I32Const(6)], [])],
        },
      ],
    },
    "type mismatch",
  )
  @moon-wasm-opt.validate_module({
    ..mod,
    codes: [
      {
        locals: [],
        body: [I64Const(4), I32Const(1), If(TypeIdx(2U), [], []), I32Const(0)],
      },
    ],
    type_groups: mod.type_groups +
    [{ explicit_rec: false, subtypes: [validator_type(Func([I64], [I64]))], }],
  })
}

///|
test "validator validates declared variance and iso-recursive group equivalence" {
  let mod = validator_module([LocalGet(0U), StructGet(3U, 0U), Drop], params=[
    Ref(Concrete(1U)),
  ])
  // The two recursive groups use identical shapes and their own relative indices.
  let mod = {
    ..mod,
    func_types: [4U],
    type_groups: [
      {
        explicit_rec: true,
        subtypes: [
          validator_type(
            Struct([{ storage: Val(RefNull(Concrete(1U))), mutable: false, }]),
            final_=false,
          ),
          validator_type(
            Struct([{ storage: Val(Ref(Concrete(1U))), mutable: false, }]),
            supers=[0U],
          ),
        ],
      },
      {
        explicit_rec: true,
        subtypes: [
          validator_type(
            Struct([{ storage: Val(RefNull(Concrete(3U))), mutable: false, }]),
            final_=false,
          ),
          validator_type(
            Struct([{ storage: Val(Ref(Concrete(3U))), mutable: false, }]),
            supers=[2U],
          ),
        ],
      },
      {
        explicit_rec: false,
        subtypes: [validator_type(Func([Ref(Concrete(1U))], []))],
      },
    ],
  }
  @moon-wasm-opt.validate_bytes(@moon-wasm-opt.encode_module(mod))
  let base = validator_module([])
  let final_super : @moon-wasm-opt.RecGroup = {
    explicit_rec: true,
    subtypes: [
      validator_type(Struct([])),
      validator_type(Struct([]), supers=[1U]),
    ],
  }
  validator_reject_module(
    { ..base, type_groups: base.type_groups + [final_super], },
    "is final",
  )
  let cycle : @moon-wasm-opt.RecGroup = {
    explicit_rec: true,
    subtypes: [
      validator_type(Struct([]), final_=false, supers=[2U]),
      validator_type(Struct([]), final_=false, supers=[1U]),
    ],
  }
  validator_reject_module(
    { ..base, type_groups: base.type_groups + [cycle], },
    "must precede",
  )
}

///|
test "validator rolls back non-null local initialization across control frames" {
  let param : @moon-wasm-opt.ValType = Ref(Abstract(b'\x70'))
  let locals : Array[@moon-wasm-opt.LocalGroup] = [
    { count: 1U, val_type: param, },
  ]
  let pass = validator_module(
    [
      LocalGet(0U),
      LocalSet(1U),
      Block(Empty, [LocalGet(1U), Drop]),
      LocalGet(1U),
      Drop,
    ],
    params=[param],
    locals~,
  )
  @moon-wasm-opt.validate_module(pass)
  let fail = validator_module(
    [
      Block(Empty, [LocalGet(0U), LocalSet(1U), LocalGet(1U), Drop]),
      LocalGet(1U),
      Drop,
    ],
    params=[param],
    locals~,
  )
  validator_reject_module(fail, "local 1 is read before initialization")
  validator_reject_module(
    validator_module([Unreachable, LocalGet(0U)], locals~),
    "local 0 is read before initialization",
  )
}

///|
test "validator diagnoses natural alignment, memory limits, and data count" {
  let mod = validator_module([
    I32Const(0),
    MemOp(b'\x28', { mem_idx: 0U, align: 3U, offset: 0UL, }),
    Drop,
  ])
  let mod = { ..mod, memories: [{ flags: b'\x00', min: 1UL, max: None, }], }
  let bytes = @moon-wasm-opt.encode_module(mod)
  validator_reject(bytes, "code section, function 0: byte")
  validator_reject(bytes, "exceeds natural alignment")
  validator_reject_module(
    { ..mod, memories: [{ flags: b'\x00', min: 65537UL, max: None, }], },
    "minimum size",
  )
  validator_reject_module(
    validator_module([DataDrop(0U)]),
    "requires a DataCount section",
  )
}

///|
test "validator accepts eligible global constants and rejects forbidden operators and mutable reads" {
  let mod = validator_module([])
  let global_type : @moon-wasm-opt.GlobalType = {
    val_type: I32,
    mutable: false,
  }
  let globals : Array[@moon-wasm-opt.GlobalDef] = [
    { global_type, init: [I32Const(4), I32Const(8), NumOp(b'\x6A')], },
    { global_type, init: [GlobalGet(0U)], },
  ]
  @moon-wasm-opt.validate_module({ ..mod, globals, })
  validator_reject_module(
    { ..mod, globals: [{ global_type, init: [Nop, I32Const(0)], }], },
    "not permitted in a constant expression",
  )
  globals[0] = { ..globals[0], global_type: { ..global_type, mutable: true, }, }
  validator_reject_module({ ..mod, globals, }, "cannot read mutable global")
}

///|
test "validator rejects SIMD lane overflow and reserved SIMD opcodes" {
  let good = validator_module(
    [LocalGet(0U), SimdLaneOp(0x15U, b'\x0F'), Drop],
    params=[V128],
  )
  @moon-wasm-opt.validate_module(good)
  let bad = validator_module([LocalGet(0U), SimdLaneOp(0x15U, b'\x10'), Drop], params=[
    V128,
  ])
  validator_reject_module(bad, "SIMD lane 16")
  validator_reject_module(
    validator_module([Unreachable, SimdSimpleOp(0x9AU)]),
    "unknown SIMD opcode",
  )
}

///|
test "validator checks try_table payload against the enclosing label signature" {
  let mod = validator_module([
    Block(Val(I32), [
      TryTable(Val(I32), [Catch(0U, 0U)], [I32Const(8), Throw(0U)]),
    ]),
    Drop,
  ])
  mod.type_groups.push({
    explicit_rec: false,
    subtypes: [validator_type(Func([I32], []))],
  })
  let mod = { ..mod, tags: [{ attr: b'\x00', type_idx: 1U, }], }
  @moon-wasm-opt.validate_bytes(@moon-wasm-opt.encode_module(mod))
  validator_reject_module(
    {
      ..mod,
      codes: [{ locals: [], body: [TryTable(Empty, [Catch(0U, 0U)], [])], }],
    },
    "try_table catch label arity",
  )
}

///|
test "validator rejects truncated or misordered binary sections" {
  validator_reject(b"\x00asm\x01\x00", "binary too short")
  validator_reject(
    b"\x00asm\x01\x00\x00\x00\x01\x02\x01", "exceeds file bounds",
  )
  validator_reject(
    b"\x00asm\x01\x00\x00\x00\x01\x05\xFF\xFF\xFF\xFF\x0F", "vector count",
  )
  validator_reject(
    b"\x00asm\x01\x00\x00\x00\x03\x01\x00\x01\x01\x00", "out-of-order section",
  )
  validator_reject(
    b"\x00asm\x01\x00\x00\x00\x01\x01\x00\x01\x01\x00", "duplicate",
  )
}

///|
test "validator checks start signatures, duplicate exports, and mutable globals" {
  let mod = validator_module([], params=[I32])
  validator_reject_module(
    { ..mod, start_func: Some(0U), },
    "start function must have type",
  )
  let entry : @moon-wasm-opt.Export = { name: "x", kind: Func, idx: 0U, }
  validator_reject_module(
    { ..mod, exports: [entry, entry], },
    "duplicate export name x",
  )
  let global : @moon-wasm-opt.GlobalDef = {
    global_type: { val_type: I32, mutable: false, },
    init: [I32Const(0)],
  }
  let mod = validator_module([I32Const(1), GlobalSet(0U)])
  validator_reject_module(
    { ..mod, globals: [global], },
    "global 0 is immutable",
  )
}

///|
test "validator accepts constant reference conversions with correct nullability" {
  let mod = validator_module([])
  let globals : Array[@moon-wasm-opt.GlobalDef] = [
    {
      global_type: { val_type: ShortRef(b'\x6F'), mutable: false, },
      init: [RefNull(Abstract(b'\x6E')), ExternConvertAny],
    },
    {
      global_type: { val_type: Ref(Abstract(b'\x6E')), mutable: false, },
      init: [I32Const(7), RefI31, ExternConvertAny, AnyConvertExtern],
    },
  ]
  @moon-wasm-opt.validate_bytes(
    @moon-wasm-opt.encode_module({ ..mod, globals, }),
  )
  let invalid = { ..globals[0], init: [I32Const(0), ExternConvertAny], }
  validator_reject_module({ ..mod, globals: [invalid], }, "expected reference")
}

///|
test "validator reports the offending end opcode for an invalid block" {
  // (module (func (block (i32.const 0)) nop))
  let bytes = b"\x00asm\x01\x00\x00\x00\x01\x04\x01\x60\x00\x00\x03\x02\x01\x00\x0A\x0A\x01\x08\x00\x02\x40\x41\x00\x0B\x01\x0B"
  validator_reject(bytes, "code section, function 0: byte 27: block exit")
}
