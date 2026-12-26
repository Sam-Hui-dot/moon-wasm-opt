///|
let w22_header : Bytes = b"\x00asm\x0d\x00\x01\x00"

///|
fn w22_section(id : Byte, payload : Bytes) -> Bytes {
  let out = BinWriter::new()
  out.write_byte(id)
  out.write_u32(payload.length().reinterpret_as_uint())
  out.write_bytes(payload)
  out.to_bytes()
}

///|
test "W22 named resource, canon, instance, alias and start indices survive O1" {
  // wasm-tools parse: one resource, own and borrow handles, then
  // resource.new/drop/rep introduce core functions 0..2 before the alias.
  let types = b"\x07\x08\x03\x3f\x7f\x00\x69\x00\x68\x00"
  let canon = b"\x08\x07\x03\x02\x00\x03\x00\x04\x00"
  let instance = b"\x02\x04\x01\x00\x00\x00"
  let lift_type = b"\x07\x05\x01\x40\x00\x01\x00"
  let alias_sec = b"\x06\x09\x01\x00\x00\x01\x00\x03run"
  let lift_start = b"\x08\x06\x01\x00\x00\x03\x00\x03\x09\x03\x00\x00\x00"
  let names = w22_section(
    b'\x00', b"\x0ecomponent-name\x00\x06\x05probe\x01\x06\x00\x11\x01\x00\x01m\x01\x06\x00\x12\x01\x00\x01i\x01\x05\x01\x01\x00\x01f\x01\x05\x03\x01\x00\x01r",
  )
  let features = w22_section(
    b'\x00', b"\x0ftarget_features\x01+\x0bbulk-memory",
  )
  let core = wat_to_wasm("(module (func (export \"run\") nop nop nop))") +
    features
  let tail = instance + lift_type + alias_sec + lift_start + names
  let input = w22_header + types + canon + w22_section(b'\x01', core) + tail
  let (output, stats) = optimize_component_bytes(
    input,
    config=opt_config(level=O1),
  )
  assert_true(stats.saved_bytes > 0)
  assert_eq(output[output.length() - tail.length():].to_owned(), tail)
  let after = decode_component(output)
  assert_true(
    after.dependencies.any(d => d.operation == "lift" && d.index == 3U),
  )
  assert_true(
    after.dependencies.any(d => d.operation == "start" && d.index == 0U),
  )
  let entry = after.core_modules[0]
  let limit = entry.offset + entry.bytes
  assert_eq(output[limit - features.length():limit].to_owned(), features)
  validate_component(output)
}

///|
test "W22 reject non-resource targets and scoped resource definitions" {
  for opcode in [b'\x02', b'\x03', b'\x04'] {
    let input = w22_header +
      b"\x07\x02\x01\x79\x08\x03\x01" +
      Bytes::make(1, opcode) +
      b"\x00"
    let failure = Some(decode_component(input)) catch {
      err => {
        assert_eq(err.section(), "canon")
        None
      }
    }
    assert_true(failure is None)
  }
  let scoped = w22_header + b"\x07\x07\x01\x42\x01\x01\x3f\x7f\x00"
  let invalid = Some(decode_component(scoped)) catch { _ => None }
  assert_true(invalid is None)
}

///|
test "W22 opaque metadata blocks only its subtree in preservation mode" {
  let core = wat_to_wasm(
    "(module (func (export \"f\") (result i32) i32.const 6 i32.const 7 i32.mul))",
  )
  let section = w22_section(b'\x01', core)
  let child = w22_header + section + w22_section(b'\x00', b"\x06vendor")
  let input = w22_header +
    section +
    w22_section(b'\x04', child) +
    w22_section(b'\x00', b"\x0ecomponent-name\x00\x02\x01x")
  let (out, report) = optimize_component_bytes(
    input,
    config=opt_config(level=O1),
  )
  assert_eq(report.optimized_count, 1)
  assert_eq(report.skipped_count, 1)
  assert_eq(report.linear_count, 2)
  assert_eq(report.saved_bytes, report.core_modules[0].saved_bytes)
  assert_true(
    render_component_opt_text(report).contains(
      "skipped: opaque component custom section 'vendor'",
    ),
  )
  let nested = decode_component(out).children[0]
  assert_eq(
    out[nested.offset:nested.offset + nested.total_bytes].to_owned(),
    child,
  )
  let protected_core = w22_header +
    w22_section(b'\x01', core + b"\x00\x04\x03map")
  let (same, stats) = optimize_component_bytes(
    protected_core,
    config=opt_config(level=O1),
  )
  assert_eq(same, protected_core)
  assert_true(
    stats.core_modules[0].skip_reason is Some("opaque core custom section"),
  )
}

///|
test "W22 nested multi-module rewrite shrinks three-byte LEBs and relocates siblings" {
  let core = wat_to_wasm(
    "(module (type (struct)) (func (export \"f\") (result i32) i32.const 42))",
  )
  let large = core +
    w22_section(b'\x00', b"\x00" + Bytes::make(200000, b'\x00'))
  let child = w22_header + w22_section(b'\x01', large)
  let input = w22_header +
    w22_section(b'\x04', child) +
    w22_section(b'\x01', large)
  let (out, report) = optimize_component_bytes(input)
  let before = decode_component(input)
  let after = decode_component(out)
  assert_eq(report.wasmgc_count, 2)
  assert_eq(report.optimized_count, 2)
  assert_eq(report.core_before_bytes, before.core_bytes)
  assert_eq(report.core_after_bytes, after.core_bytes)
  assert_eq(report.core_modules[0].offset, before.core_modules[0].offset)
  assert_eq(report.saved_bytes, before.core_bytes - after.core_bytes + 6)
  assert_eq(
    before.core_modules[0].offset - after.core_modules[0].offset,
    report.children[0].saved_bytes + 4,
  )
  assert_eq(after.valid_core_modules, 2)
  validate_component(out)
}

///|
test "W22 ABI compares recursive references across module-local type renumbering" {
  let groups = Map([])
  let next : Ref[UInt32] = { val: 0U, }
  fn abi(
    prefix : String,
    field : String,
  ) -> (Array[Import], Array[Import]) raise {
    let entry = w4_module(
      "(module " +
      prefix +
      " (rec (type $node (struct (field (ref null $node)) (field " +
      field +
      ")))) (func (export \"keep\") (param (ref null $node))))",
    )
    component_core_abi(entry, groups, next)
  }
  let original = abi("(type (func))", "i32")
  assert_true(original == abi("", "i32"))
  assert_true(original != abi("", "i64"))
}
