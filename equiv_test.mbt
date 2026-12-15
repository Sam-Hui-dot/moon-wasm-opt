///|
test "equivalence checks every action on fresh instances, including traps and global state" {
  let bytes = @moon-wasm-opt.wat_to_wasm(
    (
      #|(module
      #|  (global $g (export "g") (mut i32) (i32.const 0))
      #|  (func (export "step") (param i32) (result i32 i64)
      #|    global.get $g i32.const 1 i32.add global.set $g
      #|    i32.const 12 local.get 0 i32.div_s i64.const -1))
    ),
  )
  let actions : Array[Json] = [
    { "func": "step", "args": [{ "type": "i32", "value": "0" }] },
    { "global": "g" },
    { "func": "step", "args": [{ "type": "i32", "value": "3" }] },
    { "global": "g" },
  ]
  let report = @moon-wasm-opt.verify_equiv(bytes, actions)
  assert_true(report.ok)
  assert_eq(report.checks.map(c => c.preset), ["-O1", "-O2", "-Oz"])
  assert_true(
    report.before[0] is Object(t) &&
    t.get("trap") is Some(String("integer-divide-by-zero")),
  )
  assert_true(
    report.before[2] ==
    {
      "ok": true,
      "results": [
        { "type": "i32", "value": "4" },
        { "type": "i64", "value": "18446744073709551615" },
      ],
    },
  )
  assert_true(
    report.before[3] ==
    { "ok": true, "results": [{ "type": "i32", "value": "2" }] },
  )
  for check in report.checks {
    assert_true(
      check.ok && check.mismatches.is_empty() && check.after == report.before,
    )
  }
}

///|
test "different bits, trap kinds and identical resource failures cannot pass" {
  let a = @moon-wasm-opt.wat_to_wasm(
    (
      #|(module
      #| (func (export "f") (result f32) f32.const -0)
      #| (func (export "bad") unreachable)
      #| (func (export "ok") (result i32) i32.const 1))
    ),
  )
  let b = @moon-wasm-opt.wat_to_wasm(
    (
      #|(module
      #| (func (export "f") (result f32) f32.const 0)
      #| (func (export "bad") i32.const 1 i32.const 0 i32.div_u drop)
      #| (func (export "ok") (result i32) i32.const 1))
    ),
  )
  let result = @moon-wasm-opt.compare_wasm_bytes(a, b, [
    { "func": "f" },
    { "func": "ok" },
    { "func": "bad" },
  ])
  assert_false(result.ok)
  assert_eq(result.checks[0].mismatches, [0, 2])
  let spin = @moon-wasm-opt.wat_to_wasm(
    (
      #|(module (func (export "spin") (loop br 0)) (func (export "ref") (param externref) (result externref) local.get 0))
    ),
  )
  let limited = @moon-wasm-opt.verify_equiv(
    spin,
    [
      { "func": "spin" },
      { "func": "missing" },
      { "func": "ref", "args": [{ "type": "externref", "value": "7" }] },
    ],
    levels=[O1],
    limits={ ..@moon-wasm-opt.InterpLimits::default(), fuel: 12UL, },
  )
  assert_false(limited.ok)
  assert_eq(limited.checks[0].mismatches, [0, 1, 2])
  assert_true(
    (Some(@moon-wasm-opt.verify_equiv(a, [])) catch { _ => None }) is None,
  )
  assert_true(
    (Some(@moon-wasm-opt.verify_equiv(a, [{ "func": "ok" }], levels=[])) catch {
      _ => None
    })
    is None,
  )
  let invalid = @moon-wasm-opt.wat_to_wasm("(module (func (result i32)))")
  assert_true(
    (Some(@moon-wasm-opt.verify_equiv(invalid, [{ "func": "ok" }])) catch {
      _ => None
    })
    is None,
  )
  assert_true(
    (Some(@moon-wasm-opt.compare_wasm_bytes(a, invalid, [{ "func": "ok" }])) catch {
      _ => None
    })
    is None,
  )
}
