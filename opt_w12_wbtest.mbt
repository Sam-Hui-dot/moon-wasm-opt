///|
test "void call leaves a result below its argument without rolling back a sibling" {
  let source = w4_module(
    (
      #|(module
      #| (func $sink (param i32))
      #| (func (export "run") (param i32) (result i32)
      #|   local.get 0 if (result i32)
      #|     i32.const 7 i32.const 1 call $sink
      #|   else i32.const 8 i32.const 2 call $sink end)
      #| (func (param i32)
      #|   local.get 0 if i32.const 1 call $sink else i32.const 2 call $sink end))
    ),
  )
  validate_module(source)
  let next = pass_gc_compact(source)
  validate_module(next)
  assert_eq(next.codes[1], source.codes[1])
  assert_true(next.codes[2].body is [_, If(Val(I32), _, _), Call(0U)])
  let wasm = encode_module(next)
  assert_true(run_wasm_bytes(wasm, "run", [Int32(0)]) is [Int32(8)])
  assert_true(run_wasm_bytes(wasm, "run", [Int32(1)]) is [Int32(7)])
}

///|
test "struct field reads cannot be hoisted from an empty if" {
  // A field read always produces a value. Exercise the candidate guard
  // directly since a reachable arm ending in such a read cannot be void.
  let m = w4_module("(module (type (struct (field i32) (field i8))))")
  for op in [Instr::StructGet(0U, 0U), StructGetS(0U, 1U), StructGetU(0U, 1U)] {
    let out : Array[Instr] = []
    compact_if(
      out,
      Empty,
      [LocalGet(1U), op],
      [LocalGet(2U), op],
      m,
      m.flat_types(),
      [],
    )
    assert_true(out is [If(Empty, _, _)])
    let valid : Array[Instr] = []
    compact_if(
      valid,
      Val(I32),
      [LocalGet(1U), op],
      [LocalGet(2U), op],
      m,
      m.flat_types(),
      [],
    )
    assert_true(valid is [If(Val(RefNull(Concrete(0U))), _, _), _])
  }
}

///|
test "stack forwarding across linear loads and stores preserves values and traps" {
  let source = w4_module(
    (
      #|(module (memory 1)
      #| (func (export "run") (param i32) (result i32) (local i32)
      #|   i32.const 0 i32.const 42 i32.store
      #|   i32.const 0 i32.load local.set 1
      #|   i32.const 0 local.get 0 i32.load8_u i32.store8
      #|   local.get 1 i32.const 0 i32.load i32.add)
      #| (func (param i32) (result i32) (local i32)
      #|   i32.const 0 i32.const 17 local.set 1
      #|   local.get 0 i32.store local.get 1))
    ),
  )
  let next = pass_gc_compact(source)
  validate_module(next)
  assert_true(next.codes[0].locals.is_empty())
  // The store consumes an address from below the forwarded value.
  assert_eq(next.codes[1], source.codes[1])
  for m in [source, next] {
    let wasm = encode_module(m)
    assert_true(run_wasm_bytes(wasm, "run", [Int32(0)]) is [Int32(84)])
    assert_true(run_wasm_bytes(wasm, "run", [Int32(4)]) is [Int32(42)])
    let trap = Some(run_wasm_bytes(wasm, "run", [Int32(65536)])) catch {
      _ => None
    }
    assert_true(trap is None)
  }
}

///|
test "signed heap indices get the one byte slots ahead of unsigned uses" {
  let wat = StringBuilder()
  wat.write_string("(module ")
  for _ in 0..<65 {
    wat.write_string("(type (struct)) ")
  }
  wat.write_string("(func ")
  for i in 0..<64 {
    wat.write_string("struct.new \{i} drop struct.new \{i} drop ")
  }
  wat.write_string("ref.null 64 drop))")
  let source = w4_module(wat.to_string())
  let next = pass_pack_type_indices(source)
  validate_module(next)
  assert_true(encoded_module_size(next) < encoded_module_size(source))
}
