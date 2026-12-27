///|
test "W23 CSE prices scalar and reference runs across LEB boundaries" {
  for
    vt in [
      I32,
      ShortRef(b'\x70'),
      Ref(Abstract(b'\x70')),
      RefNull(Concrete(63U)),
      Ref(Concrete(64U)),
      RefNull(Concrete(8192U)),
      Ref(Concrete(0xFFFFFFFFU)),
    ] {
    for count in [1U, 127U, 128U, 16383U] {
      let groups : Array[LocalGroup] = [{ count, val_type: vt, }]
      let merged : Array[LocalGroup] = [{ count: count + 1U, val_type: vt, }]
      assert_eq(
        cse_local_cost(groups, vt),
        local_decl_size(merged) - local_decl_size(groups),
      )
    }
    for n in [0, 126, 127, 128] {
      let groups : Array[LocalGroup] = Array::make(n, {
        count: 1U,
        val_type: F64,
      })
      let appended = groups + [{ count: 1U, val_type: vt, }]
      assert_eq(
        cse_local_cost(groups, vt),
        local_decl_size(appended) - local_decl_size(groups),
      )
    }
  }
}

///|
test "W23 CSE reuses a reference run for two immutable field reads" {
  let m = w4_module(
    (
      #|(module (type $s (struct (field (ref null $s))))
      #| (func (export "f") (param (ref $s)) (result i32) (local (ref null $s))
      #|  local.get 0 struct.get $s 0 ref.is_null
      #|  local.get 0 struct.get $s 0 ref.is_null i32.add))
    ),
  )
  let next = pass_cse_v2(m)
  validate_module(next)
  assert_eq(next.codes[0].locals[0].count, 2U)
  assert_true(next.codes[0].body.contains(LocalTee(2U)))
  assert_eq(func_body_len(m.codes[0]) - func_body_len(next.codes[0]), 2)
  assert_eq(m.codes[0].locals[0].count, 1U)
}

///|
test "W23 shared trap exits preserve nested branches and short circuit" {
  let m = w4_module(
    (
      #|(module
      #| (func (export "guard") (param i32) (result i32)
      #|  block
      #|   local.get 0 i32.eqz br_if 0
      #|   local.get 0 i32.const 1 i32.eq if unreachable end
      #|   local.get 0 i32.const 2 i32.eq if unreachable end
      #|  end
      #|  local.get 0 i32.const 3 i32.eq if unreachable end
      #|  i32.const 9)
      #| (func (param i32)
      #|  local.get 0 br_if 0
      #|  local.get 0 if unreachable end
      #|  local.get 0 if unreachable end
      #|  local.get 0 if unreachable end))
    ),
  )
  let next = pass_guard_exits(m)
  assert_true(next.codes[0].body is [Block(Empty, _), Unreachable])
  assert_eq(next.codes[1], m.codes[1])
  let bytes = encode_module(next)
  validate_bytes(bytes)
  for x in [0, 1, 2, 3, 4] {
    let value = Some(w21_run_i32(bytes, "guard", [Int32(x)])) catch {
      _ => None
    }
    assert_eq(value, if x == 0 || x == 4 { Some(9) } else { None })
  }
}

///|
test "W23 a field guard returns the same reference or continues with it" {
  let m = w4_module(
    (
      #|(module (type $s (struct (field i32)))
      #| (func $f (param (ref $s)) (result (ref $s)) (local (ref $s))
      #|  local.get 0 local.tee 1 struct.get $s 0 i32.const 4 i32.eq
      #|  if local.get 1 return end
      #|  local.get 1 struct.get $s 0 i32.const 2 i32.add struct.new $s)
      #| (func (export "run") (param i32) (result i32)
      #|  local.get 0 struct.new $s call $f struct.get $s 0))
    ),
  )
  let next = pass_guard_exits(m)
  assert_true(next.codes[0].body.contains(BrIf(0U)))
  let bytes = encode_module(next)
  validate_bytes(bytes)
  assert_eq(w21_run_i32(bytes, "run", [Int32(4)]), 4)
  assert_eq(w21_run_i32(bytes, "run", [Int32(7)]), 9)
}

///|
test "W23 component reuse matches standalone optimization across nested large cores" {
  let code = wat_to_wasm(
    "(module (func (export \"f\") (result i32) i32.const 6 i32.const 7 i32.mul))",
  )
  let large = code +
    w22_section(b'\x00', b"\x07payload" + Bytes::make(131072, b'\x07'))
  let gc = wat_to_wasm(
    "(module (type (struct (field i32))) (func (export \"g\") (result i32) i32.const 3 struct.new 0 struct.get 0 0 nop nop))",
  )
  fn wrap(a : Bytes, b : Bytes) -> Bytes {
    let child = w22_header + w22_section(b'\x01', b) + w22_section(b'\x01', a)
    w22_header + w22_section(b'\x01', a) + w22_section(b'\x04', child)
  }
  let input = wrap(large, gc)
  for level in [O2, Oz] {
    let config = opt_config(level~)
    let (a, _) = optimize_bytes(large, config~)
    let (b, _) = optimize_bytes(gc, config~)
    let (output, report) = optimize_component_bytes(input, config~)
    assert_eq(output, wrap(a, b))
    assert_eq(report.core_module_count, 3)
    assert_eq(report.wasmgc_count, 1)
    assert_eq(report.core_before_bytes, large.length() * 2 + gc.length())
    assert_eq(report.core_after_bytes, a.length() * 2 + b.length())
    validate_component(output)
  }
}

///|
test "W23 invalid nested cores keep original absolute offsets and diagnostics" {
  let bad = wat_to_wasm("(module (func (result i32)))")
  let input = w22_header +
    w22_section(b'\x04', w22_header + w22_section(b'\x01', bad))
  let core = decode_component(input).children[0].core_modules[0]
  let failure = Some(optimize_component_bytes(input)) catch {
    err => {
      assert_eq(err.section(), "core:module")
      assert_eq(err.offset(), core.offset)
      assert_eq(Some(err.message()), core.error)
      None
    }
  }
  assert_true(failure is None)
}
