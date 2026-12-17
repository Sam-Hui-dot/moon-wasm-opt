///|
test "W20 signed bounds require a non-null receiver and preserve negative limits" {
  let m = w4_module(
    (
      #|(module (type (struct (field i32)))
      #| (func (param i32 (ref 0)) (result i32)
      #|  local.get 0 i32.const 0 i32.lt_s if (result i32) i32.const 1
      #|  else local.get 0 local.get 1 struct.get 0 0 i32.ge_s end)
      #| (func (export "run") (param i32 i32) (result i32)
      #|  local.get 0 local.get 1 struct.new 0 call 0)
      #| (func (export "null") (param i32) (result i32) (local (ref null 0))
      #|  local.get 0 i32.const 0 i32.lt_s if (result i32) i32.const 1
      #|  else local.get 0 local.get 1 struct.get 0 0 i32.ge_s end))
    ),
  )
  assert_eq(pass_gc_compact(m).codes[0], m.codes[0])
  let next = pass_gc_compact(m, predicates=true)
  validate_module(next)
  assert_true(next.codes[0].body.last() is Some(NumOp(b'\x72')))
  assert_eq(next.codes[2], m.codes[2])
  let bytes = encode_module(next)
  for (i, n, expected) in [(-1, 2, 1), (0, -1, 1), (1, 2, 0), (2, 2, 1)] {
    assert_true(
      run_wasm_bytes(bytes, "run", [Int32(i), Int32(n)]) is [Int32(v)] &&
      v == expected,
    )
  }
  assert_true(run_wasm_bytes(bytes, "null", [Int32(-1)]) is [Int32(1)])
  let trap = Some(run_wasm_bytes(bytes, "null", [Int32(0)])) catch { _ => None }
  assert_true(trap is None)
}

///|
test "W20 nested back edges keep stores used only on the next iteration" {
  let m = w4_module(
    (
      #|(module
      #| (func (export "run") (param i32) (result i32) (local i32 i32 i32)
      #|  loop
      #|   local.get 1 local.set 2
      #|   loop
      #|    local.get 0 local.set 1
      #|    i32.const 9 local.set 3
      #|    local.get 0 i32.const 1 i32.sub local.tee 0 br_if 1
      #|   end
      #|  end local.get 2))
    ),
  )
  let next = pass_coalesce_locals(pass_local_dse(m))
  validate_module(next)
  for (input, expected) in [(1, 0), (2, 2), (5, 2)] {
    assert_true(
      run_wasm_bytes(encode_module(next), "run", [Int32(input)]) is [Int32(v)] &&
      v == expected,
    )
  }
}
