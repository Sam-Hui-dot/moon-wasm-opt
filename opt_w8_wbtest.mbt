///|
test "private rec groups split at SCC boundaries before dead type collection" {
  let source = w4_module(
    (
      #|(module
      #|  (rec
      #|    (type $closure (func (param (ref $env))))
      #|    (type $env (struct (field (ref null $closure))))
      #|    (type $dead (struct (field i64) (field i64))))
      #|  (type $open (sub (struct (field i32))))
      #|  (global $envref (ref null $env) ref.null $env)
      #|  (func (export "run") (result i32)
      #|    i32.const 7 struct.new $open drop
      #|    global.get $envref ref.is_null))
    ),
  )
  let next = pass_private_types(source)
  validate_bytes(encode_module(next))
  assert_eq(next.type_groups[0].subtypes.length(), 2)
  assert_eq(next.total_type_count(), source.total_type_count() - 1U)
  assert_true(next.flat_types()[2].is_final)
  assert_false(next.flat_types()[2].explicit_sub)
}

///|
test "closed type cleanup preserves the recursion of boundary types" {
  let source = w4_module(
    (
      #|(module
      #|  (rec
      #|    (type $object (sub (struct (field i32))))
      #|    (type $array (array (ref null $object)))
      #|    (type $signature (func (param (ref null $array)))))
      #|  (import "host" "f" (func (type $signature)))
      #|  (import "host" "g" (global (ref null $object)))
      #|  (table (export "t") 1 (ref null $array))
      #|  (global (export "g") (ref null $object) ref.null $object)
      #|  (tag (export "e") (type $signature))
      #|  (type $internal (sub (array (mut i64))))
      #|  (func (export "run") (result i32)
      #|    i32.const 1 array.new_default $internal array.len))
    ),
  )
  let next = pass_private_types(source)
  validate_bytes(encode_module(next))
  assert_eq(next.type_groups[0], source.type_groups[0])
  assert_eq(next.imports, source.imports)
  assert_eq(next.tables, source.tables)
  assert_eq(next.globals, source.globals)
  assert_eq(next.tags, source.tags)
  assert_true(next.flat_types()[3].is_final)
}

///|
test "concrete casts preserve same-shape projections and prevent new canonical matches" {
  let source = w4_module(
    (
      #|(module
      #|  (type $target (struct (field i32)))
      #|  (rec
      #|    (type $different (struct (field i32)))
      #|    (type $other (struct (field i32))))
      #|  (func (export "test") (result i32)
      #|    i32.const 1 struct.new $different ref.test (ref $target))
      #|  (func (export "cast") (result i32)
      #|    i32.const 1 struct.new $other ref.cast (ref $different) struct.get $different 0)
      #|  (func (export "branch") (result i32)
      #|    (block (result (ref $other))
      #|      i32.const 1 struct.new $different
      #|      br_on_cast 0 (ref struct) (ref $other)
      #|      drop
      #|      i32.const 0 return)
      #|    drop i32.const 1))
    ),
  )
  let next = pass_private_types(source)
  assert_true(physical_equal(source, next))
  validate_bytes(encode_module(next))

  let collision = w4_module(
    (
      #|(module
      #|  (type $target (struct (field i32)))
      #|  (rec (type $different (struct (field i32))) (type $dead (array i32)))
      #|  (func (export "run") (result i32)
      #|    i32.const 1 struct.new $different ref.test (ref $target)))
    ),
  )
  assert_true(physical_equal(collision, pass_private_types(collision)))
}

///|
test "private merges remap code and constant expressions through type collection" {
  let source = w4_module(
    (
      #|(module
      #|  (rec (type $a (struct (field i32))) (type $dead (array i64)))
      #|  (type $b (struct (field i32)))
      #|  (type $arr (array (mut (ref null $b))))
      #|  (type $sig (func (result i32)))
      #|  (global $g (ref null $b) ref.null $b)
      #|  (func $helper (type $sig) i32.const 7)
      #|  (table 2 (ref null $sig))
      #|  (elem (table 0) (offset (i32.const 0)) (ref null $sig)
      #|    (ref.func $helper) (ref.null $sig))
      #|  (func (export "run") (result i32)
      #|    i32.const 2 struct.new $a struct.get $a 0
      #|    global.get $g ref.is_null i32.add
      #|    i32.const 3 array.new_default $arr array.len i32.add
      #|    ref.func $helper call_ref $sig i32.add
      #|    i32.const 0 call_indirect (type $sig) i32.add))
    ),
  )
  let next = pass_private_types(source)
  validate_bytes(encode_module(next))
  assert_eq(next.total_type_count(), source.total_type_count() - 2U)
  assert_eq(next.globals[0].init, [RefNull(Concrete(0U))])
  assert_eq(next.elements[0].ref_type, Some(RefNull(Concrete(2U))))
  assert_eq(next.elements[0].init_exprs[1], [RefNull(Concrete(2U))])
  assert_true(next.codes[1].body.iter().any(op => op == CallIndirect(2U, 0U)))
  assert_true(next.codes[1].body.iter().any(op => op == CallRef(2U)))
  assert_true(next.codes[1].body.iter().any(op => op == ArrayNewDefault(1U)))
}

///|
test "closed struct families use shared field reads and writes" {
  let source = w4_module(
    (
      #|(module
      #|  (type $parent (sub (struct (field (mut i32)) (field (mut i64)))))
      #|  (type $child (sub final $parent
      #|    (struct (field (mut i32)) (field (mut i64)) (field (mut i32)))))
      #|  (func (export "run") (result i32)
      #|    i32.const 9 i64.const 17 i32.const 4 struct.new $child
      #|    struct.get $parent 0))
    ),
  )
  let next = pass_wasmgc_gufa_closed(source, true)
  validate_bytes(encode_module(next))
  assert_true(next.flat_types()[0].comp is Struct([{ mutable: false, .. }]))
  assert_true(next.flat_types()[1].comp is Struct([{ mutable: false, .. }]))

  let write_through_child = w4_module(
    (
      #|(module
      #|  (type $parent (sub (struct (field (mut i32)))))
      #|  (type $child (sub final $parent (struct (field (mut i32)))))
      #|  (func (export "run") (result i32) (local (ref null $child))
      #|    struct.new_default $child local.tee 0 i32.const 9 struct.set $child 0
      #|    local.get 0 struct.get $parent 0))
    ),
  )
  assert_true(
    physical_equal(
      write_through_child,
      pass_wasmgc_gufa_closed(write_through_child, true),
    ),
  )
}
