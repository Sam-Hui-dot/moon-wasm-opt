///|
test "outlining shares typed stack sequences across different local maps" {
  let sequence =
    #| i32.const 12345678 i32.mul i32.const 12345679 i32.xor
    #| i32.const 12345680 i32.add i32.const 12345681 i32.mul
    #| i32.const 12345682 i32.xor i32.const 12345683 i32.mul
    #| i32.const 12345684 i32.add i32.const 12345685 i32.mul
  let source = wat_to_wasm(
    "(module (func (export \"a\") (param i32) (result i32) local.get 0 \{sequence})" +
    " (func (export \"b\") (param i64 i32) (result i32) local.get 1 \{sequence}))",
  )
  let changed = pass_outline_sequences(decode_module(source))
  let result = encode_module(changed)
  assert_true(result.length() < source.length())
  assert_true(changed.codes[0].body.iter().any(i => i is Call(2U)))
  assert_true(changed.codes[1].body.iter().any(i => i is Call(2U)))
  validate_bytes(result)
}

///|
test "similar calls use typed dispatch while preserving exported and table identities" {
  let common =
    #| i32.const 200000001 i32.xor i32.const 200000002 i32.mul
    #| i32.const 200000003 i32.xor i32.const 200000004 i32.mul
    #| i32.const 200000005 i32.xor i32.const 200000006 i32.mul
    #| i32.const 200000007 i32.xor i32.const 200000008 i32.mul
  let source = wat_to_wasm(
    "(module (type $t (func (param i32) (result i32)))" +
    "(func $x (type $t) local.get 0 i32.const 1 i32.add)" +
    "(func $y (type $t) local.get 0 i32.const 2 i32.add)" +
    "(func $a (export \"a\") (type $t) local.get 0 call $x \{common})" +
    "(func $b (export \"b\") (type $t) local.get 0 call $y \{common})" +
    "(table 2 funcref) (elem (i32.const 0) func $a $b))",
  )
  let original = decode_module(source)
  let changed = pass_merge_similar_calls(original)
  assert_eq(changed.exports, original.exports)
  assert_eq(changed.elements, original.elements)
  assert_true(
    changed.codes[4].body
    is [LocalGet(0U), LocalGet(1U), If(_, [Call(1U)], [Call(0U)]), ..],
  )
  let result = encode_module(changed)
  assert_true(result.length() < source.length())
  validate_bytes(result)
}

///|
test "stack cleanup removes dead scalars and preserves potential traps" {
  let body : Array[Instr] = [
    LocalGet(0U),
    I32Const(7),
    NumOp(b'\x6a'),
    Drop,
    LocalGet(0U),
    LocalGet(1U),
    NumOp(b'\x6d'),
    Drop,
  ]
  assert_eq(peephole_seq(body), [
    LocalGet(0U),
    LocalGet(1U),
    NumOp(b'\x6d'),
    Drop,
  ])
}

///|
test "CFG lowers a valueless outward if branch into br_if" {
  let source = wat_to_wasm(
    "(module (func (param i32) (result i32) (block local.get 0 (if (then br 1)) nop) i32.const 9))",
  )
  let changed = pass_cfg_merge(decode_module(source))
  assert_true(
    changed.codes[0].body
    is [Block(Empty, [LocalGet(0U), BrIf(0U), Nop]), I32Const(9)],
  )
  validate_bytes(encode_module(changed))
}
