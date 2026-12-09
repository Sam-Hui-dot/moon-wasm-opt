///|
fn w4_module(wat : String) -> WasmModule raise {
  let mod = decode_module(wat_to_wasm(wat))
  validate_module(mod)
  mod
}

///|
test "signature pruning preserves evaluation of an effectful interior operand" {
  let source = w4_module(
    (
      #|(module
      #|  (import "host" "effect" (func $effect (result i32)))
      #|  (func $keep (param i32 i32 i32) (result i32) local.get 0 local.get 2 i32.add)
      #|  (func (export "run") (param i32 i32) (result i32)
      #|    local.get 0 call $effect local.get 1 call $keep
      #|    local.get 0 i32.const 5 local.get 1 call $keep i32.add
      #|    local.get 0 i32.const 6 local.get 1 call $keep i32.add))
    ),
  )
  let next = pass_dae(source)
  validate_module(next)
  assert_eq(
    next.flat_types()[next.func_types[0].reinterpret_as_int()].comp,
    Func([I32, I32], [I32]),
  )
  assert_eq(next.codes[1].body, [
    LocalGet(0U),
    Call(0U),
    Drop,
    LocalGet(1U),
    Call(1U),
    LocalGet(0U),
    LocalGet(1U),
    Call(1U),
    NumOp(b'\x6a'),
    LocalGet(0U),
    LocalGet(1U),
    Call(1U),
    NumOp(b'\x6a'),
  ])
}

///|
test "uniform interior literal crosses a later expression and preserves direct recursion" {
  let source = w4_module(
    (
      #|(module
      #|  (func $walk (param i32 i32 i32) (result i32)
      #|    local.get 0
      #|    if (result i32)
      #|      local.get 0 i32.const 1 i32.sub i32.const 23
      #|      local.get 2 i32.const 2 i32.add call $walk
      #|    else local.get 1 local.get 2 i32.add end)
      #|  (func (export "run") (param i32 i32) (result i32)
      #|    local.get 0 i32.const 23 local.get 1 i32.const 4 i32.add call $walk))
    ),
  )
  let next = pass_dae(source)
  validate_module(next)
  assert_eq(
    next.flat_types()[next.func_types[0].reinterpret_as_int()].comp,
    Func([I32, I32], [I32]),
  )
  assert_true(
    next.codes[0].body[1]
    is If(_, [.., Call(0U)], [I32Const(23), LocalGet(1U), _]),
  )
  assert_eq(pass_inline(next).codes[0], next.codes[0])
}

///|
test "prune unused multivalue results and retain exception handlers and ABI signatures" {
  let source = w4_module(
    (
      #|(module
      #|  (tag $e (param i32))
      #|  (table 1 funcref)
      #|  (elem (i32.const 0) func $fixed)
      #|  (func $fixed (export "fixed") (param i32) (result i32) i32.const 5)
      #|  (func $tail (param i32) (result i32) i32.const 0)
      #|  (func (export "tail") (result i32) i32.const 4 return_call $tail)
      #|  (func $pair (result i32 i64)
      #|    block $caught (result i32)
      #|      try_table (result i32) (catch $e $caught)
      #|        i32.const 17 throw $e end end
      #|    i64.const 9)
      #|  (func (export "run") call $pair drop drop i32.const 0 call $fixed drop))
    ),
  )
  let next = pass_dae(source)
  validate_module(next)
  assert_eq(next.func_types[0], source.func_types[0])
  assert_eq(next.func_types[1], source.func_types[1])
  assert_eq(next.elements, source.elements)
  assert_eq(
    next.flat_types()[next.func_types[3].reinterpret_as_int()].comp,
    Func([], []),
  )
  assert_true(next.codes[3].body is [Block(_, [TryTable(_, _, _)]), Drop])
  assert_eq(next.codes[4].body, [Call(3U), I32Const(0), Call(0U), Drop])
}

///|
test "discarded multivalue results retain the explicit function return boundary" {
  let source = w4_module(
    (
      #|(module
      #|  (func $pair (result i32 i64) i32.const 7 i64.const 9 return)
      #|  (func (export "run")
      #|    call $pair drop drop call $pair drop drop call $pair drop drop
      #|    call $pair drop drop call $pair drop drop))
    ),
  )
  let next = pass_dae(source)
  validate_module(next)
  assert_true(
    next.codes[0].body
    is [Block(TypeIdx(_), [I32Const(7), I64Const(9L), Br(0U)]), Drop, Drop],
  )
  assert_eq(next.codes[1].body, Array::make(5, Call(0U)))
}

///|
test "struct inference directizes one closure target and preserves receiver traps and identity" {
  let source = w4_module(
    (
      #|(module
      #|  (type $sig (func (result i32)))
      #|  (type $closure (struct (field funcref)))
      #|  (elem declare func $impl)
      #|  (func $impl (type $sig) i32.const 42)
      #|  (global $env (ref $closure) (struct.new $closure (ref.func $impl)))
      #|  (func $invoke (param (ref null $closure)) (result i32)
      #|    local.get 0 struct.get $closure 0 ref.cast (ref $sig) call_ref $sig)
      #|  (func (export "run") (result i32) global.get $env call $invoke)
      #|  (func (export "same") (result i32)
      #|    global.get $env global.get $env ref.eq))
    ),
  )
  let next = pass_global_struct_inference(source)
  validate_module(next)
  assert_eq(next.codes[1].body, [LocalGet(0U), RefAsNonNull, Drop, Call(0U)])
  assert_eq(next.codes[3].body, source.codes[3].body)
  assert_eq(next.globals[0].init, source.globals[0].init)
  assert_true(
    next.flat_types()[1].comp
    is Struct([{ storage: Val(Ref(Concrete(0U))), .. }]),
  )
}

///|
test "a default constructor invalidates otherwise uniform immutable fields" {
  let source = w4_module(
    (
      #|(module
      #|  (type $sig (func (result i32)))
      #|  (type $closure (struct (field funcref)))
      #|  (elem declare func $impl)
      #|  (func $impl (type $sig) i32.const 42)
      #|  (global $env (ref $closure) (struct.new $closure (ref.func $impl)))
      #|  (global $other (ref $closure) (struct.new_default $closure))
      #|  (func (export "run") (param i32) (result i32)
      #|    (struct.get $closure 0
      #|      (if (result (ref $closure)) (local.get 0)
      #|        (then (global.get $env)) (else (global.get $other))))
      #|    ref.cast (ref $sig) call_ref $sig))
    ),
  )
  assert_eq(pass_global_struct_inference(source), source)
}

///|
test "closed recursive closure fields allow directization until a store can reach them" {
  let source = w4_module(
    (
      #|(module
      #|  (rec
      #|    (type $sig (func (param (ref $closure)) (result i32)))
      #|    (type $closure (struct (field (mut (ref null $sig))))))
      #|  (func $impl (type $sig) i32.const 42)
      #|  (global $env (ref $closure) (struct.new $closure (ref.func $impl)))
      #|  (func (export "run") (result i32)
      #|    global.get $env global.get $env struct.get $closure 0 call_ref $sig))
    ),
  )
  let next = pass_global_struct_inference(source)
  validate_module(next)
  assert_eq(next.type_groups, source.type_groups)
  assert_eq(next.codes[1].body, [GlobalGet(0U), GlobalGet(0U), Drop, Call(0U)])
  let original = source.codes[1]
  let body = [GlobalGet(0U), RefNull(Concrete(0U)), StructSet(1U, 0U)]
  for ins in original.body {
    body.push(ins)
  }
  let with_store = {
    ..source,
    codes: [source.codes[0], { ..original, body, }],
  }
  validate_module(with_store)
  assert_eq(pass_global_struct_inference(with_store), with_store)
}

///|
test "local subtyping checks definite assignment and preserves ref.eq" {
  let source = w4_module(
    (
      #|(module
      #|  (type $base (sub (struct)))
      #|  (type $leaf (sub final $base (struct (field i32))))
      #|  (func (export "equal") (result i32) (local (ref null $base))
      #|    i32.const 4 struct.new $leaf local.set 0
      #|    local.get 0 ref.cast (ref $leaf) local.get 0 ref.as_non_null ref.eq)
      #|  (func (export "read_default") (result i32) (local (ref null $base))
      #|    block i32.const 4 struct.new $leaf local.set 0 end
      #|    local.get 0 ref.as_non_null ref.is_null))
    ),
  )
  let next = pass_local_subtyping(source)
  validate_module(next)
  assert_eq(next.codes[0].locals, [{ count: 1U, val_type: Ref(Concrete(1U)), }])
  assert_true(next.codes[0].body is [.., LocalGet(0U), LocalGet(0U), RefEq])
  assert_eq(next.codes[1], source.codes[1])
}

///|
test "single-use multi-value inlining handles stack arguments and declaration-only entries" {
  let source = w4_module(
    (
      #|(module
      #|  (elem declare func $pair $dead)
      #|  (func $pair (param i32 i64) (result i32 i64) local.get 0 local.get 1)
      #|  (func $dead unreachable)
      #|  (func (export "run") (param i32 i64) (result i32 i64)
      #|    local.get 0 local.get 1 call $pair))
    ),
  )
  let next = pass_module_dce(pass_inline(source))
  validate_module(next)
  assert_eq(next.codes.length(), 1)
  assert_eq(next.codes[0].body, [LocalGet(0U), LocalGet(1U)])
  assert_true(next.elements[0].func_indices.is_empty())
  assert_true(encode_module(next).length() < encode_module(source).length())
}

///|
test "module DCE retains ref.func declaration when removing its original global" {
  let source = w4_module(
    (
      #|(module
      #|  (func $f)
      #|  (global funcref (ref.func $f))
      #|  (func (export "run") (result funcref) ref.func $f))
    ),
  )
  let next = pass_module_dce(source)
  validate_module(next)
  assert_true(next.globals.is_empty())
  assert_eq(next.elements[0].func_indices, [0U])
}

///|
test "unused block results and duplicate branches shrink without dropping effects" {
  let source = w4_module(
    (
      #|(module
      #|  (import "host" "effect" (func $effect))
      #|  (func (export "run") (param i32)
      #|    local.get 0
      #|    if (result i32) call $effect i32.const 42 else i32.const 7 end drop
      #|    block local.get 0 br_if 0 br 0 end))
    ),
  )
  let next = pass_peephole(source)
  validate_module(next)
  assert_eq(next.codes[0].body, [
    LocalGet(0U),
    If(Empty, [Call(0U)], []),
    Block(Empty, [LocalGet(0U), Drop, Br(0U)]),
  ])
}

///|
test "similar floating-point functions bypass a private thunk and retain the exported one" {
  let source = w4_module(
    (
      #|(module
      #|  (func $a (param f64) (result f64)
      #|    local.get 0 f64.const 5.5 f64.add
      #|    f64.const 1 f64.mul f64.const 2 f64.add f64.const 3 f64.mul
      #|    f64.const 4 f64.add f64.const 5 f64.mul f64.const 6 f64.add)
      #|  (func (export "other") (param f64) (result f64)
      #|    local.get 0 f64.const 6.5 f64.add
      #|    f64.const 1 f64.mul f64.const 2 f64.add f64.const 3 f64.mul
      #|    f64.const 4 f64.add f64.const 5 f64.mul f64.const 6 f64.add)
      #|  (func (export "run") (param f64) (result f64) local.get 0 call $a))
    ),
  )
  let next = pass_module_dce(pass_merge_similar_funcs(source))
  validate_module(next)
  assert_eq(next.codes.length(), 3)
  assert_true(next.codes[0].body is [LocalGet(0U), F64Const(_), Call(2U)])
  assert_true(next.codes[1].body is [LocalGet(0U), F64Const(_), Call(2U)])
  assert_eq(next.exports.map(e => e.idx), [0U, 1U])
  assert_true(encode_module(next).length() < encode_module(source).length())
}

///|
test "type index packing keeps declared supers and recursive references" {
  let wat = StringBuilder()
  wat.write_string("(module ")
  for _ in 0..<130 {
    wat.write_string("(type (func)) ")
  }
  wat.write_string(
    (
      #| (type $base (sub (struct (field i32))))
      #| (rec (type $leaf (sub final $base (struct (field i32) (field (ref null $leaf))))))
      #| (func (export "run") (result i32)
      #|   (struct.get $leaf 0 (struct.new $leaf (i32.const 8) (ref.null $leaf)))))
    ),
  )
  let source = w4_module(wat.to_string())
  let next = pass_pack_type_indices(source)
  validate_module(next)
  assert_true(encode_module(next).length() < encode_module(source).length())
  assert_eq(next.flat_types()[1].supers, [0U])
  assert_true(
    next.flat_types()[1].comp
    is Struct([_, { storage: Val(RefNull(Concrete(1U))), .. }]),
  )
}
