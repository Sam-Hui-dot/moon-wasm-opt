///|
let answer_component : Bytes = b"\x00\x61\x73\x6d\x0d\x00\x01\x00\x01\x27\x00\x61\x73\x6d\x01\x00\x00\x00\x01\x05\x01\x60\x00\x01\x7f\x03\x02\x01\x00\x07\x0a\x01\x06\x61\x6e\x73\x77\x65\x72\x00\x00\x0a\x06\x01\x04\x00\x41\x2a\x0b\x02\x04\x01\x00\x00\x00\x06\x0c\x01\x00\x00\x01\x00\x06\x61\x6e\x73\x77\x65\x72\x07\x05\x01\x40\x00\x00\x79\x08\x06\x01\x00\x00\x00\x00\x00\x0b\x0c\x01\x00\x06\x61\x6e\x73\x77\x65\x72\x01\x00\x00"

///|
test "component decodes wasm-tools lift, core module and interface" {
  assert_true(@moon-wasm-opt.is_component_binary(answer_component))
  let report = @moon-wasm-opt.decode_component(answer_component)
  @moon-wasm-opt.validate_component(answer_component)
  assert_eq(report.total_bytes, answer_component.length())
  assert_eq(report.core_bytes, 39)
  assert_eq(report.core_module_count, 1)
  assert_eq(report.valid_core_modules, 1)
  assert_eq(report.core_modules[0].offset, 10)
  assert_eq(report.core_modules[0].report.defined_func_count, 1)
  assert_eq(report.exports[0].name, "answer")
  assert_eq(report.exports[0].signature, "func() -> u32")
  assert_true(report.dependencies.iter().any(edge => edge.operation == "lift"))
  assert_true(
    @moon-wasm-opt.render_component_wit_summary(report).contains(
      "export answer: func() -> u32;",
    ),
  )
}

///|
test "truncated component sections report names and absolute offsets" {
  let input = b"\x00\x61\x73\x6d\x0d\x00\x01\x00\x04\x0d\x00\x61\x73\x6d\x0d\x00\x01\x00\x07\x03\x01\x40\x00"
  let verdict = Ok(@moon-wasm-opt.decode_component(input)) catch {
    err => Err(err)
  }
  assert_true(verdict is Err(_))
  if verdict is Err(err) {
    assert_eq(err.section(), "type")
    assert_eq(err.offset(), 23)
    assert_true(err.message().contains("EOF"))
  }
}

///|
test "component value section checks literal encodings and exact payload lengths" {
  let valid = b"\x00\x61\x73\x6d\x0d\x00\x01\x00\x0c\x04\x01\x7f\x01\x01"
  let invalid = b"\x00\x61\x73\x6d\x0d\x00\x01\x00\x0c\x04\x01\x7f\x01\x02"
  let report = @moon-wasm-opt.inspect_component(valid)
  assert_eq(report.sections[0].kind, "value")
  let rejected = Ok(@moon-wasm-opt.decode_component(invalid)) catch {
    err => Err(err)
  }
  assert_true(rejected is Err(_))
  if rejected is Err(err) {
    assert_eq(err.section(), "value")
    assert_eq(err.offset(), 14)
  }
}

///|
test "every prefix of an embedded core section returns a result or a structured error" {
  for n in 0..<answer_component.length() {
    let prefix = Bytes::makei(n, i => answer_component[i])
    match
      (Ok(@moon-wasm-opt.decode_component(prefix)) catch { err => Err(err) }) {
      Ok(component) => assert_eq(component.total_bytes, n)
      Err(err) => assert_true(err.offset() >= 0 && err.offset() <= n)
    }
  }
}

///|
test "component start checks function and value indices" {
  let input = b"\x00\x61\x73\x6d\x0d\x00\x01\x00\x07\x05\x01\x40\x00\x01\x00\x0a\x06\x01\x00\x01\x66\x01\x00\x09\x03\x00\x00\x00"
  let report = @moon-wasm-opt.inspect_component(input)
  assert_true(
    report.dependencies.iter().any(d => d.operation == "start" && d.index == 0U),
  )
  @moon-wasm-opt.validate_component(input)
}
