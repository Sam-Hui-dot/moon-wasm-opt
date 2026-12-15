///|
// Replay the real inputs from demo/verify_interp.py without its external
// oracles. Only the native test harness performs file I/O.
#cfg(target="native")
async test "W16 pinned MoonBit binaries replay on all three presets" {
  fn call(name : String, args : Array[Int32]) -> Json {
    {
      "func": @json.to_json(name),
      "args": @json.Json::array(
        args.map(i => @moon-wasm-opt.InterpValue::Int32(i).to_execution_json()),
      ),
    }
  }
  let calls = [0, 1, 10, 25].map(i => call("fib", [i]))
  for args in [[48, 18], [1071, 462], [-99, 36]] {
    calls.push(call("gcd", args))
  }
  for args in [[12345, 50], [-777, 100]] {
    calls.push(call("hash_mix", args))
  }
  for n in [0, 25, 100] {
    calls.push(call("sum_weighted", [n]))
  }
  for n in [0, 15, 60] {
    calls.push(call("gc_point_score", [n]))
  }
  for args in [[0, 7], [1, 13], [2, -5], [3, 12], [4, -9], [4, 19], [99, 42]] {
    calls.push(call("dispatch_score", args))
  }
  for
    x in [
      -5.0,
      -0.0,
      0.0,
      50.0,
      150.0,
      0x7FF8_0000_0000_0000UL.reinterpret_as_double(),
    ] {
    calls.push({
      "func": "float_clamp_flag",
      "args": [
        @moon-wasm-opt.InterpValue::Float64(x.reinterpret_as_uint64()).to_execution_json(),
      ],
    })
  }
  for f in ["dup_calc_a", "dup_calc_b"] {
    calls.push(call(f, [7, 13]))
    calls.push(call(f, [-42, 99]))
  }
  assert_eq(calls.length(), 32)
  let checksums = [0, 1, 42, -1337, 99999].map(i => {
    call("self_opt_checksum", [i])
  })
  for name in ["kernel-wasm", "kernel-wasmgc", "self-lib-wasmgc"] {
    let bytes = @fs.read_file("demo/fixtures/moonbit-\{name}.wasm").binary()
    let self_host = name == "self-lib-wasmgc"
    let actions = if self_host { checksums } else { calls }
    let report = @moon-wasm-opt.verify_equiv(bytes, actions)
    assert_true(report.ok)
    assert_eq(report.checks.map(c => c.preset), ["-O1", "-O2", "-Oz"])
    let expected : Array[UInt32] = if self_host {
      [14502, 14919, 14920, 15015, 15181]
    } else {
      [
        0, 1, 55, 75025, 6, 21, 9, 380143309, 1969829329, 0, 15925, 1004950, 0, 11805,
        164670, 15, 37, 4294967212, 1442, 0, 95, 49, 4294967295, 1, 1, 1, 2, 1, 1211,
        1223, 1211, 1223,
      ]
    }
    assert_eq(report.before.length(), expected.length())
    for i, value in expected {
      assert_true(
        report.before[i] ==
        {
          "ok": true,
          "results": [
            { "type": "i32", "value": @json.to_json(value.to_string()) },
          ],
        },
      )
    }
    for check in report.checks {
      assert_true(check.after_bytes < report.before_bytes)
      assert_true(check.after == report.before)
    }
  }
}
