///|
test "stack forwarding holds the old value across effects and respects stack height" {
  let source = w4_module(
    (
      #|(module
      #|  (global $g (mut i32) i32.const 9)
      #|  (func $write i32.const 41 global.set $g)
      #|  (func (export "run") (param i32) (result i32) (local i32 i32)
      #|    global.get $g local.set 1 call $write local.get 1
      #|    local.get 0 local.set 2 i32.const 17 local.set 0 local.get 2
      #|    i32.add global.get $g i32.add)
      #|  (func (result i32) (local i32)
      #|    i32.const 1 local.set 0 call $write local.get 0 local.get 0 i32.add)
      #|  (func (result i32) (local i32)
      #|    i32.const 1 local.set 0 i32.const 2 local.get 0 i32.sub)
      #|  (func (result i32) (local i32)
      #|    i32.const 1 local.set 0 i32.const 2 local.set 0 local.get 0))
    ),
  )
  let next = pass_gc_compact(source)
  validate_module(next)
  assert_true(next.codes[1].locals.is_empty())
  assert_true(
    next.codes[2].body is [_, LocalTee(0U), Call(0U), LocalGet(0U), _],
  )
  assert_eq(next.codes[3], source.codes[3])
  for m in [source, next] {
    assert_true(
      run_wasm_bytes(encode_module(m), "run", [Int32(6)]) is [Int32(56)],
    )
  }
  assert_true(next.codes[4].body is [_, LocalSet(0U), I32Const(2)])
}

///|
test "stack forwarding retains writes visible at a try_table catch target" {
  let source = w4_module(
    (
      #|(module
      #| (tag $e)
      #| (func $fail throw $e)
      #| (func (export "run") (result i32) (local i32)
      #|   block $caught
      #|     try_table (catch $e $caught)
      #|       i32.const 53 local.set 0 call $fail local.get 0 return
      #|     end
      #|   end local.get 0))
    ),
  )
  let next = pass_gc_compact(source)
  validate_module(next)
  assert_true(
    next.codes[1].body is [Block(_, [TryTable(_, _, [_, LocalTee(0U), ..])]), _],
  )
  for m in [source, next] {
    assert_true(run_wasm_bytes(encode_module(m), "run", []) is [Int32(53)])
  }
}

///|
test "select accepts complete pure expressions and typed references, never speculative traps or writes" {
  let source = w4_module(
    (
      #|(module
      #| (global $g (mut i32) i32.const 0)
      #| (func (export "run") (param i32) (result i32)
      #|   local.get 0 i32.const 3 i32.lt_s if (result i32)
      #|     local.get 0 i32.const 2 i32.mul else i32.const 9 end)
      #| (func (param i32 externref) (result externref)
      #|   local.get 0 if (result externref) local.get 1 else ref.null extern end)
      #| (func (export "safe") (param i32) (result i32)
      #|   local.get 0 if (result i32) i32.const 12 else i32.const 1 i32.const 0 i32.div_u end)
      #| (func (param i32) (result i32)
      #|   local.get 0 if (result i32) i32.const 7 global.set $g i32.const 3 else global.get $g end)
      #| (func (param i32) (result i32)
      #|   local.get 0 if (result i32) i32.const 1 else f32.const nan i32.trunc_f32_s end))
    ),
  )
  let next = pass_gc_compact(source)
  validate_module(next)
  assert_true(next.codes[0].body.last() is Some(Select))
  assert_true(next.codes[1].body.last() is Some(SelectTyped([_])))
  for i in 2..<5 {
    assert_eq(source.codes[i], next.codes[i])
  }
  for m in [source, next] {
    let wasm = encode_module(m)
    assert_true(run_wasm_bytes(wasm, "run", [Int32(-1)]) is [Int32(-2)])
    assert_true(run_wasm_bytes(wasm, "run", [Int32(4)]) is [Int32(9)])
    assert_true(run_wasm_bytes(wasm, "safe", [Int32(1)]) is [Int32(12)])
    let trapped = Some(run_wasm_bytes(wasm, "safe", [Int32(0)])) catch {
      _ => None
    }
    assert_true(trapped is None)
  }
}

///|
test "shared prefixes preserve the condition and common tails execute once" {
  let source = w4_module(
    (
      #|(module
      #| (type $box (struct (field i32)))
      #| (global $g (mut i32) i32.const 0)
      #| (func $add (param i32) (result i32) local.get 0 global.get $g i32.add)
      #| (func (export "run") (param i32) (result i32) (local i32)
      #|   local.get 0 if (result i32)
      #|     i32.const 8 global.set $g i32.const 1
      #|   else i32.const 8 global.set $g i32.const 3 end local.set 1
      #|   local.get 0 if (result i32) local.get 1 call $add
      #|   else i32.const 7 call $add end)
      #| (func (param i32 (ref $box) (ref $box)) (result i32)
      #|   local.get 0 if (result i32) local.get 1 struct.get $box 0
      #|   else local.get 2 struct.get $box 0 end)
      #| (func (param i32) (result i32)
      #|   local.get 0 if (result i32) i32.const 0 local.set 0 i32.const 4
      #|   else i32.const 0 local.set 0 i32.const 3 end)
      #| (func (param i32) (result i32) (local i32)
      #|   local.get 0 if i32.const 6 local.set 1 else i32.const 7 local.set 1 end local.get 1))
    ),
  )
  let next = pass_gc_compact(source)
  validate_module(next)
  assert_true(next.codes[1].body is [I32Const(8), GlobalSet(_), .., Call(0U)])
  assert_true(next.codes[2].body.last() is Some(StructGet(_, _)))
  assert_eq(next.codes[3], source.codes[3])
  assert_true(next.codes[4].body is [_, If(Val(I32), _, _), LocalTee(1U)])
  for m in [source, next] {
    assert_true(
      run_wasm_bytes(encode_module(m), "run", [Int32(0)]) is [Int32(15)],
    )
    assert_true(
      run_wasm_bytes(encode_module(m), "run", [Int32(1)]) is [Int32(9)],
    )
  }
}

///|
test "nested guards require normalized booleans and adjust both branch depths" {
  let source = w4_module(
    (
      #|(module
      #| (func (export "run") (param i32 i32) (result i32)
      #|   block local.get 0 i32.eqz if local.get 1 i32.eqz if br 2 end end
      #|     i32.const 4 return end i32.const 5)
      #| (func (param i32 i32) local.get 0 if local.get 1 if unreachable end end)
      #| (func (export "exit") (param i32) (result i32)
      #|   block local.get 0 if (result i32) br 1 else i32.const 7 end return end i32.const 8))
    ),
  )
  let next = pass_gc_compact(source)
  validate_module(next)
  assert_true(
    next.codes[0].body
    is [Block(_, [_, _, _, _, NumOp(b'\x71'), If(_, [Br(1U)], []), ..]), _],
  )
  assert_eq(next.codes[1], source.codes[1])
  assert_true(next.codes[2].body is [Block(_, [_, BrIf(0U), ..]), _])
  for m in [source, next] {
    let wasm = encode_module(m)
    assert_true(run_wasm_bytes(wasm, "run", [Int32(0), Int32(0)]) is [Int32(5)])
    assert_true(run_wasm_bytes(wasm, "run", [Int32(0), Int32(2)]) is [Int32(4)])
    assert_true(run_wasm_bytes(wasm, "exit", [Int32(1)]) is [Int32(8)])
    assert_true(run_wasm_bytes(wasm, "exit", [Int32(0)]) is [Int32(7)])
  }
}

///|
test "single-write struct aliases must be dominated and cannot escape" {
  let start =
    #|(module (type $box (struct (field i32)))
    #| (func (export "run") (param i32) (result i32)
    #|   (local (ref $box) (ref null $box) (ref null $box))
    #|   i32.const 21 struct.new $box local.set 1
    #|   local.get 1 local.set 2
  let source = w4_module(
    start +
    "\n" +
    (
      #|   local.get 2 local.set 3
      #|   local.get 3 struct.get $box 0 local.get 2 struct.get $box 0 i32.add))
    ),
  )
  let next = pass_local_struct_sra(source)
  validate_module(next)
  assert_true(encoded_module_size(next) < encoded_module_size(source))
  assert_false(next.flat_types().iter().any(t => t.comp is Struct(_)))
  assert_true(
    run_wasm_bytes(encode_module(next), "run", [Int32(0)]) is [Int32(42)],
  )
  for
    end in [
      "local.get 2 local.get 1 ref.eq))", "ref.null $box local.set 2 local.get 2 struct.get $box 0))",
      "local.get 0 if local.get 2 local.set 3 end local.get 3 struct.get $box 0))",
    ] {
    let m = w4_module(start + "\n" + end)
    assert_true(physical_equal(m, pass_local_struct_sra(m)))
  }
}

///|
test "late propagation enters single-entry arms, invalidates writes, and resets at loops" {
  let source = w4_module(
    (
      #|(module
      #| (func (export "run") (param i32) (result i32) (local i32 i32)
      #|   local.get 0 local.set 1 i32.const 5 local.set 2
      #|   local.get 0 if (result i32)
      #|     i32.const 17 local.set 0 local.get 1 local.get 2 i32.add
      #|   else block (result i32) local.get 1 end end)
      #| (func (export "loop") (result i32) (local i32)
      #|   i32.const 2 local.set 0 loop
      #|     local.get 0 i32.const 1 i32.sub local.tee 0 br_if 0
      #|   end local.get 0))
    ),
  )
  let next = local_dse_impl(source, None, true).0
  validate_module(next)
  assert_true(
    next.codes[0].body.last()
    is Some(
      If(_, [.., LocalGet(1U), I32Const(5), _], [Block(_, [LocalGet(0U)])]),
    ),
  )
  assert_eq(next.codes[1], source.codes[1])
  for m in [source, next] {
    assert_true(
      run_wasm_bytes(encode_module(m), "run", [Int32(7)]) is [Int32(12)],
    )
    assert_true(run_wasm_bytes(encode_module(m), "loop", []) is [Int32(0)])
  }
}

///|
test "entry-zero slots are reusable only after their final read, including catches" {
  let source = w4_module(
    (
      #|(module
      #| (tag $e)
      #| (func (export "run") (result i32) (local i32 i32)
      #|   local.get 0 i32.const 42 local.set 1 local.get 1 i32.add)
      #| (func (export "catch") (result i32) (local i32 i32)
      #|   block $caught
      #|     try_table (catch $e $caught)
      #|       i32.const 9 local.set 1 local.get 1 drop throw $e
      #|     end
      #|   end local.get 0)
      #| (func (export "nonnull") (param i32) (result i32) (local (ref i31) (ref i31))
      #|   local.get 0 ref.i31 local.set 1 local.get 1 i31.get_s
      #|   i32.const 2 ref.i31 local.set 2 local.get 2 i31.get_s i32.add))
    ),
  )
  let next = coalesce_locals_impl(source, None, true).0
  validate_module(next)
  assert_eq(expand_local_types(next.codes[0].locals).length(), 1)
  assert_eq(expand_local_types(next.codes[1].locals).length(), 2)
  assert_eq(expand_local_types(next.codes[2].locals).length(), 1)
  for m in [source, next] {
    let wasm = encode_module(m)
    assert_true(run_wasm_bytes(wasm, "run", []) is [Int32(42)])
    assert_true(run_wasm_bytes(wasm, "catch", []) is [Int32(0)])
    assert_true(run_wasm_bytes(wasm, "nonnull", [Int32(3)]) is [Int32(5)])
  }
}

///|
test "array literals append private passive bytes and preserve packed truncation" {
  let source = w4_module(
    (
      #|(module
      #| (type $a (array (mut i16)))
      #| (data "old")
      #| (func (export "run") (param i32) (result i32) (local (ref $a))
      #|   data.drop 0
      #|   i32.const -2 i32.const 4 array.new $a local.tee 1
      #|   i32.const 1 i32.const 65537 array.set $a
      #|   local.get 1 i32.const 2 i32.const 4660 array.set $a
      #|   local.get 1 i32.const 3 i32.const -1 array.set $a
      #|   local.get 1 local.get 0 array.get_u $a))
    ),
  )
  let next = pass_gc_array_literals(source)
  validate_module(next)
  assert_true(encoded_module_size(next) < encoded_module_size(source))
  assert_eq(next.datas[0], source.datas[0])
  assert_eq(next.datas[1].data, b"\xfe\xff\x01\x00\x34\x12\xff\xff")
  assert_true(next.codes[0].body.contains(ArrayNewData(0U, 1U)))
  for m in [source, next] {
    for i, expected in [65534, 1, 4660, 65535] {
      assert_true(
        run_wasm_bytes(encode_module(m), "run", [Int32(i)]) is [Int32(x)] &&
        x == expected,
      )
    }
  }
}

///|
test "array literal conversion requires exact indices, constants and net savings" {
  let start =
    #|(module
    #| (type $a (array (mut i64)))
    #| (func (export "run") (param i64) (result i64) (local (ref $a))
    #|   i64.const -9223372036854775808 i32.const 4 array.new $a local.tee 1
    #|   i32.const 1 i64.const 123456789012345 array.set $a
    #|   local.get 1 i32.const 2 i64.const -234567890123456 array.set $a
    #|   local.get 1
  let end = " array.set $a local.get 1 i32.const 3 array.get $a))"
  let source = w4_module(
    start + "\n i32.const 3 i64.const -1234567890123456" + end,
  )
  let next = pass_gc_array_literals(source)
  validate_module(next)
  assert_true(next.has_data_count)
  assert_true(encoded_module_size(next) < encoded_module_size(source))
  for m in [source, next] {
    assert_true(
      run_wasm_bytes(encode_module(m), "run", [Int64(0L)])
      is [Int64(-1234567890123456L)],
    )
  }
  for
    variant in [
      "i32.const 4 i64.const 12345678901234", "i32.const 3 local.get 0", "i32.const 2 i64.const 0",
    ] {
    let m = w4_module(start + "\n" + variant + end)
    assert_true(physical_equal(m, pass_gc_array_literals(m)))
  }
  let small = w4_module(
    (
      #|(module (type $a (array (mut i64))) (func (local (ref $a))
      #| i64.const 0 i32.const 4 array.new $a local.tee 0
      #| i32.const 1 i64.const 1 array.set $a
      #| local.get 0 i32.const 2 i64.const 2 array.set $a
      #| local.get 0 i32.const 3 i64.const 3 array.set $a))
    ),
  )
  assert_true(physical_equal(small, pass_gc_array_literals(small)))
}

///|
test "outline prefilter charges captures once and counts wide repeated local operands" {
  let regions : Array[OutlineRegion] = []
  for x in [128U, 129U] {
    collect_outline_regions(
      Array::make(8, LocalGet(x)),
      Array::make(130, I32),
      regions,
    )
  }
  let pair : Array[OutlineLocation] = [
    { region: 0, start: 0, width: 8, },
    { region: 1, start: 0, width: 8, },
  ]
  assert_true(outline_can_save(regions, pair, 3))
  let distinct = Array::makei(8, i => LocalGet(i.reinterpret_as_uint()))
  let other : Array[OutlineRegion] = []
  for _ in 0..<2 {
    collect_outline_regions(distinct, Array::make(8, I32), other)
  }
  assert_false(outline_can_save(other, pair, 3))
}

///|
test "late inline budget reclaims large private bodies but preserves exported callees" {
  let m = w4_module(
    (
      #|(module
      #| (func $private (param i32) (result i32) local.get 0)
      #| (func (export "run") (param i32) (result i32) local.get 0 call $private))
    ),
  )
  let body : Array[Instr] = [LocalGet(0U)]
  for _ in 0..<810 {
    body.push(I32Const(1))
    body.push(NumOp(b'\x6a'))
  }
  let source = { ..m, codes: [{ ..m.codes[0], body, }, m.codes[1]], }
  validate_module(source)
  let next = pass_inline_gc_signatures(source, opt_config(), after_outline=true)
  validate_module(next)
  assert_eq(next.codes.length(), 1)
  assert_true(encoded_module_size(next) < encoded_module_size(source))
  for mod in [source, next] {
    assert_true(
      run_wasm_bytes(encode_module(mod), "run", [Int32(1)]) is [Int32(811)],
    )
  }
  let exported = {
    ..source,
    exports: source.exports + [{ ..source.exports[0], idx: 0U, name: "also", }],
  }
  validate_module(exported)
  assert_eq(
    pass_inline_gc_signatures(exported, opt_config(), after_outline=true),
    exported,
  )
}
