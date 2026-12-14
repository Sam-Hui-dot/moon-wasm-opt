///|
test "W14 O2 forwards independent arguments across a single-result if" {
  let m = w4_module(
    (
      #|(module
      #|  (func (export "run") (param i32 i32) (result i32) (local i32)
      #|    local.get 0 if (result i32) i32.const 3 else i32.const 9 end
      #|    local.set 2 local.get 1 local.get 2 i32.sub))
    ),
  )
  let next = pass_forward_operands(m, structured=true)
  validate_module(next)
  assert_true(next.codes[0].locals.is_empty())
  assert_true(encoded_module_size(next) < encoded_module_size(m))
  for source in [m, next] {
    let bytes = encode_module(source)
    assert_true(
      run_wasm_bytes(bytes, "run", [Int32(1), Int32(7)]) is [Int32(4)],
    )
    assert_true(
      run_wasm_bytes(bytes, "run", [Int32(0), Int32(7)]) is [Int32(-2)],
    )
  }
}

///|
test "W14 a condition tee or nested write prevents forwarding" {
  let m = w4_module(
    (
      #|(module
      #|  (func (param i32 i32) (result i32) (local i32)
      #|    local.get 0 local.tee 1 if (result i32) i32.const 3 else i32.const 9 end
      #|    local.set 2 local.get 1 local.get 2 i32.sub)
      #|  (func (param i32 i32) (result i32) (local i32)
      #|    local.get 0 if (result i32) i32.const 3
      #|    else block i32.const 5 local.set 1 end i32.const 9 end
      #|    local.set 2 local.get 1 local.get 2 i32.sub))
    ),
  )
  assert_eq(pass_forward_operands(m, structured=true), m)
}

///|
test "W14 O2 removes private calls without creating outline helpers" {
  let m = w4_module(
    (
      #|(module
      #|  (type $s (struct (field i32)))
      #|  (func $read (param (ref $s)) (result i32) local.get 0 struct.get $s 0)
      #|  (func (export "run") (result i32)
      #|    i32.const 3 struct.new $s call $read
      #|    i32.const 4 struct.new $s call $read i32.sub))
    ),
  )
  let config = opt_config(level=O2)
  assert_false(config.enable_outline)
  let (bytes, report) = optimize_bytes(encode_module(m), config~)
  validate_bytes(bytes)
  assert_eq(report.after_funcs, 1)
  assert_true(report.rounds <= 2)
  assert_false(
    report.passes.any(p => {
      p.name.contains("outline") || p.name.contains("merge-similar")
    }),
  )
  assert_true(run_wasm_bytes(bytes, "run", []) is [Int32(-1)])
}
