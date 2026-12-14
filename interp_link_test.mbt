///|
fn linked(
  store : @moon-wasm-opt.InterpStore,
  wat : String,
) -> @moon-wasm-opt.InterpInstance raise {
  store.instantiate(@moon-wasm-opt.wat_to_wasm(wat))
}

///|
fn link_trap(store : @moon-wasm-opt.InterpStore, wat : String) -> String raise {
  let bytes = @moon-wasm-opt.wat_to_wasm(wat)
  try {
    ignore(store.instantiate(bytes))
    "success"
  } catch {
    @moon-wasm-opt.Trap::LinkError(_) => "link-error"
    @moon-wasm-opt.Trap::Unreachable => "unreachable"
    @moon-wasm-opt.Trap::MemoryOutOfBounds => "memory-out-of-bounds"
    e => raise e
  }
}

///|
test "spectest typed print and numeric globals" {
  let store = @moon-wasm-opt.InterpStore::new()
  store.install_spectest()
  let inst = linked(
    store,
    (
      #|(module
      #| (import "spectest" "print_i32_f32" (func (param i32 f32)))
      #| (import "spectest" "global_i32" (global i32))
      #| (import "spectest" "global_i64" (global i64))
      #| (import "spectest" "global_f32" (global f32))
      #| (import "spectest" "global_f64" (global f64))
      #| (func (export "run") (result i32 i64 f32 f64)
      #| global.get 0 global.get 2 call 0
      #| global.get 0 global.get 1 global.get 2 global.get 3))
    ),
  )
  guard @moon-wasm-opt.invoke_export(inst, "run", [])
    is [Int32(666), Int64(666L), Float32(a), Float64(b)] else {
    fail("bad globals")
  }
  assert_eq(a, 666.6F.reinterpret_as_uint())
  assert_eq(b, 666.6.reinterpret_as_uint64())
}

///|
test "link failures distinguish kind, signature, limits, mutability and table type" {
  let store = @moon-wasm-opt.InterpStore::new()
  store.install_spectest()
  for
    desc in [
      "\"missing\" (func)", "\"print\" (global i32)", "\"print_i32\" (func (param i64))",
      "\"global_i32\" (global (mut i32))", "\"memory\" (memory 2)", "\"memory\" (memory 1 1)",
      "\"memory\" (memory i64 1 2)", "\"table\" (table 10 19 funcref)", "\"table\" (table 10 20 externref)",
    ] {
    assert_eq(
      link_trap(store, "(module (import \"spectest\" \{desc}))"),
      "link-error",
    )
  }
}

///|
test "re-registration preserves previously linked mutable globals and tail callees" {
  let store = @moon-wasm-opt.InterpStore::new()
  let a = linked(
    store,
    (
      #|(module (global (export "g") (mut i32) (i32.const 1))
      #| (func (export "read") (result i32) global.get 0))
    ),
  )
  store.register("a", a)
  let b = linked(
    store,
    (
      #|(module (import "a" "g" (global (mut i32)))
      #| (import "a" "read" (func (result i32)))
      #| (func (export "run") (result i32) i32.const 42 global.set 0 return_call 0))
    ),
  )
  store.register("a", linked(store, "(module)"))
  assert_true(@moon-wasm-opt.invoke_export(b, "run", []) is [Int32(42)])
  assert_true(a.get_global("g") is Int32(42))
}

///|
test "shared table calls use the defining module's memory and types" {
  let store = @moon-wasm-opt.InterpStore::new()
  let a = linked(
    store,
    (
      #|(module (table (export "t") 1 funcref)
      #| (memory (export "m") 1 2)
      #| (func (export "run") (result i32) i32.const 0 call_indirect (result i32)))
    ),
  )
  store.register("a", a)
  ignore(
    linked(
      store,
      (
        #|(module (import "a" "t" (table 1 funcref))
        #| (import "a" "m" (memory 1 2))
        #| (data (i32.const 5) "Z")
        #| (global i32 (i32.const 5))
        #| (func $read (result i32) global.get 0 i32.load8_u)
        #| (elem (i32.const 0) func $read))
      ),
    ),
  )
  assert_true(@moon-wasm-opt.invoke_export(a, "run", []) is [Int32(90)])
}

///|
test "trapping instantiation preserves earlier writes but stops later segments" {
  let store = @moon-wasm-opt.InterpStore::new()
  let a = linked(
    store,
    (
      #|(module (memory (export "m") 1)
      #| (func (export "read") (result i32) i32.const 0 i32.load8_u))
    ),
  )
  store.register("a", a)
  assert_eq(
    link_trap(
      store,
      (
        #|(module (import "a" "m" (memory 1))
        #| (data (i32.const 0) "A") (data (i32.const 65536) "x") (data (i32.const 0) "B"))
      ),
    ),
    "memory-out-of-bounds",
  )
  assert_true(@moon-wasm-opt.invoke_export(a, "read", []) is [Int32(65)])
  assert_eq(
    link_trap(store, "(module (func unreachable) (start 0))"),
    "unreachable",
  )
}

///|
test "import bounds use current size and declared maximum" {
  let store = @moon-wasm-opt.InterpStore::new()
  let a = linked(
    store,
    (
      #|(module (memory (export "m") 1 3)
      #| (func (export "grow") i32.const 1 memory.grow drop))
    ),
  )
  store.register("a", a)
  let wat = "(module (import \"a\" \"m\" (memory 2 3)))"
  assert_eq(link_trap(store, wat), "link-error")
  ignore(@moon-wasm-opt.invoke_export(a, "grow", []))
  ignore(linked(store, wat))
}

///|
test "declared GC subtype from a different local index space" {
  let store = @moon-wasm-opt.InterpStore::new()
  let a = linked(
    store,
    (
      #|(module (type (array i32))
      #| (type $s (sub (struct (field i32))))
      #| (type $child (sub $s (struct (field i32) (field i64))))
      #| (global (export "v") (ref $child) (struct.new $child (i32.const 42) (i64.const 5))))
    ),
  )
  store.register("a", a)
  let b = linked(
    store,
    (
      #|(module (type $s (sub (struct (field i32))))
      #| (import "a" "v" (global (ref null $s)))
      #| (func (export "run") (result i32)
      #| global.get 0 ref.cast (ref $s) struct.get $s 0))
    ),
  )
  assert_true(@moon-wasm-opt.invoke_export(b, "run", []) is [Int32(42)])
  assert_eq(
    link_trap(
      store,
      (
        #|(module (type (struct (field i64))) (import "a" "v" (global (ref 0))))
      ),
    ),
    "link-error",
  )
}

///|
test "tags match by shared identity across call frames" {
  let store = @moon-wasm-opt.InterpStore::new()
  store.register(
    "a",
    linked(
      store,
      (
        #|(module (tag (export "tag") (param i32))
        #| (func (export "throw") i32.const 27 throw 0))
      ),
    ),
  )
  let b = linked(
    store,
    (
      #|(module (import "a" "throw" (func)) (import "a" "tag" (tag (param i32)))
      #| (tag (param i32))
      #| (func (export "run") (result i32)
      #|  (block $done (result i32)
      #|    (try_table (catch 0 $done) call 0) i32.const 0))
      #| (func (export "other")
      #|  (block $done (result i32)
      #|    (try_table (catch 1 $done) call 0) i32.const 0) drop))
    ),
  )
  assert_true(@moon-wasm-opt.invoke_export(b, "run", []) is [Int32(27)])
  let trap = try {
    ignore(@moon-wasm-opt.invoke_export(b, "other", []))
    ""
  } catch {
    e => e.code()
  }
  assert_eq(trap, "uncaught-exception")
  assert_eq(
    link_trap(store, "(module (import \"a\" \"tag\" (tag (param i64))))"),
    "link-error",
  )
}

///|
test "host handles convert across instances within a store only" {
  let store = @moon-wasm-opt.InterpStore::new()
  let a = linked(store, "(module)")
  let b = linked(
    store,
    (
      #|(module (func (export "run") (param anyref) (result externref)
      #| local.get 0 extern.convert_any))
    ),
  )
  guard @moon-wasm-opt.invoke_export(b, "run", [a.any_reference("7")])
    is [Reference(r)] &&
    b.extern_reference("7") is Reference(s) else {
    fail("expected handles")
  }
  assert_true(physical_equal(r, s))
  let other = @moon-wasm-opt.InterpStore::new()
  let trap = try {
    other.register("a", a)
    ""
  } catch {
    e => e.code()
  }
  assert_eq(trap, "link-error")
}

///|
test "a function published before an initialization trap can read later passive data" {
  let store = @moon-wasm-opt.InterpStore::new()
  let a = linked(
    store,
    (
      #|(module (table (export "t") 1 funcref)
      #| (func (export "run") (result i32) i32.const 0 call_indirect (result i32)))
    ),
  )
  store.register("a", a)
  assert_eq(
    link_trap(
      store,
      (
        #|(module (import "a" "t" (table 1 funcref))
        #| (memory 1) (elem (i32.const 0) func $read)
        #| (data (i32.const 65536) "x") (data $passive "Z")
        #| (func $read (result i32)
        #|   i32.const 0 i32.const 0 i32.const 1 memory.init $passive
        #|   i32.const 0 i32.load8_u))
      ),
    ),
    "memory-out-of-bounds",
  )
  assert_true(@moon-wasm-opt.invoke_export(a, "run", []) is [Int32(90)])
}

///|
test "memory64 grow and address arithmetic reject unsigned wraparound" {
  let inst = linked(
    @moon-wasm-opt.InterpStore::new(),
    (
      #|(module (memory i64 1 2)
      #| (func (export "run") (result i64 i64) i64.const -1 memory.grow memory.size)
      #| (func (export "load") (result i32) i64.const -1 i32.load offset=1))
    ),
  )
  assert_true(
    @moon-wasm-opt.invoke_export(inst, "run", []) is [Int64(-1L), Int64(1L)],
  )
  let trap = try {
    ignore(@moon-wasm-opt.invoke_export(inst, "load", []))
    ""
  } catch {
    e => e.code()
  }
  assert_eq(trap, "memory-out-of-bounds")
}

///|
test "table64 grow uses i64 and indices are not truncated" {
  let inst = linked(
    @moon-wasm-opt.InterpStore::new(),
    (
      #|(module (table i64 1 2 funcref)
      #| (func (export "run") (result i64 i64) ref.null func i64.const 1 table.grow table.size)
      #| (func (export "read") (result funcref) i64.const 4294967296 table.get))
    ),
  )
  assert_true(
    @moon-wasm-opt.invoke_export(inst, "run", []) is [Int64(1L), Int64(2L)],
  )
  let trap = try {
    ignore(@moon-wasm-opt.invoke_export(inst, "read", []))
    ""
  } catch {
    e => e.code()
  }
  assert_eq(trap, "table-out-of-bounds")
}
