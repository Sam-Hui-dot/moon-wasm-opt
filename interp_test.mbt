///|
test "state, start, imported callback and multivalue" {
  let wasm = @moon-wasm-opt.wat_to_wasm(
    (
      #|(module
      #|  (import "host" "step" (func $step (param i32) (result i32)))
      #|  (memory 1)
      #|  (data (i32.const 0) "A")
      #|  (global $counter (mut i32) (i32.const 0))
      #|  (func $init i32.const 0 i32.load8_u global.set $counter)
      #|  (start $init)
      #|  (func (export "next") (result i32 i64)
      #|    global.get $counter call $step global.set $counter
      #|    global.get $counter i64.const 99))
    ),
  )
  let vm = @moon-wasm-opt.instantiate_wasm_bytes(wasm, resolve=(module_, name) => {
    match (module_, name) {
      ("host", "step") =>
        Some(
          Function(args => {
            guard args is [Int32(n)] else {
              raise InvalidArgument("step needs i32")
            }
            [Int32(n + 1)]
          }),
        )
      _ => None
    }
  })
  assert_true(
    @moon-wasm-opt.invoke_export(vm, "next", []) is [Int32(66), Int64(99L)],
  )
  assert_true(
    @moon-wasm-opt.invoke_export(vm, "next", []) is [Int32(67), Int64(99L)],
  )
}

///|
test "guest fuel and guest call depth trap independently" {
  let wasm = @moon-wasm-opt.wat_to_wasm(
    (
      #|(module
      #|  (func (export "spin") (loop br 0))
      #|  (func $rec (export "rec") call $rec)
      #|  (func (export "div") (param i32 i32) (result i32)
      #|    local.get 0 local.get 1 i32.div_s))
    ),
  )
  let vm = @moon-wasm-opt.instantiate_wasm_bytes(wasm, limits={
    ..@moon-wasm-opt.InterpLimits::default(),
    fuel: 20UL,
    call_depth: 3,
  })
  let fuel = try {
    ignore(@moon-wasm-opt.invoke_export(vm, "spin", []))
    ""
  } catch {
    trap => trap.code()
  }
  let depth = try {
    ignore(@moon-wasm-opt.invoke_export(vm, "rec", []))
    ""
  } catch {
    trap => trap.code()
  }
  let div = try {
    ignore(@moon-wasm-opt.invoke_export(vm, "div", [Int32(9), Int32(0)]))
    ""
  } catch {
    trap => trap.code()
  }
  assert_eq(fuel, "fuel-exhausted")
  assert_eq(depth, "stack-exhausted")
  assert_eq(div, "integer-divide-by-zero")
}

///|
test "GC packed store and overlapping copy" {
  let wasm = @moon-wasm-opt.wat_to_wasm(
    (
      #|(module
      #|  (type $a (array (mut i8)))
      #|  (func (export "run") (result i32)
      #|    (local $arr (ref null $a))
      #|    i32.const 257 i32.const 255 i32.const 4 array.new_fixed $a 3
      #|    local.tee $arr i32.const 1
      #|    local.get $arr i32.const 0 i32.const 2 array.copy $a $a
      #|    local.get $arr i32.const 2 array.get_s $a))
    ),
  )
  assert_true(@moon-wasm-opt.run_wasm_bytes(wasm, "run", []) is [Int32(-1)])
}

///|
test "throw payload unwinds through a called Wasm frame" {
  let wasm = @moon-wasm-opt.wat_to_wasm(
    (
      #|(module
      #|  (tag $tag (param i32))
      #|  (func $throw i32.const 17 throw $tag)
      #|  (func (export "run") (result i32)
      #|    (block $caught (result i32)
      #|      (try_table (catch $tag $caught) call $throw)
      #|      i32.const 0)))
    ),
  )
  assert_true(@moon-wasm-opt.run_wasm_bytes(wasm, "run", []) is [Int32(17)])
}
