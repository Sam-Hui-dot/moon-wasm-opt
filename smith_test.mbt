///|
test "smith is deterministic across calls and emits valid modules for all profiles" {
  let profiles : Array[@moon-wasm-opt.SmithProfile] = [
    Core,
    Multivalue,
    Gc,
    Simd,
  ]
  for profile in profiles {
    let config = @moon-wasm-opt.smith_config(profile~)
    for seed in [0UL, 1UL, 5UL, 17UL, 0xffffffffffffffffUL] {
      let module_ast = @moon-wasm-opt.generate_test_module(seed, config~)
      let bytes = @moon-wasm-opt.generate_test_wasm_bytes(seed, config~)
      assert_eq(bytes, @moon-wasm-opt.encode_module(module_ast))
      assert_eq(bytes, @moon-wasm-opt.generate_test_wasm_bytes(seed, config~))
      @moon-wasm-opt.validate_module(module_ast)
      @moon-wasm-opt.validate_bytes(bytes)
      assert_true(module_ast.codes.length() <= config.max_functions)
      assert_true(module_ast.imports.is_empty())
      assert_eq(module_ast.exports.length(), 1)
      assert_eq(module_ast.exports[0].name, "run")
      let wat = @moon-wasm-opt.wasm_to_wat(bytes)
      @moon-wasm-opt.validate_bytes(@moon-wasm-opt.wat_to_wasm(wat))
    }
    assert_true(
      @moon-wasm-opt.generate_test_wasm_bytes(0UL, config~) !=
      @moon-wasm-opt.generate_test_wasm_bytes(1UL, config~),
    )
  }
}

///|
test "smith validates configuration bounds and permits one straight-line function" {
  let profiles : Array[@moon-wasm-opt.SmithProfile] = [
    Core,
    Multivalue,
    Gc,
    Simd,
  ]
  for profile in profiles {
    let config = @moon-wasm-opt.smith_config(
      max_functions=1,
      max_depth=0,
      profile~,
    )
    let module_ast = @moon-wasm-opt.generate_test_module(0UL, config~)
    assert_eq(module_ast.codes.length(), 1)
    assert_true(module_ast.tables.is_empty())
    for instr in module_ast.codes[0].body {
      assert_false(
        instr is Block(_, _) || instr is Loop(_, _) || instr is If(_, _, _),
      )
    }
    @moon-wasm-opt.validate_module(module_ast)
    let max_config = @moon-wasm-opt.smith_config(
      max_functions=64,
      max_depth=16,
      profile~,
    )
    @moon-wasm-opt.validate_bytes(
      @moon-wasm-opt.generate_test_wasm_bytes(0UL, config=max_config),
    )
  }
  for
    config in [
      @moon-wasm-opt.smith_config(max_functions=0),
      @moon-wasm-opt.smith_config(max_functions=65),
      @moon-wasm-opt.smith_config(max_depth=-1),
      @moon-wasm-opt.smith_config(max_depth=17),
    ] {
    let rejected = try {
      ignore(@moon-wasm-opt.generate_test_module(0UL, config~))
      false
    } catch {
      @moon-wasm-opt.WasmError::InvalidInput(_) => true
      error => raise error
    }
    assert_true(rejected)
  }
}
