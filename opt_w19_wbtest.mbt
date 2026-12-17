///|
test "W19 only eager canonical predicates on non-trapping reads" {
  let rhs : Array[Instr] = [LocalGet(0U), StructGet(0U, 0U), NumOp(b'\x45')]
  let cond : Instr = NumOp(b'\x45')
  let out = [cond]
  assert_false(
    combine_predicates(out, [I32Const(1)], rhs, [RefNull(Concrete(0U))]),
  )
  assert_false(
    combine_predicates([LocalGet(1U)], [I32Const(1)], rhs, [Ref(Concrete(0U))]),
  )
  assert_false(combine_predicates(out, [I32Const(1)], [Call(0U), cond], []))
  assert_false(
    combine_predicates(
      out,
      [I32Const(1)],
      [I32Const(1), I32Const(0), NumOp(b'\x6e'), cond],
      [],
    ),
  )
  assert_true(combine_predicates(out, [I32Const(1)], rhs, [Ref(Concrete(0U))]))
  assert_eq(out, [cond] + rhs + [NumOp(b'\x72')])
  let m = w4_module(
    (
      #|(module (type (struct (field i32)))
      #| (func (export "run") (param i32) (result i32) (local (ref null 0))
      #| local.get 0 i32.eqz if (result i32) i32.const 1
      #| else local.get 1 struct.get 0 0 i32.eqz end))
    ),
  )
  let (bytes, _) = optimize_bytes(encode_module(m))
  assert_true(run_wasm_bytes(bytes, "run", [Int32(0)]) is [Int32(1)])
  let trap = Some(run_wasm_bytes(bytes, "run", [Int32(1)])) catch { _ => None }
  assert_true(trap is None)
}

///|
test "W19 outline a nested void branch with distinct captures and ordered effects" {
  let block = " local.get 0 if local.get 1 global.get 0 i32.add global.set 0 else local.get 2 if global.get 0 i32.const 3 i32.sub global.set 0 end end"
  let m = w4_module(
    "(module (global (mut i32) (i32.const 0)) (func (export \"run\") (param i32 i32 i32) (result i32)" +
    block +
    block +
    block +
    block +
    " global.get 0))",
  )
  let next = pass_outline_branches(m)
  validate_module(next)
  assert_eq(next.codes.length(), 2)
  assert_true(encoded_module_size(next) < encoded_module_size(m))
  for
    (x, y, z, result) in [
      (1, 4, 0, 16),
      (0, 9, 1, -12),
      (0, 9, 0, 0),
      (2, -3, 1, -12),
    ] {
    let args : Array[InterpValue] = [Int32(x), Int32(y), Int32(z)]
    assert_true(
      run_wasm_bytes(encode_module(next), "run", args) is [Int32(v)] &&
      v == result,
    )
  }
  for op in [LocalSet(0U), LocalTee(1U), Br(0U), Return, BrIf(1U)] {
    assert_true(
      branch_template(If(Empty, [If(Empty, [op], [])], []), [I32, I32]) is None,
    )
  }
}

///|
fn w19_wrap(payload : Bytes, id : Byte) -> Bytes {
  let writer = BinWriter::new()
  writer.write_bytes(b"\x00asm\x0d\x00\x01\x00")
  writer.write_byte(id)
  writer.write_u32(payload.length().reinterpret_as_uint())
  writer.write_bytes(payload)
  writer.to_bytes()
}

///|
test "component preserves padded lengths, sibling bytes, imports and nested boundaries" {
  let m = w4_module(
    (
      #|(module (import "host" "unused" (func (param i64)))
      #| (func (export "run") (result i32) i32.const 6 i32.const 7 i32.mul))
    ),
  )
  let core = encode_module(m)
  let padded = b"\x00\x85\x00\x04name"
  let unchanged = b"\x01\x88\x00\x00asm\x01\x00\x00\x00"
  let child = w19_wrap(
      core + b"\x00\x65\x00" + Bytes::make(100, b'\x00'),
      b'\x01',
    ) +
    padded
  let input = w19_wrap(child, b'\x04') + unchanged
  let (result, stats) = optimize_component_bytes(
    input,
    config=opt_config(prune_unused_imports=true),
  )
  assert_eq(stats.optimized_count, 1)
  assert_eq(stats.skipped_count, 1)
  assert_eq(stats.children[0].core_modules[0].offset, 22)
  assert_eq(stats.saved_bytes, stats.children[0].saved_bytes + 1)
  assert_eq(result[result.length() - unchanged.length():].to_owned(), unchanged)
  validate_component(result)
  let nested = decode_component(result).children[0]
  let end = nested.offset + nested.total_bytes
  assert_eq(result[end - padded.length():end].to_owned(), padded)
  let entry = nested.core_modules[0]
  let after = decode_module(
    result[entry.offset:entry.offset + entry.bytes].to_owned(),
  )
  assert_eq(after.imports, m.imports)
  assert_eq(after.exports[0].name, "run")
  let with_map = input + b"\x00\x04\x03map"
  let (kept, skip) = optimize_component_bytes(
    with_map,
    config=opt_config(strip_custom=false),
  )
  assert_eq(kept, with_map)
  assert_eq(skip.skipped_count, 2)
  assert_true(
    skip.children[0].core_modules[0].skip_reason is Some(reason) &&
    reason.contains("map"),
  )
  let (smaller, _) = optimize_component_bytes(with_map)
  assert_true(smaller.length() < with_map.length())
  assert_eq(smaller[smaller.length() - 6:].to_owned(), b"\x00\x04\x03map")
}

///|
test "component ABI comparison tolerates renumbering but rejects signature changes" {
  let groups = Map([])
  let next : Ref[UInt32] = { val: 0U, }
  fn abi(source : String) -> (Array[Import], Array[Import]) raise {
    component_core_abi(w4_module(source), groups, next)
  }
  let a = abi("(module (func (export \"f\") (param i32)))")
  let b = abi("(module (type (struct)) (func (export \"f\") (param i32)))")
  assert_true(a == b)
  assert_true(a != abi("(module (func (export \"f\") (param i64)))"))
  assert_true(a != abi("(module (func (export \"g\") (param i32)))"))
}
