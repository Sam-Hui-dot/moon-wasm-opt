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
