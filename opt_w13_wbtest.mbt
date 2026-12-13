///|
test "W13 abstract boundary references respect disjoint heap hierarchies" {
  let source = w4_module(
    (
      #|(module
      #|  (type $f (func (param i32)))
      #|  (type $s (struct (field i64)))
      #|  (type $a (array i32))
      #|  (import "host" "ref" (global externref)))
    ),
  )
  for
    (kind, func, obj, arr) in [
      (b'\x70', true, false, false),
      (b'\x6f', false, false, false),
      (b'\x6e', false, true, true),
      (b'\x6d', false, true, true),
      (b'\x6b', false, true, false),
      (b'\x6a', false, false, true),
    ] {
    for val in [ShortRef(kind), RefNull(Abstract(kind)), Ref(Abstract(kind))] {
      let imp = source.imports[0]
      guard imp.desc is Global(gt) else { fail("expected global") }
      let m = {
        ..source,
        imports: [{ ..imp, desc: Global({ ..gt, val_type: val, }), }],
      }
      let escaped = collect_escaped_types(m, m.flat_types())
      assert_eq(escaped.contains(0U), func)
      assert_eq(escaped.contains(1U), obj)
      assert_eq(escaped.contains(2U), arr)
    }
  }
}

///|
test "W13 opaque strings and an exported function table leave a struct private" {
  let m = w4_module(
    (
      #|(module
      #|  (type $s (sub (struct (field i64))))
      #|  (import "host" "str" (func (param externref) (result externref)))
      #|  (table (export "t") 1 funcref)
      #|  (func (export "run") i64.const 1 struct.new $s drop))
    ),
  )
  assert_false(collect_escaped_types(m, m.flat_types()).contains(0U))
  let next = pass_private_types(m)
  assert_true(next.flat_types()[0].is_final)
  validate_bytes(encode_module(next))
}

///|
test "W13 externalizing a GC object in a nested block pins the internal hierarchy" {
  let m = w4_module(
    (
      #|(module
      #|  (type $s (sub (struct (field i32))))
      #|  (type $a (array i64))
      #|  (type $private (func (param i32)))
      #|  (func (export "get") (result externref)
      #|    (block (result externref) i32.const 7 struct.new $s extern.convert_any)))
    ),
  )
  let escaped = collect_escaped_types(m, m.flat_types())
  assert_true(escaped.contains(0U))
  assert_true(escaped.contains(1U))
  assert_false(escaped.contains(2U))
  assert_eq(pass_private_types(m).type_groups[0], m.type_groups[0])
}

///|
test "W13 any.convert_extern in a constant expression counts too" {
  let m = w4_module(
    (
      #|(module
      #|  (type $s (struct (field i64)))
      #|  (import "host" "obj" (global externref))
      #|  (global anyref global.get 0 any.convert_extern))
    ),
  )
  assert_true(collect_escaped_types(m, m.flat_types()).contains(0U))
}

///|
test "W13 a reachable function signature still exposes concrete fields" {
  let m = w4_module(
    (
      #|(module
      #|  (type $s (struct (field i64)))
      #|  (type $a (array (ref null $s)))
      #|  (type $f (func (param (ref null $a))))
      #|  (table (export "t") 1 funcref))
    ),
  )
  assert_eq(collect_escaped_types(m, m.flat_types()).length(), 3)
}

///|
test "W13 operand forwarding keeps operand order, traps and live writes" {
  let m = w4_module(
    (
      #|(module
      #|  (memory 1)
      #|  (func (export "load") (param i32 i32) (result i32) (local i32)
      #|    local.get 0 i32.load local.set 2 local.get 1 local.get 2 i32.sub)
      #|  (func (export "live") (param i32) (result i32)
      #|    local.get 0 i32.const 1 i32.sub local.set 0
      #|    i32.const 7 local.get 0 i32.sub local.get 0 i32.mul))
    ),
  )
  let next = pass_forward_operands(m)
  validate_module(next)
  assert_true(next.codes[0].locals.is_empty())
  assert_true(next.codes[1].body is [I32Const(7), .., LocalTee(0U), _, _, _])
  for source in [m, next] {
    let bytes = encode_module(source)
    assert_true(
      run_wasm_bytes(bytes, "load", [Int32(0), Int32(9)]) is [Int32(9)],
    )
    assert_true(run_wasm_bytes(bytes, "live", [Int32(3)]) is [Int32(10)])
    let trap = Some(run_wasm_bytes(bytes, "load", [Int32(-1), Int32(9)])) catch {
      _ => None
    }
    assert_true(trap is None)
  }
}

///|
test "W13 operand forwarding respects tee dependencies, calls and partial producers" {
  let m = w4_module(
    (
      #|(module
      #|  (global $g (mut i32) i32.const 0)
      #|  (func $update (result i32) i32.const 9 global.set $g i32.const 1)
      #|  (func (result i32) (local i32 i32)
      #|    i32.const 3 local.tee 0 local.set 1 local.get 0 local.get 1 i32.sub)
      #|  (func (result i32) (local i32)
      #|    call $update local.set 0 global.get $g local.get 0 i32.sub)
      #|  (func (result i32) (local i32)
      #|    i32.const 0 if (result i32) i32.const 1 else i32.const 2 end
      #|    i32.const 3 i32.add local.set 0 i32.const 7 local.get 0 i32.sub))
    ),
  )
  assert_eq(pass_forward_operands(m), m)
}

///|
test "W13 forwarded operands retain the write observed on an exception edge" {
  let m = w4_module(
    (
      #|(module (tag $e)
      #|  (func $fail (param i32 i32) throw $e)
      #|  (func (export "run") (result i32) (local i32)
      #|    block $caught
      #|      try_table (catch $e $caught)
      #|        i32.const 53 local.set 0 i32.const 2 local.get 0 call $fail
      #|        i32.const 0 return
      #|      end
      #|    end local.get 0))
    ),
  )
  let next = pass_forward_operands(m)
  assert_true(encoded_module_size(next) < encoded_module_size(m))
  for source in [m, next] {
    assert_true(run_wasm_bytes(encode_module(source), "run", []) is [Int32(53)])
  }
}

///|
test "W13 two direct calls share private signature credit, exported and table entries stay" {
  let m = w4_module(
    (
      #|(module
      #|  (type $s (struct (field i32)))
      #|  (func $read (param (ref $s)) (result i32) local.get 0 struct.get $s 0)
      #|  (func (export "run") (result i32)
      #|    i32.const 3 struct.new $s call $read
      #|    i32.const 4 struct.new $s call $read i32.sub))
    ),
  )
  let next = pass_inline_gc_signatures(m, opt_config(), after_outline=true)
  validate_module(next)
  assert_eq(next.codes.length(), 1)
  assert_eq(next.total_type_count(), m.total_type_count() - 1U)
  for source in [m, next] {
    assert_true(run_wasm_bytes(encode_module(source), "run", []) is [Int32(-1)])
  }
  let retained = w4_module(
    (
      #|(module
      #|  (type $s (struct (field i32)))
      #|  (table 1 funcref)
      #|  (func $read (export "get") (param (ref $s)) (result i32)
      #|    local.get 0 struct.get $s 0)
      #|  (elem (i32.const 0) func $read)
      #|  (func (export "run") (result i32)
      #|    i32.const 3 struct.new $s call $read
      #|    i32.const 4 struct.new $s call $read i32.sub))
    ),
  )
  for
    source in [
      retained,
      { ..retained, exports: [retained.exports[1]], },
      { ..retained, elements: [], },
    ] {
    assert_eq(
      pass_inline_gc_signatures(source, opt_config(), after_outline=true),
      source,
    )
  }
}
