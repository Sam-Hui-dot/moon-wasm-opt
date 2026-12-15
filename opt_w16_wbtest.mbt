///|
test "W16 O1 is single round, retains names, removes dead helpers and packs locals" {
  let m = w4_module(
    (
      #|(module
      #| (func (export "run") (param i32) (result i32) (local i32 i64)
      #|   local.get 0 i32.const 1 i32.add local.set 1
      #|   local.get 0 i32.const 2 i32.mul local.get 1 i32.sub)
      #| (func unreachable))
    ),
  )
  m.func_names[0U] = "run"
  let src = encode_module({
    ..m,
    custom_sections: rebuild_name_custom_section(m),
  })
  let config = opt_config(level=O1)
  assert_true(config.keep_names && !config.strip_custom)
  assert_false(config.converge || config.enable_outline)
  let (bytes, report) = optimize_bytes(src, config~)
  assert_eq(report.rounds, 1)
  assert_true(
    report.passes.all(p => p.round == 1 && !p.name.contains("outline")),
  )
  assert_eq(report.after_funcs, 1)
  assert_eq(report.after_bytes, bytes.length())
  assert_true(bytes.length() < src.length())
  let next = decode_module(bytes)
  assert_eq(next.func_names.get(0U), Some("run"))
  assert_true(next.codes[0].locals.is_empty())
  assert_true(run_wasm_bytes(bytes, "run", [Int32(9)]) is [Int32(8)])
}

///|
test "W16 packing preserves moved and stationary names and skips opaque metadata" {
  let base = w4_module("(module (func))")
  let m : WasmModule = {
    ..base,
    codes: Array::makei(129, i => {
      if i == 0 {
        { locals: [], body: [Call(128U), Call(128U)], }
      } else {
        base.codes[0]
      }
    }),
    func_types: Array::make(129, 0U),
  }
  m.func_names[0U] = "stationary"
  m.func_names[128U] = "hot"
  let named = { ..m, custom_sections: rebuild_name_custom_section(m), }
  let packed = pack_func_indices(named, true)
  validate_module(packed)
  let decoded = decode_module(encode_module(packed))
  assert_eq(decoded.func_names.get(0U), Some("stationary"))
  assert_true(
    decoded.codes[0].body is [Call(a), Call(b)] &&
    a == b &&
    a < 128U &&
    decoded.func_names.get(a) == Some("hot"),
  )
  let unknown = {
    ..named,
    custom_sections: [
      { name: "reloc.CODE", payload: b"", after_section: b'\x0A', },
    ],
  }
  assert_true(physical_equal(pack_func_indices(unknown, true), unknown))
}

///|
test "W16 forwarding keeps trap order and never consumes values below moved arguments" {
  let m = w4_module(
    (
      #|(module (memory 1)
      #| (func (export "trap") (result i32) (local i32)
      #|   i32.const -1 i32.load local.set 0
      #|   i32.const 3 i32.const 0 i32.div_s local.get 0 i32.sub)
      #| (func (export "partial") (param i32) (result i32) (local i32)
      #|   i32.const 9 local.get 0 local.set 1
      #|   i32.const 2 i32.mul local.get 1 i32.sub))
    ),
  )
  assert_eq(pass_forward_operands(m, structured=true, arithmetic=true), m)
  let report = verify_equiv(encode_module(m), [
    { "func": "trap" },
    { "func": "partial", "args": [{ "type": "i32", "value": "7" }] },
  ])
  assert_true(report.ok)
  assert_true(
    report.before[0] is Object(f) &&
    f.get("trap") is Some(String("memory-out-of-bounds")),
  )
}

///|
test "W16 body sizing matches the encoder at LEB boundaries and nested control" {
  for n in [0U, 63U, 64U, 127U, 128U, 16383U, 16384U, 0xFFFF_FFFFU] {
    let body : Array[Instr] = [
      LocalGet(n),
      LocalTee(n),
      Call(n),
      I32Const(n.reinterpret_as_int()),
      Drop,
      I32Const(-65),
      I32Const(-64),
      NumOp(b'\x6A'),
    ]
    let fb : FuncBody = {
      locals: [{ count: n, val_type: I32, }],
      body: [
        Block(TypeIdx(n), [
          Loop(Empty, [If(Val(I32), body, body), If(Empty, body, [])]),
        ]),
      ],
    }
    assert_eq(func_body_len(fb), encode_func_body(fb).length())
  }
}
