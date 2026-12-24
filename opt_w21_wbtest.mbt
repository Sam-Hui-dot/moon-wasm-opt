///|
fn w21_run_i32(
  bytes : Bytes,
  name : String,
  args : Array[InterpValue],
) -> Int32 raise {
  guard run_wasm_bytes(bytes, name, args) is [Int32(v)] else {
    abort("expected single i32 result for \{name}")
  }
  v
}

///|
fn w21_run_i64(
  bytes : Bytes,
  name : String,
  args : Array[InterpValue],
) -> Int64 raise {
  guard run_wasm_bytes(bytes, name, args) is [Int64(v)] else {
    abort("expected single i64 result for \{name}")
  }
  v
}

///|
test "W21 redundant ref.as_non_null and dead struct.get/array.len drop preserve null traps" {
  let m = w4_module(
    (
      #|(module
      #| (type $s (struct (field (mut i32))))
      #| (type $a (array (mut i32)))
      #| (func (export "read_s") (param (ref null $s)) (result i32)
      #|  local.get 0 ref.as_non_null struct.get $s 0)
      #| (func (export "set_s") (param (ref null $s) i32)
      #|  local.get 0 ref.as_non_null local.get 1 struct.set $s 0)
      #| (func (export "read_a") (param (ref null $a) i32) (result i32)
      #|  local.get 0 ref.as_non_null local.get 1 array.get $a)
      #| (func (export "len_a") (param (ref null $a)) (result i32)
      #|  local.get 0 ref.as_non_null array.len)
      #| (func (export "dead_nn") (param (ref $s)) (result i32)
      #|  local.get 0 struct.get $s 0 drop i32.const 7)
      #| (func (export "dead_null") (param (ref null $s)) (result i32)
      #|  local.get 0 struct.get $s 0 drop i32.const 9)
      #| (func (export "make_read") (param i32) (result i32)
      #|  local.get 0 struct.new $s call 0)
      #| (func (export "trap_null_read") (result i32)
      #|  ref.null $s call 0)
      #| (func (export "trap_dead_null") (result i32)
      #|  ref.null $s call 5)
      #| (func (export "ok_dead_nn") (result i32)
      #|  i32.const 42 struct.new $s call 4))
    ),
  )
  let next = pass_wasmgc_opt(m)
  validate_module(next)
  assert_false(next.codes[0].body.contains(RefAsNonNull))
  assert_false(next.codes[1].body.contains(RefAsNonNull))
  assert_false(next.codes[2].body.contains(RefAsNonNull))
  assert_false(next.codes[3].body.contains(RefAsNonNull))
  assert_eq(next.codes[4].body, [I32Const(7)])
  assert_eq(next.codes[5].body, [LocalGet(0U), RefAsNonNull, Drop, I32Const(9)])
  let bytes = encode_module(next)
  assert_eq(w21_run_i32(bytes, "make_read", [Int32(123)]), 123)
  assert_eq(w21_run_i32(bytes, "ok_dead_nn", []), 7)
  let t1 = Some(run_wasm_bytes(bytes, "trap_null_read", [])) catch { _ => None }
  let t2 = Some(run_wasm_bytes(bytes, "trap_dead_null", [])) catch { _ => None }
  assert_true(t1 is None)
  assert_true(t2 is None)
}

///|
test "W21 bit rotate idioms, redundant local.tee, and boolean select folding" {
  let m = w4_module(
    (
      #|(module
      #| (func (export "rotl32") (param i32) (result i32)
      #|  local.get 0 i32.const 7 i32.shl local.get 0 i32.const 25 i32.shr_u i32.or)
      #| (func (export "rotr32_add") (param i32) (result i32)
      #|  local.get 0 i32.const 11 i32.shr_u local.get 0 i32.const 21 i32.shl i32.add)
      #| (func (export "not_rot") (param i32) (result i32)
      #|  local.get 0 i32.const 7 i32.shl local.get 0 i32.const 24 i32.shr_u i32.or)
      #| (func (export "rotl64") (param i64) (result i64)
      #|  local.get 0 i64.const 13 i64.shl local.get 0 i64.const 51 i64.shr_u i64.or)
      #| (func (export "dup_tee") (param i32) (result i32)
      #|  local.get 0 local.tee 0)
      #| (func (export "sel_not") (param i32) (result i32)
      #|  i32.const 0 i32.const 1 local.get 0 select)
      #| (func (export "sel_bool") (param i32 i32) (result i32)
      #|  i32.const 1 i32.const 0 local.get 0 local.get 1 i32.lt_s select)
      #| (func (export "sel_nonbool") (param i32) (result i32)
      #|  i32.const 1 i32.const 0 local.get 0 select))
    ),
  )
  let next = pass_peephole(m)
  validate_module(next)
  assert_eq(next.codes[0].body, [LocalGet(0U), I32Const(7), NumOp(b'\x77')])
  assert_eq(next.codes[1].body, [LocalGet(0U), I32Const(11), NumOp(b'\x78')])
  assert_eq(next.codes[2].body, m.codes[2].body)
  assert_eq(next.codes[3].body, [LocalGet(0U), I64Const(13L), NumOp(b'\x89')])
  assert_eq(next.codes[4].body, [LocalGet(0U)])
  assert_eq(next.codes[5].body, [LocalGet(0U), NumOp(b'\x45')])
  assert_eq(next.codes[6].body, [LocalGet(0U), LocalGet(1U), NumOp(b'\x48')])
  assert_eq(next.codes[7].body, m.codes[7].body)
  let orig_bytes = encode_module(m)
  let opt_bytes = encode_module(next)
  for x in [0, 1, -1, 5, 0x1234_5678, -0x7654_3210] {
    assert_eq(
      w21_run_i32(opt_bytes, "rotl32", [Int32(x)]),
      w21_run_i32(orig_bytes, "rotl32", [Int32(x)]),
    )
    assert_eq(
      w21_run_i32(opt_bytes, "rotr32_add", [Int32(x)]),
      w21_run_i32(orig_bytes, "rotr32_add", [Int32(x)]),
    )
    assert_eq(
      w21_run_i32(opt_bytes, "sel_not", [Int32(x)]),
      w21_run_i32(orig_bytes, "sel_not", [Int32(x)]),
    )
    assert_eq(
      w21_run_i32(opt_bytes, "sel_nonbool", [Int32(x)]),
      w21_run_i32(orig_bytes, "sel_nonbool", [Int32(x)]),
    )
  }
  assert_eq(
    w21_run_i64(opt_bytes, "rotl64", [Int64(0x0123_4567_89AB_CDEFL)]),
    w21_run_i64(orig_bytes, "rotl64", [Int64(0x0123_4567_89AB_CDEFL)]),
  )
}

///|
test "W21 split trap guards preserve short-circuiting and else-terminator flattens cleanly" {
  let m = w4_module(
    (
      #|(module
      #| (type $s (struct (field i32)))
      #| (func (export "guard") (param i32 i32) (result i32) (local (ref $s))
      #|  local.get 1 struct.new $s local.set 2
      #|  local.get 0 i32.const 0 i32.lt_s
      #|  if (result i32) i32.const 1
      #|  else local.get 0 local.get 2 struct.get $s 0 i32.ge_s end
      #|  if unreachable end
      #|  local.get 0)
      #| (func (export "else_ret") (param i32) (result i32)
      #|  local.get 0 i32.const 1 i32.eq
      #|  if (result i32)
      #|   local.get 0 i32.const 10 i32.add
      #|  else
      #|   i32.const -1 return
      #|  end))
    ),
  )
  let next = pass_gc_compact(m)
  validate_module(next)
  assert_false(next.codes[0].body.contains(NumOp(b'\x72')))
  assert_true(next.codes[1].body.contains(NumOp(b'\x47')))
  let bytes = encode_module(next)
  assert_eq(w21_run_i32(bytes, "guard", [Int32(2), Int32(5)]), 2)
  let t_neg = Some(run_wasm_bytes(bytes, "guard", [Int32(-1), Int32(5)])) catch {
    _ => None
  }
  let t_hi = Some(run_wasm_bytes(bytes, "guard", [Int32(5), Int32(5)])) catch {
    _ => None
  }
  assert_true(t_neg is None)
  assert_true(t_hi is None)
  assert_eq(w21_run_i32(bytes, "else_ret", [Int32(1)]), 11)
  assert_eq(w21_run_i32(bytes, "else_ret", [Int32(2)]), -1)
}

///|
test "W21 global index packing respects initializer order and exports" {
  let globals : Array[GlobalDef] = []
  for i in 0..<130 {
    globals.push({
      global_type: { val_type: I32, mutable: false, },
      init: [I32Const(i)],
    })
  }
  globals.push({
    global_type: { val_type: I32, mutable: false, },
    init: [GlobalGet(129U)],
  })
  let body : Array[Instr] = [I32Const(0)]
  for _ in 0..<8 {
    body.push(GlobalGet(130U))
    body.push(NumOp(b'\x6A'))
  }
  let m : WasmModule = {
    type_groups: [
      {
        explicit_rec: false,
        subtypes: [
          {
            is_final: true,
            explicit_sub: false,
            supers: [],
            comp: Func([], [I32]),
          },
        ],
      },
    ],
    imports: [],
    func_types: [0U],
    tables: [],
    memories: [],
    tags: [],
    globals,
    exports: [
      { name: "run", kind: Func, idx: 0U, },
      { name: "hot", kind: Global, idx: 130U, },
    ],
    start_func: None,
    elements: [],
    has_data_count: false,
    codes: [{ locals: [], body, }],
    datas: [],
    custom_sections: [],
    module_name: "",
    func_names: Map([]),
  }
  validate_module(m)
  let packed = pass_pack_global_indices(m, false)
  validate_module(packed)
  assert_true(encoded_module_size(packed) < encoded_module_size(m))
  assert_true(packed.exports[1].idx < 128U)
  let orig_bytes = encode_module(m)
  let packed_bytes = encode_module(packed)
  assert_eq(
    w21_run_i32(packed_bytes, "run", []),
    w21_run_i32(orig_bytes, "run", []),
  )
  let opaque_mod = {
    ..m,
    custom_sections: [
      { name: "opaque_debug", payload: b"\x01\x02", after_section: 0, },
    ],
  }
  assert_true(
    physical_equal(pass_pack_global_indices(opaque_mod, true), opaque_mod),
  )
}

///|
test "W21 unused single memory pruning preserves exported, used, and active-data memories" {
  let unused = w4_module(
    "(module (memory 1) (func (export \"f\") (result i32) i32.const 42))",
  )
  let pruned = pass_module_dce(unused)
  validate_module(pruned)
  assert_true(pruned.memories.is_empty())
  assert_eq(w21_run_i32(encode_module(pruned), "f", []), 42)

  let exported = w4_module(
    "(module (memory (export \"m\") 1) (func (export \"f\") (result i32) i32.const 1))",
  )
  assert_eq(pass_module_dce(exported).memories.length(), 1)

  let used = w4_module(
    "(module (memory 1) (func (export \"f\") (result i32) memory.size))",
  )
  assert_eq(pass_module_dce(used).memories.length(), 1)

  let with_active = w4_module(
    "(module (memory 1) (data (i32.const 0) \"hi\") (func (export \"f\") (result i32) i32.const 1))",
  )
  assert_eq(pass_module_dce(with_active).memories.length(), 1)

  let large = w4_module(
    "(module (memory 2) (func (export \"f\") (result i32) i32.const 1))",
  )
  assert_eq(pass_module_dce(large).memories.length(), 1)
}

///|
test "W21 cross-block CSE and copy propagation respect loop mutations and mutable heap writes" {
  let m = w4_module(
    (
      #|(module
      #| (type $imm (struct (field i32)))
      #| (type $mut (struct (field (mut i32))))
      #| (func (export "cse_imm") (param i32 i32) (result i32)
      #|  (local (ref $imm) i32)
      #|  local.get 0 struct.new $imm local.set 2
      #|  local.get 2 struct.get $imm 0 local.set 3
      #|  local.get 1
      #|  if (result i32)
      #|   local.get 2 struct.get $imm 0
      #|  else
      #|   local.get 3
      #|  end)
      #| (func (export "cse_mut_kill") (param i32) (result i32)
      #|  (local (ref $mut) i32)
      #|  local.get 0 struct.new $mut local.set 1
      #|  local.get 1 struct.get $mut 0 local.set 2
      #|  local.get 0
      #|  if
      #|   local.get 1 i32.const 99 struct.set $mut 0
      #|  end
      #|  local.get 1 struct.get $mut 0 local.get 2 i32.add)
      #| (func (export "loop_mut_copy") (param i32) (result i32)
      #|  (local i32 i32)
      #|  i32.const 0 local.set 1
      #|  i32.const 10 local.set 2
      #|  loop
      #|   local.get 1 local.get 2 i32.add local.set 1
      #|   local.get 2 i32.const 1 i32.sub local.tee 2
      #|   local.get 0 i32.gt_s br_if 0
      #|  end
      #|  local.get 1))
    ),
  )
  let after_cse = pass_local_cse(m)
  validate_module(after_cse)
  let after_dse = pass_local_dse(after_cse)
  validate_module(after_dse)
  let orig_bytes = encode_module(m)
  let opt_bytes = encode_module(after_dse)
  assert_eq(
    w21_run_i32(opt_bytes, "cse_imm", [Int32(7), Int32(1)]),
    w21_run_i32(orig_bytes, "cse_imm", [Int32(7), Int32(1)]),
  )
  assert_eq(
    w21_run_i32(opt_bytes, "cse_mut_kill", [Int32(1)]),
    w21_run_i32(orig_bytes, "cse_mut_kill", [Int32(1)]),
  )
  assert_eq(w21_run_i32(opt_bytes, "cse_mut_kill", [Int32(1)]), 100)
  assert_eq(
    w21_run_i32(opt_bytes, "loop_mut_copy", [Int32(5)]),
    w21_run_i32(orig_bytes, "loop_mut_copy", [Int32(5)]),
  )
  assert_eq(w21_run_i32(opt_bytes, "loop_mut_copy", [Int32(5)]), 40)
}

///|
test "W21 five-param stack-forwarding thunk inlining and -O2 equivalence" {
  let m = w4_module(
    (
      #|(module
      #| (func $target (param i32 i32 i32 i32 i32) (result i32)
      #|  local.get 0 local.get 1 i32.add
      #|  local.get 2 i32.add local.get 3 i32.add local.get 4 i32.add)
      #| (func $thunk (param i32 i32 i32 i32 i32) (result i32)
      #|  local.get 0 local.get 1 local.get 2 local.get 3 local.get 4 call $target)
      #| (func (export "run") (param i32) (result i32)
      #|  local.get 0 i32.const 1 i32.const 2 i32.const 3 i32.const 4 call $thunk
      #|  local.get 0 i32.const 5 i32.const 6 i32.const 7 i32.const 8 call $thunk
      #|  i32.add))
    ),
  )
  let (opt_bytes, report) = optimize_bytes(
    encode_module(m),
    config=opt_config(level=O2),
  )
  validate_module(decode_module(opt_bytes))
  assert_true(report.after_funcs <= 2)
  assert_eq(
    w21_run_i32(opt_bytes, "run", [Int32(10)]),
    w21_run_i32(encode_module(m), "run", [Int32(10)]),
  )
  assert_eq(w21_run_i32(opt_bytes, "run", [Int32(10)]), 56)
}
