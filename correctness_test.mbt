///|
fn regression_func_type(
  params : Array[@moon-wasm-opt.ValType],
  results : Array[@moon-wasm-opt.ValType],
) -> @moon-wasm-opt.SubType {
  {
    is_final: true,
    explicit_sub: false,
    supers: [],
    comp: Func(params, results),
  }
}

///|
fn regression_module(
  types : Array[@moon-wasm-opt.SubType],
  func_types : Array[UInt32],
  codes : Array[@moon-wasm-opt.FuncBody],
  exports : Array[@moon-wasm-opt.Export],
) -> @moon-wasm-opt.WasmModule {
  {
    type_groups: types.map(t => { explicit_rec: false, subtypes: [t], }),
    imports: [],
    func_types,
    tables: [],
    memories: [],
    tags: [],
    globals: [],
    exports,
    start_func: None,
    elements: [],
    has_data_count: false,
    codes,
    datas: [],
    custom_sections: [],
    module_name: "",
    func_names: Map([]),
  }
}

///|
test "identical exported functions preserve distinct identities and deliberate aliases" {
  let code : @moon-wasm-opt.FuncBody = { locals: [], body: [I32Const(17)], }
  let source = regression_module(
    [regression_func_type([], [I32])],
    [0U, 0U],
    [code, code],
    [
      { name: "left", kind: Func, idx: 0U, },
      { name: "right", kind: Func, idx: 1U, },
      { name: "left_alias", kind: Func, idx: 0U, },
    ],
  )
  let (optimized, _) = @moon-wasm-opt.optimize_bytes(
    @moon-wasm-opt.encode_module(source),
    config=@moon-wasm-opt.opt_config(level=Oz, converge=true),
  )
  let result = @moon-wasm-opt.decode_module(optimized)
  assert_true(result.exports[0].idx != result.exports[1].idx)
  assert_eq(result.exports[0].idx, result.exports[2].idx)
}

///|
test "ICF still merges direct-call-only internal duplicates" {
  let code : @moon-wasm-opt.FuncBody = { locals: [], body: [I32Const(17)], }
  let source = regression_module(
    [regression_func_type([], [I32])],
    [0U, 0U, 0U],
    [{ locals: [], body: [Call(1U), Drop, Call(2U)], }, code, code],
    [{ name: "entry", kind: Func, idx: 0U, }],
  )
  let result = @moon-wasm-opt.pass_merge_funcs(source)
  assert_eq(result.codes.length(), 2)
  assert_eq(result.codes[0].body, [Call(1U), Drop, Call(1U)])
}

///|
fn regression_struct() -> @moon-wasm-opt.SubType {
  {
    is_final: true,
    explicit_sub: false,
    supers: [],
    comp: Struct([
      { storage: Val(I32), mutable: true, },
      { storage: Val(I32), mutable: true, },
    ]),
  }
}

///|
test "if folding preserves the non-null result produced inside its branches" {
  let ref_ty : @moon-wasm-opt.ValType = Ref(Concrete(0U))
  let nullable : @moon-wasm-opt.ValType = RefNull(Concrete(0U))
  let select_body : Array[@moon-wasm-opt.Instr] = [
    LocalGet(0U),
    If(Val(ref_ty), [LocalGet(1U), RefAsNonNull], [LocalGet(2U), RefAsNonNull]),
  ]
  let mod = regression_module(
    [
      regression_struct(),
      regression_func_type([I32, nullable, nullable], [ref_ty]),
    ],
    [1U],
    [{ locals: [], body: select_body, }],
    [{ name: "choose", kind: Func, idx: 0U, }],
  )
  let result = @moon-wasm-opt.pass_code_folding(mod)
  assert_eq(result.codes[0].body, select_body)
}

///|
test "type refinement preserves the non-null refinement of a nullable local" {
  let non_null : @moon-wasm-opt.ValType = Ref(Concrete(0U))
  let mod = regression_module(
    [regression_struct(), regression_func_type([], [non_null])],
    [1U],
    [
      {
        locals: [{ count: 1U, val_type: RefNull(Concrete(0U)), }],
        body: [StructNewDefault(0U), LocalSet(0U), LocalGet(0U), RefAsNonNull],
      },
    ],
    [{ name: "new", kind: Func, idx: 0U, }],
  )
  let result = @moon-wasm-opt.pass_wasmgc_type_refine(mod)
  assert_true(result.codes[0].body.contains(RefAsNonNull))
}

///|
test "GC struct shape can escape through short and explicit abstract references" {
  let signatures : Array[@moon-wasm-opt.ValType] = [
    ShortRef(b'\x6e'),
    ShortRef(b'\x6d'),
    Ref(Abstract(b'\x6b')),
    RefNull(Abstract(b'\x6e')),
  ]
  for output in signatures {
    let mod = regression_module(
      [regression_struct(), regression_func_type([], [output])],
      [1U],
      [{ locals: [], body: [I32Const(5), I32Const(9), StructNew(0U)], }],
      [{ name: "new", kind: Func, idx: 0U, }],
    )
    let result = @moon-wasm-opt.pass_wasmgc_gufa(mod)
    let refined = @moon-wasm-opt.pass_wasmgc_type_refine(mod)
    assert_eq(result.flat_types()[0], mod.flat_types()[0])
    assert_eq(refined.flat_types()[0], mod.flat_types()[0])
  }
}

///|
test "CSE v2 sinking never reads a local whose store was just removed" {
  let mod = regression_module(
    [regression_func_type([], [I32])],
    [0U],
    [
      {
        locals: [{ count: 2U, val_type: I32, }],
        body: [
          I32Const(37),
          LocalSet(0U),
          LocalGet(0U),
          LocalSet(1U),
          LocalGet(1U),
        ],
      },
    ],
    [],
  )
  let result = @moon-wasm-opt.pass_cse_v2(mod)
  assert_eq(result.codes[0].body, [I32Const(37), LocalSet(1U), I32Const(37)])
}

///|
test "similar-function merging distinguishes a mutable global read from a slot" {
  let prefix : Array[@moon-wasm-opt.Instr] = Array::make(60, Nop)
  let mod = {
    ..regression_module(
      [regression_func_type([], [I32])],
      [0U, 0U],
      [
        {
          locals: [],
          body: prefix + [GlobalGet(1U), GlobalGet(0U), NumOp(b'\x6b')],
        },
        {
          locals: [],
          body: prefix + [GlobalGet(0U), GlobalGet(2U), NumOp(b'\x6b')],
        },
      ],
      [],
    ),
    globals: [
      { global_type: { val_type: I32, mutable: true, }, init: [I32Const(11)], },
      { global_type: { val_type: I32, mutable: false, }, init: [I32Const(17)], },
      { global_type: { val_type: I32, mutable: false, }, init: [I32Const(23)], },
    ],
  }
  assert_eq(@moon-wasm-opt.pass_merge_similar_funcs(mod).codes, mod.codes)
}

///|
test "similar-function thunks preserve proper tail calls" {
  let make_body = (v : Int32) => {
    let body : Array[@moon-wasm-opt.Instr] = Array::make(60, Nop)
    body.push(LocalGet(0U))
    body.push(If(Val(I32), [LocalGet(0U), ReturnCall(2U)], [I32Const(v)]))
    body
  }
  let mod = regression_module(
    [regression_func_type([I32], [I32])],
    [0U, 0U, 0U],
    [
      { locals: [], body: make_body(17), },
      { locals: [], body: make_body(23), },
      {
        locals: [],
        body: [LocalGet(0U), I32Const(1), NumOp(b'\x6b'), ReturnCall(0U)],
      },
    ],
    [],
  )
  let result = @moon-wasm-opt.pass_merge_similar_funcs(mod)
  assert_eq(result.codes.length(), 4)
  assert_eq(result.codes[0].body, [LocalGet(0U), I32Const(17), ReturnCall(3U)])
  assert_eq(result.codes[1].body, [LocalGet(0U), I32Const(23), ReturnCall(3U)])
}

///|
test "inlining resets a callee local on every loop iteration" {
  let loop_body : Array[@moon-wasm-opt.Instr] = [
    Call(1U),
    LocalGet(0U),
    NumOp(b'\x6a'),
    LocalSet(0U),
    Br(0U),
  ]
  let mod = regression_module(
    [regression_func_type([], []), regression_func_type([], [I32])],
    [0U, 1U],
    [
      {
        locals: [{ count: 1U, val_type: I32, }],
        body: [Loop(Empty, loop_body)],
      },
      {
        locals: [{ count: 1U, val_type: I32, }],
        body: [LocalGet(0U), I32Const(7), LocalSet(0U)],
      },
    ],
    [],
  )
  let result = @moon-wasm-opt.pass_inline(mod, prefer_speed=true)
  assert_eq(result.codes[0].body, [
    Loop(Empty, [
      I32Const(0),
      LocalSet(1U),
      LocalGet(1U),
      I32Const(7),
      LocalSet(1U),
      LocalGet(0U),
      NumOp(b'\x6a'),
      LocalSet(0U),
      Br(0U),
    ]),
  ])
}

///|
test "CFG merging keeps stack-unwinding branches and typed block inputs" {
  let body : Array[@moon-wasm-opt.Instr] = [
    Block(Val(I32), [I64Const(123L), I32Const(9), Br(0U)]),
    Block(TypeIdx(0U), []),
  ]
  let mod = regression_module(
    [regression_func_type([I32], [I32]), regression_func_type([], [I32])],
    [1U],
    [{ locals: [], body, }],
    [],
  )
  assert_eq(@moon-wasm-opt.pass_cfg_merge(mod).codes[0].body, body)
}

///|
test "SIMD identity shuffle cannot remove a trapping second operand" {
  let lanes = b"\x00\x01\x02\x03\x04\x05\x06\x07\x08\x09\x0a\x0b\x0c\x0d\x0e\x0f"
  let body : Array[@moon-wasm-opt.Instr] = [
    LocalGet(0U),
    Call(1U),
    SimdShuffle(lanes),
  ]
  let mod = regression_module(
    [regression_func_type([V128], [V128]), regression_func_type([], [V128])],
    [0U, 1U],
    [{ locals: [], body, }, { locals: [], body: [Unreachable], }],
    [],
  )
  assert_eq(@moon-wasm-opt.pass_opt_simd(mod).codes[0].body, body)
}

///|
test "struct pruning preserves sibling identities in equivalent recursion groups" {
  let base : @moon-wasm-opt.SubType = {
    ..regression_func_type([], []),
    is_final: false,
    explicit_sub: true,
  }
  let field = (t : UInt32) => {
    (
      { storage: Val(Ref(Concrete(t))), mutable: false, } :
      @moon-wasm-opt.FieldType)
  }
  let base_struct : @moon-wasm-opt.SubType = {
    ..base,
    comp: Struct([field(0U), field(0U)]),
  }
  let mod = {
    ..regression_module([], [4U], [{ locals: [], body: [], }], [
      { name: "entry", kind: Func, idx: 0U, },
    ]),
    type_groups: [
      { explicit_rec: true, subtypes: [base, base_struct], },
      {
        explicit_rec: true,
        subtypes: [
          base,
          { ..base_struct, comp: Struct([field(2U), field(2U)]), },
        ],
      },
      {
        explicit_rec: true,
        subtypes: [
          { ..base, supers: [2U], },
          { ..base_struct, supers: [3U], comp: Struct([field(0U), field(2U)]), },
        ],
      },
    ],
  }
  assert_eq(@moon-wasm-opt.pass_wasmgc_gufa(mod).type_groups, mod.type_groups)
  assert_eq(
    @moon-wasm-opt.pass_wasmgc_type_refine(mod).type_groups,
    mod.type_groups,
  )
}

///|
test "struct pruning does not make a formerly failing cast succeed" {
  let source_struct = regression_struct()
  let empty_struct = { ..source_struct, comp: Struct([]), }
  let mod = regression_module(
    [source_struct, empty_struct, regression_func_type([], [I32])],
    [2U],
    [{ locals: [], body: [StructNewDefault(0U), RefTest(Concrete(1U))], }],
    [{ name: "entry", kind: Func, idx: 0U, }],
  )
  assert_eq(@moon-wasm-opt.pass_wasmgc_gufa(mod).type_groups, mod.type_groups)
  assert_eq(
    @moon-wasm-opt.pass_wasmgc_type_refine(mod).type_groups,
    mod.type_groups,
  )
}

///|
test "speed inliner bounds expansions and keeps recursive edges and try_table" {
  let try_body : Array[@moon-wasm-opt.Instr] = [
    TryTable(Empty, [CatchAll(0U)], [Call(1U)]),
  ]
  let source = regression_module(
    [regression_func_type([], [])],
    [0U, 0U, 0U, 0U],
    [
      { locals: [], body: [Call(3U)], },
      { locals: [], body: [Call(2U)], },
      { locals: [], body: [Call(0U)], },
      { locals: [], body: [Block(Empty, try_body)], },
    ],
    [{ name: "entry", kind: Func, idx: 3U, }],
  )
  let optimized = @moon-wasm-opt.pass_inline(source, prefer_speed=true)
  assert_eq(optimized.codes[0].body, source.codes[0].body)
  assert_eq(optimized.codes[1].body, source.codes[1].body)
  assert_eq(optimized.codes[2].body, source.codes[2].body)
  assert_eq(optimized.codes[3].body, source.codes[3].body)
}

///|
test "speed inliner skips a retained callee with expensive temporary bindings" {
  let caller : @moon-wasm-opt.FuncBody = {
    locals: [],
    body: [I32Const(42), I32Const(-17), Call(1U)],
  }
  let source = regression_module(
    [regression_func_type([], [I32]), regression_func_type([I32, I32], [I32])],
    [0U, 1U],
    [
      caller,
      { locals: [], body: [LocalGet(1U), LocalGet(0U), NumOp(b'\x6C')], },
    ],
    [
      { name: "entry", kind: Func, idx: 0U, },
      { name: "mul", kind: Func, idx: 1U, },
    ],
  )
  assert_eq(
    @moon-wasm-opt.pass_inline(source, prefer_speed=true).codes[0],
    caller,
  )
}

///|
test "packing function indices preserves aliases and tail calls across the LEB boundary" {
  let exports : Array[@moon-wasm-opt.Export] = Array::makei(130, i => {
    name: "f\{i}",
    kind: Func,
    idx: i.reinterpret_as_uint(),
  })
  exports.push({ name: "alias", kind: Func, idx: 129U, })
  let codes : Array[@moon-wasm-opt.FuncBody] = Array::makei(130, _ => {
    locals: [],
    body: [I32Const(17)],
  })
  let calls : Array[@moon-wasm-opt.Instr] = []
  for _ in 0..<32 {
    calls.push(Call(129U))
    calls.push(Drop)
  }
  calls.push(ReturnCall(129U))
  codes[0] = { locals: [], body: calls, }
  let source = regression_module(
    [regression_func_type([], [I32])],
    Array::make(130, 0U),
    codes,
    exports,
  )
  let (bytes, report) = @moon-wasm-opt.optimize_bytes(
    @moon-wasm-opt.encode_module(source),
    config={
      ..@moon-wasm-opt.opt_config(
        level=Oz,
        converge=false,
        enable_inline=Some(false),
      ),
      enable_outline: false,
    },
  )
  let packed = @moon-wasm-opt.decode_module(bytes)
  let target = packed.exports[129].idx
  let caller = packed.codes[packed.exports[0].idx.reinterpret_as_int()]
  assert_true(target < 128U)
  assert_eq(packed.exports[130].idx, target)
  assert_true(packed.exports[128].idx != target)
  assert_eq(caller.body[0], Call(target))
  assert_eq(caller.body.last(), Some(ReturnCall(target)))
  assert_true(
    report.passes
    .iter()
    .any(p => p.name == "pack-func-indices" && p.saved_bytes > 0),
  )
}

///|
test "CSE treats i64.eqz as unary and preserves the i32 beneath it" {
  let body : Array[@moon-wasm-opt.Instr] = [
    LocalGet(0U),
    LocalGet(1U),
    NumOp(b'\x50'),
    LocalSet(2U),
    Drop,
    LocalGet(0U),
    LocalGet(1U),
    NumOp(b'\x50'),
    NumOp(b'\x6A'),
  ]
  let source = regression_module(
    [regression_func_type([I32, I64], [I32])],
    [0U],
    [{ locals: [{ count: 1U, val_type: I32, }], body, }],
    [{ name: "entry", kind: Func, idx: 0U, }],
  )
  // The unary check may be reused. Both i32 operands must remain on the stack.
  assert_eq(@moon-wasm-opt.pass_local_cse(source).codes[0].body, [
    LocalGet(0U),
    LocalGet(1U),
    NumOp(b'\x50'),
    LocalSet(2U),
    Drop,
    LocalGet(0U),
    LocalGet(2U),
    NumOp(b'\x6A'),
  ])
}

///|
test "WasmGC ref prefilter keeps nullable casts and visits nested inherited casts" {
  let parent = { ..regression_struct(), is_final: false, explicit_sub: true, }
  let child = { ..regression_struct(), supers: [0U], explicit_sub: true, }
  let body : Array[@moon-wasm-opt.Instr] = [
    Block(Empty, [StructNewDefault(1U), RefCast(Concrete(0U)), Drop]),
    LocalGet(0U),
    RefAsNonNull,
    Drop,
  ]
  let source = regression_module(
    [parent, child, regression_func_type([RefNull(Concrete(0U))], [])],
    [2U],
    [{ locals: [], body, }],
    [{ name: "entry", kind: Func, idx: 0U, }],
  )
  assert_eq(@moon-wasm-opt.pass_wasmgc_opt(source).codes[0].body, [
    Block(Empty, [StructNewDefault(1U), Drop]),
    LocalGet(0U),
    RefAsNonNull,
    Drop,
  ])
}
