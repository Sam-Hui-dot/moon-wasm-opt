///|
test "W24 retain destructor, allocator and post-return aliases through nested rewrites" {
  let core = wat_to_wasm(
    (
      #|(module
      #| (memory (export "mem") 1)
      #| (func (result i32) i32.const 9)
      #| (func (export "get") (param i32 i32) (result i32) i32.const 0)
      #| (func (export "post") (param i32) nop nop)
      #| (func (export "free") (param i32) nop)
      #| (func (export "alloc") (param i32 i32 i32 i32) (result i32) i32.const 32))
    ),
  )
  // wasm-tools parse: instantiate, alias free, define resource and
  // echo(string) -> string, alias get/mem/alloc/post and lift echo.
  let tail = b"\x02\x04\x01\x00\x00\x00\x06\x0a\x01\x00\x00\x01\x00\x04free" +
    b"\x07\x0c\x02\x3f\x7f\x01\x00\x40\x01\x01ss\x00s" +
    b"\x06\x24\x04\x00\x00\x01\x00\x03get\x00\x02\x01\x00\x03mem" +
    b"\x00\x00\x01\x00\x05alloc\x00\x00\x01\x00\x04post" +
    b"\x08\x0c\x01\x00\x00\x01\x03\x03\x00\x04\x02\x05\x03\x01" +
    b"\x0b\x0a\x01\x00\x04echo\x01\x00\x00"
  let child = w22_header + w22_section(b'\x01', core) + tail
  let input = w22_header + w22_section(b'\x04', child)
  for level in [O1, O2, Oz] {
    let (out, stats) = optimize_component_bytes(
      input,
      config=opt_config(level~),
    )
    validate_component(out)
    assert_eq(stats.optimized_count, 1)
    assert_eq(out[out.length() - tail.length():].to_owned(), tail)
    let node = decode_component(out).children[0]
    let refs = node.dependencies
    assert_true(
      refs.any(d => d.operation == "resource-destructor" && d.index == 0U),
    )
    assert_eq(
      refs.filter(d => d.operation == "canonical-option").map(d => d.index),
      [0U, 2U, 3U],
    )
    assert_eq(node.offset + node.total_bytes, out.length())
  }
}

///|
test "W24 reject a dangling destructor before attempting core rewrites" {
  let bad = w22_header + b"\x07\x05\x01\x3f\x7f\x01\x00"
  let result = Some(optimize_component_bytes(bad)) catch {
    err => {
      assert_eq(err.section(), "type")
      None
    }
  }
  assert_true(result is None)
}

///|
let w24_import_resource : Bytes = b"\x0a\x06\x01\x00\x01r\x03\x01"

///|
test "W24 reject resource.new and resource.rep on abstract imports" {
  let imported = w22_header + w24_import_resource
  let defined = w22_header + b"\x07\x04\x01\x3f\x7f\x00"
  for canon in [b"\x08\x03\x01\x02\x00", b"\x08\x03\x01\x04\x00"] {
    validate_component(defined + canon)
    let rejected = Some(decode_component(imported + canon)) catch {
      err => {
        assert_eq(err.section(), "canon")
        None
      }
    }
    assert_true(rejected is None)
  }
}

///|
test "W24 require i32 resource representation and allow imported resource.drop" {
  validate_component(w22_header + w24_import_resource + b"\x08\x03\x01\x03\x00")
  let rejected = Some(
    decode_component(w22_header + b"\x07\x04\x01\x3f\x7c\x00"),
  ) catch {
    err => {
      assert_eq(err.section(), "type")
      None
    }
  }
  assert_true(rejected is None)
}
