///|
fn assert_wat_roundtrip(source : String) -> @moon-wasm-opt.WasmModule raise {
  let original = @moon-wasm-opt.wat_to_wasm(source)
  @moon-wasm-opt.validate_bytes(original)
  let printed = @moon-wasm-opt.wasm_to_wat(original)
  let rebuilt = @moon-wasm-opt.wat_to_wasm(printed)
  @moon-wasm-opt.validate_bytes(rebuilt)
  let first = @moon-wasm-opt.decode_module(original)
  let second = @moon-wasm-opt.decode_module(rebuilt)
  assert_eq(first, second)
  first
}

///|
test "WAT resolves mixed folded and linear instructions, forward names and implicit type uses" {
  let mod = assert_wat_roundtrip(
    (
      #|(module
      #|  (func $f (export "f") (param $x i32) (result i32) (local $y i32)
      #|    local.get $x
      #|    (local.set $y (call $g))
      #|    block $done (result i32)
      #|      (br $done (local.get $y))
      #|    end $done)
      #|  (func $g (param i32) (result i32) (i32.add (local.get 0) (i32.const 7))))
    ),
  )
  assert_eq(mod.type_groups.length(), 1)
  assert_eq(mod.func_types, [0U, 0U])
  assert_eq(mod.codes[0].body, [
    LocalGet(0U),
    Call(1U),
    LocalSet(1U),
    Block(Val(I32), [LocalGet(1U), Br(0U)]),
  ])
}

///|
test "WAT reassembles recursive GC types and named struct fields" {
  let mod = assert_wat_roundtrip(
    (
      #|(module
      #|  (rec
      #|    (type $node (sub (struct (field $next (ref null $node)))))
      #|    (type $leaf (sub final $node (struct (field $next (ref null $node)) (field i32)))))
      #|  (type $ints (array (mut i16)))
      #|  (func (param $n (ref $leaf)) (result (ref null $node))
      #|    (struct.get $node $next (local.get $n)))
      #|  (func (result (ref $ints)) (array.new_default $ints (i32.const 3))))
    ),
  )
  assert_true(mod.type_groups[0].explicit_rec)
  assert_eq(mod.type_groups[0].subtypes[1].supers, [0U])
  assert_eq(mod.codes[0].body, [LocalGet(0U), StructGet(0U, 0U)])
}

///|
test "WAT implicit type uses preserve recursive group identity" {
  let mod = assert_wat_roundtrip(
    (
      #|(module
      #|  (rec (type $sig (func)) (type $other (struct)))
      #|  (func $target)
      #|  (elem declare func $target)
      #|  (func (export "same") (result i32)
      #|    ref.func $target
      #|    ref.test (ref $sig)))
    ),
  )
  let values = @moon-wasm-opt.run_wasm_bytes(
    @moon-wasm-opt.encode_module(mod),
    "same",
    [],
  )
  assert_true(values is [Int32(0)])
}

///|
test "WAT bare function indices require an inline table or implicit active table use" {
  ignore(
    assert_wat_roundtrip(
      "(module (func) (table 1 funcref) (elem (i32.const 0) 0))",
    ),
  )
  for
    source in [
      "(module (func) (elem 0))", "(module (func) (elem declare 0))", "(module (func) (table 1 funcref) (elem (table 0) (i32.const 0) 0))",
      "(module (func) (table 1 funcref) (elem (i32.const 0) (ref.func 0)))", "(module (elem funcref nop))",
    ] {
    let rejected = try {
      ignore(@moon-wasm-opt.parse_wat_module(source))
      false
    } catch {
      @moon-wasm-opt.WatError::WatSyntax(_, _, _) => true
    }
    assert_true(rejected, msg=source)
  }
}

///|
test "WAT round-trips try_table catch labels and SIMD immediates" {
  let mod = assert_wat_roundtrip(
    (
      #|(module
      #|  (tag $err (param i32))
      #|  (memory 1)
      #|  (func (result i32)
      #|    (block $caught (result i32)
      #|      (try_table (result i32) (catch $err $caught) (throw $err (i32.const 42)))))
      #|  (func (result v128)
      #|    (v128.load16_lane offset=2 align=1 5
      #|      (i32.const 0) (v128.const f64x2 0x1.fp+3 -inf))))
    ),
  )
  assert_eq(mod.codes[0].body, [
    Block(Val(I32), [
      TryTable(Val(I32), [Catch(0U, 0U)], [I32Const(42), Throw(0U)]),
    ]),
  ])
  assert_eq(
    mod.codes[1].body[2],
    SimdMemLaneOp(85U, { align: 0U, mem_idx: 0U, offset: 2UL, }, b'\x05'),
  )
}

///|
test "WAT preserves NaN payloads, ties-to-even, minimum subnormals and negative zero" {
  let mod = assert_wat_roundtrip(
    (
      #|(module
      #|  (global f32 (f32.const -nan:0x012345))
      #|  (global f32 (f32.const 1.000000059604644775390625))
      #|  (global f32 (f32.const 1.000000059604644775390626))
      #|  (global f64 (f64.const 0x1p-1074))
      #|  (global f64 (f64.const -0)))
    ),
  )
  assert_eq(mod.globals.map(g => g.init), [
    [F32Const(0xFF81_2345U)],
    [F32Const(0x3F80_0000U)],
    [F32Const(0x3F80_0001U)],
    [F64Const(1UL)],
    [F64Const(0x8000_0000_0000_0000UL)],
  ])
}

///|
test "WAT accepts nested comments and exact escaped byte strings and names" {
  let mod = assert_wat_roundtrip(
    (
      #|;; a comment
      #|(module (; outer (; nested ;) ;)
      #|  (memory (export "\u{4E2D}文") 1)
      #|  (data (i32.const 0) "\00\ff'\t\n\r\"\\"))
    ),
  )
  assert_eq(mod.exports[0].name, "中文")
  assert_eq(mod.datas[0].data, b"\x00\xFF'\t\n\r\"\\")
}

///|
test "WAT reports one-based line and column for malformed syntax" {
  let source = "(module\r\n  (func (call $missing)))"
  let captured = try {
    ignore(@moon-wasm-opt.parse_wat_module(source))
    None
  } catch {
    @moon-wasm-opt.WatError::WatSyntax(line, column, message) =>
      Some((line, column, message))
  }
  assert_eq(captured, Some((2, 15, "unknown function identifier $missing")))
}

///|
test "WAT rejects duplicate symbols, invalid escapes, and out-of-range literals" {
  for
    source in [
      "(module (func $f) (func $f))",
      "(module (func (param $p i32) (local $p i32)))",
      (
        #|(module (memory 1) (data "\u{D800}"))
      ),
      (
        #|(module (func $""))
      ),
      "(module (global f32 (f32.const nan:0x800000)))",
      "(module (global i32 (i32.const 4294967296)))",
      "(module (func (if i32.const 0 (then))))",
      "(module (elem declare))",
    ] {
    let rejected = try {
      ignore(@moon-wasm-opt.parse_wat_module(source))
      false
    } catch {
      @moon-wasm-opt.WatError::WatSyntax(_, _, _) => true
    }
    assert_true(rejected, msg=source)
  }
}

///|
test "WAT assembly can precede static validation" {
  let binary = @moon-wasm-opt.wat_to_wasm("(module (func (result i32)))")
  let rejected = try {
    @moon-wasm-opt.validate_bytes(binary)
    false
  } catch {
    _ => true
  }
  assert_true(rejected)
}
