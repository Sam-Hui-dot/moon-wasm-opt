///|
test "W26 strip producers and component names without touching opaque or legal sections" {
  let h = b"\x00asm\x0d\x00\x01\x00"
  let producer = b"\x00\x0b\x09producers\x00"
  let name = b"\x00\x13\x0ecomponent-name\x00\x02\x01x"
  let keep = b"\x00\x07\x06vendor\x00\x08\x07license"
  let input = h + producer + keep + name + producer
  for level in [@moon-wasm-opt.O2, @moon-wasm-opt.Oz] {
    let (output, report) = @moon-wasm-opt.optimize_component_bytes(
      input,
      config=@moon-wasm-opt.opt_config(level~),
    )
    assert_eq(output, h + keep)
    assert_eq(report.saved_bytes, 2 * producer.length() + name.length())
    assert_eq(report.optimized_count, 0)
    @moon-wasm-opt.validate_component(output)
  }
  for
    config in [
      @moon-wasm-opt.opt_config(level=O1),
      @moon-wasm-opt.opt_config(level=O2, strip_custom=false),
      @moon-wasm-opt.opt_config(level=Oz, strip_custom=false),
    ] {
    let (same, _) = @moon-wasm-opt.optimize_component_bytes(input, config~)
    assert_eq(same, input)
  }
  let (named, _) = @moon-wasm-opt.optimize_component_bytes(
    input,
    config=@moon-wasm-opt.opt_config(keep_names=true),
  )
  assert_eq(named, h + keep + name)
}

///|
test "W26 nested metadata reduction crosses a length boundary and preserves sibling bytes" {
  let h = b"\x00asm\x0d\x00\x01\x00"
  let producer = b"\x00\x0b\x09producers\x00"
  let padding = b"\x00\x6b\x00" + Bytes::make(106, b'\x00')
  let child = h + padding
  let sibling = b"\x04\x88\x00" + h
  let input = h + b"\x04\x82\x01" + child + producer + sibling
  let (out, report) = @moon-wasm-opt.optimize_component_bytes(input)
  assert_eq(out, h + b"\x04\x75" + child + sibling)
  assert_eq(report.children[0].saved_bytes, 13)
  assert_eq(report.saved_bytes, 14)
  assert_eq(report.children[1].offset, 144)
  @moon-wasm-opt.validate_component(out)
}
