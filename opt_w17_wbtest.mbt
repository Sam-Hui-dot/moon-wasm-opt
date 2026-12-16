///|
test "W17 O1 leaves opaque type indices alone, stripping permits packing" {
  let wat = StringBuilder()
  wat.write_string("(module (rec ")
  for _ in 0..<64 {
    wat.write_string("(type (struct)) ")
  }
  wat.write_string(") (type (array i32)) ")
  wat.write_string("(global (export \"a\") (ref null 0) ref.null 0) ")
  for i in 0..<4 {
    wat.write_string("(global (export \"b\{i}\") (ref null 64) ref.null 64) ")
  }
  wat.write_string(")")
  let m = w4_module(wat.to_string())
  let src = encode_module({
    ..m,
    custom_sections: [
      { name: "opaque.types", payload: b"\x40", after_section: b'\x0a', },
    ],
  })
  let (bytes, report) = optimize_bytes(src, config=opt_config(level=O1))
  let next = decode_module(bytes)
  assert_true(report.is_wasmgc)
  assert_eq(next.type_groups, m.type_groups)
  assert_eq(next.globals, m.globals)
  assert_eq(next.custom_sections[0].payload, b"\x40")
  let (plain, _) = optimize_bytes(encode_module(m), config=opt_config(level=O1))
  assert_true(decode_module(plain).flat_types()[0].comp is Array(_))
  let (stripped, _) = optimize_bytes(src, config=opt_config(level=Oz))
  let packed = decode_module(stripped)
  validate_module(packed)
  assert_true(packed.custom_sections.is_empty())
  assert_true(packed.flat_types()[0].comp is Array(_))
}

///|
test "W17 presets preserve unused imports for link-time checks unless opted in" {
  let m = w4_module(
    (
      #|(module
      #| (import "host" "missing" (func))
      #| (import "host" "used" (func))
      #| (func (export "run") call 1))
    ),
  )
  m.func_names[0U] = "missing"
  m.func_names[1U] = "used"
  m.func_names[2U] = "run"
  let src = encode_module({
    ..m,
    custom_sections: rebuild_name_custom_section(m),
  })
  for level in [O1, O2, Os, Oz] {
    let (kept, _) = optimize_bytes(src, config=opt_config(level~))
    assert_eq(decode_module(kept).imports, m.imports)
    let config = opt_config(level~, keep_names=true, prune_unused_imports=true)
    let (pruned, _) = optimize_bytes(src, config~)
    let next = decode_module(pruned)
    validate_module(next)
    assert_eq(next.imports, [m.imports[1]])
    assert_eq(next.exports[0].idx, 1U)
    assert_eq(next.codes[0].body, [Call(0U)])
    assert_eq(next.func_names.get(0U), Some("used"))
    assert_eq(next.func_names.get(1U), Some("run"))
    assert_eq(next.func_names.get(2U), None)
  }
  let config = {
    ..opt_config(prune_unused_imports=true),
    enable_module_dce: false,
  }
  let (kept, _) = optimize_bytes(src, config~)
  assert_eq(decode_module(kept).imports, m.imports)
}

///|
test "W17 import prefixes remap active segments, definitions, EH, names and start" {
  let m = w4_module(
    (
      #|(module
      #| (import "h" "dead-f" (func))
      #| (import "h" "dead-tab" (table 1 funcref))
      #| (import "h" "dead-g" (global i32))
      #| (import "h" "dead-mem" (memory 1))
      #| (import "h" "dead-tag" (tag))
      #| (import "h" "used" (func))
      #| (import "h" "offset" (global i32))
      #| (import "h" "caught" (tag))
      #| (table 1 funcref) (memory 1)
      #| (global (export "g") i32 global.get 1)
      #| (elem (table 1) (global.get 1) func 1 2)
      #| (data (memory 1) (global.get 1) "a")
      #| (func (export "run")
      #|   block try_table (catch 1 0) throw 1 end end
      #|   call 1 memory.size 1 drop table.size 1 drop)
      #| (start 2))
    ),
  )
  m.func_names[0U] = "gone"
  m.func_names[1U] = "host"
  m.func_names[2U] = "run"
  let named = { ..m, custom_sections: rebuild_name_custom_section(m), }
  let next = decode_module(encode_module(pass_unused_imports(named)))
  validate_module(next)
  assert_eq(next.imports.map(i => i.field_name), ["used", "offset", "caught"])
  assert_eq(next.func_names.get(0U), Some("host"))
  assert_eq(next.func_names.get(1U), Some("run"))
  assert_eq(next.start_func, Some(1U))
  assert_eq(next.elements[0].func_indices, [0U, 1U])
  assert_eq(next.elements[0].table_idx, 0U)
  assert_eq(next.datas[0].mem_idx, 0U)
  assert_eq(next.datas[0].offset, Some([GlobalGet(0U)]))
  assert_eq(next.globals[0].init, [GlobalGet(0U)])
  assert_true(
    next.codes[0].body
    is [
      Block(_, [TryTable(_, [Catch(0U, 0U)], [Throw(0U)])]),
      Call(0U),
      MemorySize(0U),
      Drop,
      TableSize(0U),
      Drop,
    ],
  )
  assert_true(physical_equal(pass_unused_imports(next), next))
  let unknown = {
    ..m,
    custom_sections: [
      { name: "reloc.CODE", payload: b"", after_section: b'\x0a', },
    ],
  }
  assert_true(physical_equal(pass_unused_imports(unknown), unknown))
  let (kept, _) = optimize_bytes(
    encode_module(unknown),
    config=opt_config(level=O1, prune_unused_imports=true),
  )
  assert_eq(decode_module(kept).imports, m.imports)
  let (stripped, _) = optimize_bytes(
    encode_module(unknown),
    config=opt_config(level=O2, prune_unused_imports=true),
  )
  validate_bytes(stripped)
  assert_eq(decode_module(stripped).imports.length(), 3)
}

///|
test "W17 exports and implicit zero active segments keep imports alive" {
  let m = w4_module(
    (
      #|(module
      #| (import "h" "f" (func))
      #| (import "h" "t" (table 1 funcref))
      #| (import "h" "m" (memory 1))
      #| (import "h" "g" (global i32))
      #| (import "h" "e" (tag))
      #| (elem (i32.const 0) func 0)
      #| (data (i32.const 0) "a")
      #| (export "g" (global 0)) (export "e" (tag 0)))
    ),
  )
  assert_true(physical_equal(pass_unused_imports(m), m))
}

///|
test "W17 integer pool preserves signed values and wide coalescing keeps live inputs" {
  let wat = StringBuilder()
  wat.write_string(
    "(module (func (export \"run\") (param i32) (result i32 i64) (local ",
  )
  for _ in 0..<520 {
    wat.write_string("i32 ")
  }
  wat.write_string(") local.get 0 local.set 520 local.get 520 ")
  for _ in 0..<10 {
    wat.write_string("i32.const -1073741824 i32.add ")
  }
  wat.write_string("i64.const 0 ")
  for _ in 0..<10 {
    wat.write_string("i64.const -1073741824 i64.add ")
  }
  wat.write_string("))")
  let m = w4_module(wat.to_string())
  let compact = pass_wide_locals(m, 512U)
  assert_true(func_body_len(compact.codes[0]) < func_body_len(m.codes[0]))
  let pooled = pass_pool_integers(m)
  assert_eq(pooled.globals.length(), 2)
  assert_true(encoded_module_size(pooled) < encoded_module_size(m))
  for x in [m, compact, pooled] {
    assert_true(
      run_wasm_bytes(encode_module(x), "run", [Int32(1)])
      is [Int32(-2147483647), Int64(-10737418240L)],
    )
  }
  assert_true(
    verify_equiv(encode_module(m), [
      { "func": "run", "args": [{ "type": "i32", "value": "1" }] },
    ]).ok,
  )
}

///|
test "W17 passive segments do not pin imported zero and names follow shifted memory" {
  let base = w4_module(
    (
      #|(module
      #| (import "h" "unused" (memory 1))
      #| (import "h" "other" (table 1 funcref))
      #| (memory 1) (table 1 funcref)
      #| (elem func) (data "x")
      #| (func (export "run")))
    ),
  )
  let arg : MemArg = { align: 0U, mem_idx: 1U, offset: 0UL, }
  let body : Array[Instr] = [
    I32Const(0),
    I32Const(0),
    I32Const(1),
    MemoryInit(0U, 1U),
    I32Const(0),
    I32Const(0),
    I32Const(0),
    TableInit(0U, 1U),
    I32Const(0),
    MemOp(b'\x28', arg),
    Drop,
    I32Const(0),
    SimdMemOp(0U, arg),
    Drop,
    I32Const(0),
    SimdV128Const(b"0123456789abcdef"),
    SimdMemLaneOp(84U, arg, b'\x00'),
    Drop,
  ]
  let source = {
    ..base,
    has_data_count: true,
    codes: [{ locals: [], body, }],
    custom_sections: [
      {
        name: "name",
        payload: b"\x06\x07\x02\x00\x01a\x01\x01b",
        after_section: b'\x0b',
      },
    ],
  }
  validate_module(source)
  let next = pass_unused_imports(source)
  validate_bytes(encode_module(next))
  assert_true(next.imports.is_empty())
  assert_eq(next.custom_sections[0].payload, b"\x06\x04\x01\x00\x01b")
  let zero = { ..arg, mem_idx: 0U, }
  assert_eq(next.codes[0].body[3], MemoryInit(0U, 0U))
  assert_eq(next.codes[0].body[7], TableInit(0U, 0U))
  assert_eq(next.codes[0].body[9], MemOp(b'\x28', zero))
  assert_eq(next.codes[0].body[12], SimdMemOp(0U, zero))
  assert_eq(next.codes[0].body[16], SimdMemLaneOp(84U, zero, b'\x00'))
}
