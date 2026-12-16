///|
test "W18 integer powers include the high bit and both multiply orders" {
  let x : Instr = LocalGet(0U)
  for k in 1..<64 {
    let pow = I64Const((1UL << k).reinterpret_as_int64())
    let shift = I64Const(k.to_int64())
    let mask = I64Const(((1UL << k) - 1UL).reinterpret_as_int64())
    assert_eq(peephole_seq([x, pow, NumOp(b'\x7e')]), [x, shift, NumOp(b'\x86')])
    assert_eq(peephole_seq([pow, x, NumOp(b'\x7e')]), [x, shift, NumOp(b'\x86')])
    assert_eq(peephole_seq([x, pow, NumOp(b'\x80')]), [x, shift, NumOp(b'\x88')])
    assert_eq(peephole_seq([x, pow, NumOp(b'\x82')]), [x, mask, NumOp(b'\x83')])
    if k < 32 {
      let c = I32Const((1U << k).reinterpret_as_int())
      let m = I32Const(((1U << k) - 1U).reinterpret_as_int())
      assert_eq(peephole_seq([x, c, NumOp(b'\x6c')]), [
        x,
        I32Const(k),
        NumOp(b'\x74'),
      ])
      assert_eq(peephole_seq([c, x, NumOp(b'\x6c')]), [
        x,
        I32Const(k),
        NumOp(b'\x74'),
      ])
      assert_eq(peephole_seq([x, c, NumOp(b'\x6e')]), [
        x,
        I32Const(k),
        NumOp(b'\x76'),
      ])
      assert_eq(peephole_seq([x, c, NumOp(b'\x70')]), [x, m, NumOp(b'\x71')])
    }
  }
}

///|
test "W18 zero, one, signed operators, non-powers, effects and traps" {
  let x : Instr = LocalGet(0U)
  for
    (zero, one, three, eight, mul, div, rem, signed_div, signed_rem, mask) in [
      (
        I32Const(0),
        I32Const(1),
        I32Const(3),
        I32Const(8),
        b'\x6c',
        b'\x6e',
        b'\x70',
        b'\x6d',
        b'\x6f',
        b'\x71',
      ),
      (
        I64Const(0L),
        I64Const(1L),
        I64Const(3L),
        I64Const(8L),
        b'\x7e',
        b'\x80',
        b'\x82',
        b'\x7f',
        b'\x81',
        b'\x83',
      ),
    ] {
    assert_eq(peephole_seq([x, one, NumOp(mul)]), [x])
    assert_eq(peephole_seq([one, x, NumOp(mul)]), [x])
    assert_eq(peephole_seq([x, one, NumOp(div)]), [x])
    assert_eq(peephole_seq([x, one, NumOp(rem)]), [x, zero, NumOp(mask)])
    assert_eq(peephole_seq([x, zero, NumOp(mul)]), [zero])
    assert_eq(peephole_seq([zero, x, NumOp(mul)]), [zero])
    assert_eq(peephole_seq([x, x, NumOp(mask), zero, NumOp(mul)]), [zero])
    for code in [div, rem, signed_div, signed_rem] {
      let trap = [x, zero, NumOp(code)]
      assert_eq(peephole_seq(trap), trap)
      let nested = trap + [zero, NumOp(mul)]
      assert_eq(peephole_seq(nested), nested)
    }
    for code in [signed_div, signed_rem] {
      let signed = [x, eight, NumOp(code)]
      assert_eq(peephole_seq(signed), signed)
    }
    for code in [mul, div, rem] {
      let ordinary = [x, three, NumOp(code)]
      assert_eq(peephole_seq(ordinary), ordinary)
    }
    for
      body in [
        [Call(0U), zero, NumOp(mul)],
        [zero, Call(0U), NumOp(mul)],
        [x, LocalTee(1U), zero, NumOp(mul)],
      ] {
      assert_eq(peephole_seq(body), body)
    }
  }
  let source = w4_module(
    (
      #|(module (func (result i32) i32.const 7)
      #| (func (result i32) i32.const 4 call 0 i32.mul)
      #| (func (result i32) i32.const 0 call 0 i32.mul))
    ),
  )
  let next = pass_peephole(source)
  assert_eq(next.codes[1].body, [Call(0U), I32Const(2), NumOp(b'\x74')])
  assert_eq(next.codes[2], source.codes[2])
}

///|
test "W18 default arrays require the exact storage zero and a defaultable element" {
  for
    (storage, init) in [
      ("i8", "i32.const 0"),
      ("i16", "i32.const 0"),
      ("i32", "i32.const 0"),
      ("i64", "i64.const 0"),
      ("f32", "f32.const 0"),
      ("f64", "f64.const 0"),
      ("(ref null any)", "ref.null none"),
      ("externref", "ref.null extern"),
    ] {
    let m = w4_module(
      "(module (type (array (mut " +
      storage +
      "))) (func (param i32) (result (ref 0)) " +
      init +
      " local.get 0 array.new 0))",
    )
    let next = pass_wasmgc_opt(m)
    validate_module(next)
    assert_eq(next.codes[0].body, [LocalGet(0U), ArrayNewDefault(0U)])
  }
  for
    (storage, init) in [
      ("f32", "f32.const -0"),
      ("f64", "f64.const -0"),
      ("i8", "i32.const 1"),
      ("i64", "i64.const -1"),
      ("(ref i31)", "i32.const 0 ref.i31"),
    ] {
    let m = w4_module(
      "(module (type (array " +
      storage +
      ")) (func (result (ref 0)) " +
      init +
      " i32.const 1 array.new 0))",
    )
    assert_eq(pass_wasmgc_opt(m).codes, m.codes)
  }
}

///|
test "W18 length evaluation preserves tee and division traps across all presets" {
  let m = w4_module(
    (
      #|(module (type (array (mut i16)))
      #| (func (export "run") (param i32) (result i32)
      #| i32.const 0 i32.const 16 local.get 0 i32.div_u local.tee 0
      #| i32.const 2 i32.mul array.new 0 array.len local.get 0 i32.add))
    ),
  )
  for level in [O1, O2, Oz] {
    let (bytes, _) = optimize_bytes(encode_module(m), config=opt_config(level~))
    let body = decode_module(bytes).codes[0].body
    assert_true(body.contains(ArrayNewDefault(0U)))
    assert_true(body.contains(NumOp(b'\x74')))
    assert_true(run_wasm_bytes(bytes, "run", [Int32(4)]) is [Int32(12)])
    let trap = Some(run_wasm_bytes(bytes, "run", [Int32(0)])) catch {
      _ => None
    }
    assert_true(trap is None)
  }
}

///|
test "W18 only private loop sites get the larger multi-use budget" {
  let m = w4_module(
    (
      #|(module (func $add (param i32) (result i32)
      #| local.get 0 i32.const 1 i32.add i32.const 2 i32.add
      #| i32.const 3 i32.add i32.const 4 i32.add i32.const 5 i32.add
      #| i32.const 6 i32.add i32.const 7 i32.add i32.const 8 i32.add)
      #| (func (export "run") (param i32) (result i32)
      #| local.get 0 call $add
      #| loop (result i32) local.get 0 call $add end i32.add))
    ),
  )
  assert_eq(pass_inline(m, max_multi_instrs=14).codes, m.codes)
  let next = pass_inline(m, prefer_speed=true, max_multi_instrs=14)
  validate_module(next)
  assert_true(
    next.codes[1].body is [_, Call(0U), Loop(_, inner), _] &&
    !inner.contains(Call(0U)),
  )
  assert_true(
    run_wasm_bytes(encode_module(next), "run", [Int32(2)]) is [Int32(76)],
  )
  let public_helper = {
    ..m,
    exports: m.exports + [{ ..m.exports[0], idx: 0U, name: "add", }],
  }
  assert_eq(pass_inline(public_helper, prefer_speed=true).codes, m.codes)
  let calls : Array[Instr] = []
  for _ in 0..<16 {
    calls.push(LocalGet(0U))
    calls.push(Call(0U))
    calls.push(Drop)
  }
  let caller = { ..m.codes[1], body: [Loop(Empty, calls), I32Const(0)], }
  let many = { ..m, codes: [m.codes[0], caller], }
  let limited = pass_inline(many, prefer_speed=true)
  validate_module(limited)
  let growth = func_body_len(limited.codes[1]) - func_body_len(caller)
  assert_true(growth > 0 && growth <= 96)
}

///|
test "W18 private loop helper resets default locals at every invocation" {
  let m = w4_module(
    (
      #|(module (func $f (param i32) (result i32) (local i32)
      #| local.get 0 if i32.const 9 local.set 1 end local.get 1)
      #| (func (export "run") (result i32) (local i32 i32)
      #| i32.const 1 local.set 0
      #| loop local.get 0 call $f local.set 1
      #| local.get 0 i32.const 0 local.set 0 br_if 0 end
      #| local.get 1 i32.const 1 call $f i32.add))
    ),
  )
  let next = pass_inline(m, prefer_speed=true)
  validate_module(next)
  assert_true(
    next.codes[1].body is [_, _, Loop(_, inner), ..] &&
    !inner.contains(Call(0U)),
  )
  for mod in [m, next] {
    assert_true(run_wasm_bytes(encode_module(mod), "run", []) is [Int32(9)])
  }
}

///|
test "W18 scalar fields share loop aliases and preserve branch writes and tee order" {
  let m = w4_module(
    (
      #|(module (type $box (struct (field (mut i32) (mut (ref null i31)))))
      #| (func (export "run") (param i32) (result i32)
      #| (local (ref null $box) (ref null $box) i32)
      #| i32.const 4 ref.null i31 struct.new $box local.tee 1 struct.get $box 0 drop
      #| loop
      #|  local.get 1 i32.const 2 local.set 3 local.tee 2 struct.get $box 0 drop
      #|  local.get 0 if
      #|    local.get 2 ref.as_non_null local.get 1 struct.get $box 0 local.get 3 i32.add struct.set $box 0
      #|    local.get 1 i32.const 7 ref.i31 struct.set $box 1
      #|    local.get 0 i32.const 1 i32.sub local.set 0 br 1
      #|  end
      #| end
      #| local.get 1 struct.get $box 0 local.get 1 struct.get $box 1 ref.is_null i32.add))
    ),
  )
  let next = pass_local_struct_sra(m)
  validate_module(next)
  assert_false(next.flat_types().iter().any(t => t.comp is Struct(_)))
  for mod in [m, next] {
    let bytes = encode_module(mod)
    assert_true(run_wasm_bytes(bytes, "run", [Int32(0)]) is [Int32(5)])
    assert_true(run_wasm_bytes(bytes, "run", [Int32(3)]) is [Int32(10)])
  }
}

///|
test "W18 exceptions observe only completed field writes" {
  let m = w4_module(
    (
      #|(module (type $box (struct (field (mut i32)))) (tag $e)
      #| (func $fail (result i32) throw $e)
      #| (func (export "run") (result i32) (local (ref null $box))
      #| i32.const 1 struct.new $box local.set 0
      #| block $caught try_table (catch $e $caught)
      #|   local.get 0 i32.const 42 struct.set $box 0
      #|   local.get 0 call $fail struct.set $box 0
      #| end end local.get 0 struct.get $box 0))
    ),
  )
  let next = pass_local_struct_sra(m)
  validate_module(next)
  assert_false(next.flat_types().iter().any(t => t.comp is Struct(_)))
  for mod in [m, next] {
    assert_true(run_wasm_bytes(encode_module(mod), "run", []) is [Int32(42)])
  }
}

///|
test "W18 mutable SRA rejects escaping receivers, nullable joins and exceptional bypasses" {
  let common =
    #|(module (type $box (struct (field (mut i32)))) (tag $e)
    #| (func $sink (param (ref null $box)))
    #| (func (export "run") (param i32) (result i32) (local (ref null $box) (ref null $box))
  for
    path in [
      "i32.const 1 struct.new $box local.tee 1 call $sink", "i32.const 1 struct.new $box local.set 1 local.get 1 local.tee 2 call $sink",
      "i32.const 1 struct.new $box local.set 1 ref.null $box local.set 1", "local.get 0 if i32.const 1 struct.new $box local.set 1 end",
      "block $caught try_table (catch $e $caught) local.get 0 if throw $e end i32.const 1 struct.new $box local.set 1 end end",
    ] {
    let m = w4_module(common + "\n" + path + " local.get 1 struct.get $box 0))")
    assert_true(physical_equal(m, pass_local_struct_sra(m)))
  }
}
