///|
test "ICF resolves a forced fingerprint collision by exact bytes" {
  let buckets = Map([])
  let key = (2U, 2, 42UL)
  assert_eq(icf_bucket_match(buckets, key, 3, b"aa"), None)
  assert_eq(icf_bucket_match(buckets, key, 4, b"bb"), None)
  assert_eq(icf_bucket_match(buckets, key, 5, b"aa"), Some(3))
  assert_eq(icf_bucket_match(buckets, key, 6, b"bb"), Some(4))
}

///|
test "ICF rescans callers of merged functions and stops after an unused redirect" {
  let source = w4_module(
    (
      #|(module
      #|  (func $a (result i32) i32.const 42)
      #|  (func $b (result i32) i32.const 42)
      #|  (func $c (result i32) call $a)
      #|  (func $d (result i32) call $b)
      #|  (func $e (result i32) i32.const 42)
      #|  (func (export "run") (result i32) call $c call $d i32.add))
    ),
  )
  let cache : Ref[Array[IcfBody?]] = { val: [], }
  let (first, more) = merge_funcs_cached(source, cache)
  assert_true(more)
  assert_eq(first.codes.length(), 4)
  let (second, more) = merge_funcs_cached(first, cache)
  assert_true(more)
  assert_eq(second.codes.length(), 3)
  let (third, more) = merge_funcs_cached(second, cache)
  assert_false(more)
  assert_true(physical_equal(second, third))
  validate_module(third)
  let only_unused = w4_module("(module (func nop) (func nop))")
  let (merged, more) = merge_funcs_cached(only_unused, cache)
  assert_false(more)
  assert_eq(merged.codes.length(), 1)
}

///|
test "private type collision keeps its rec group and still splits unrelated groups" {
  let source = w4_module(
    (
      #|(module
      #|  (rec (type $target (struct (field i32))))
      #|  (rec (type $different (struct (field i32))) (type $peer (array i32)))
      #|  (rec (type $open (sub (struct (field i64)))) (type $dead (array i64)))
      #|  (rec (type $single (array f64)))
      #|  (func (export "run") (result i32)
      #|    i64.const 1 struct.new $open drop
      #|    i32.const 1 array.new_default $single drop
      #|    i32.const 1 struct.new $different ref.test (ref $target)))
    ),
  )
  let next = pass_private_types(source)
  validate_module(next)
  assert_true(next.type_groups[0].explicit_rec)
  assert_eq(next.type_groups[1], source.type_groups[1])
  assert_true(next.flat_types()[3].is_final)
  assert_false(next.flat_types()[3].explicit_sub)
  assert_false(next.type_groups[3].explicit_rec)
  assert_eq(source.total_type_count() - next.total_type_count(), 1U)
  for mod in [source, next] {
    assert_true(run_wasm_bytes(encode_module(mod), "run", []) is [Int32(0)])
  }
}

///|
test "local struct scalar replacement keeps field effects and initializes each path" {
  let source = w4_module(
    (
      #|(module
      #|  (type $pair (struct (field i32 i32)))
      #|  (global $state (mut i32) i32.const 0)
      #|  (func $first (result i32) i32.const 2 global.set $state i32.const 10)
      #|  (func $second (result i32) global.get $state i32.const 3 i32.mul
      #|    global.set $state i32.const 30)
      #|  (func (export "run") (param i32) (result i32) (local (ref null $pair))
      #|    call $first call $second struct.new $pair local.set 1
      #|    local.get 0 if (result i32)
      #|      local.get 1 struct.get $pair 0
      #|    else local.get 1 struct.get $pair 1 end
      #|    global.get $state i32.add))
    ),
  )
  let next = pass_local_struct_sra(source)
  assert_true(encoded_module_size(next) < encoded_module_size(source))
  assert_false(next.flat_types().iter().any(ty => ty.comp is Struct(_)))
  for (arg, expected) in [(0, 36), (1, 16)] {
    let original = run_wasm_bytes(encode_module(source), "run", [Int32(arg)])
    assert_true(original is [Int32(v)] && v == expected)
    let optimized = run_wasm_bytes(encode_module(next), "run", [Int32(arg)])
    assert_true(optimized is [Int32(v)] && v == expected)
  }
}

///|
test "local struct scalar replacement rejects identity uses and undominated reads" {
  let common =
    #|(module
    #|  (type $obj (struct (field i32)))
    #|  (type $holder (struct (field (ref null $obj))))
    #|  (global $g (mut (ref null $obj)) ref.null $obj)
    #|  (func $sink (param (ref null $obj)))
    #|  (func (export "run") (result (ref null $obj)) (local (ref null $obj))
    #|    i32.const 7 struct.new $obj local.set 0
    #|    local.get 0 struct.get $obj 0 drop
  for
    suffix in [
      "local.get 0 call $sink ref.null $obj))", "local.get 0 return))", "local.get 0 global.set $g ref.null $obj))",
      "local.get 0 struct.new $holder drop ref.null $obj))", "local.get 0 ref.test (ref $obj) drop ref.null $obj))",
      "local.get 0 local.get 0 ref.eq drop ref.null $obj))",
    ] {
    let source = w4_module(common + "\n" + suffix)
    assert_true(physical_equal(source, pass_local_struct_sra(source)))
  }
  let source = w4_module(
    (
      #|(module
      #|  (type $obj (struct (field i32)))
      #|  (func (export "run") (param i32) (result i32) (local (ref null $obj))
      #|    local.get 0 if i32.const 7 struct.new $obj local.set 1 end
      #|    local.get 1 struct.get $obj 0))
    ),
  )
  assert_true(physical_equal(source, pass_local_struct_sra(source)))
  assert_true(
    run_wasm_bytes(encode_module(source), "run", [Int32(1)]) is [Int32(7)],
  )
  let trapped = Some(run_wasm_bytes(encode_module(source), "run", [Int32(0)])) catch {
    _ => None
  }
  assert_true(trapped is None)
}

///|
test "default array initialization still evaluates and traps on the original length" {
  let source = w4_module(
    (
      #|(module
      #|  (type $array (array (mut i16)))
      #|  (func (export "run") (param i32) (result i32)
      #|    i32.const 0 local.get 0 array.new $array i32.const 0 array.get_u $array))
    ),
  )
  let next = pass_local_struct_sra(source)
  assert_true(encoded_module_size(next) < encoded_module_size(source))
  assert_true(next.codes[0].body.contains(ArrayNewDefault(0U)))
  for mod in [source, next] {
    let wasm = encode_module(mod)
    assert_true(run_wasm_bytes(wasm, "run", [Int32(1)]) is [Int32(0)])
    let trapped = Some(run_wasm_bytes(wasm, "run", [Int32(0)])) catch {
      _ => None
    }
    assert_true(trapped is None)
  }
}
