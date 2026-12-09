(module
  (type $target_type (func (param i32) (result i32)))
  (type $closure (struct (field funcref)))
  (import "env" "effect" (func $effect (param i32) (result i32)))
  (tag $error (param i32))
  (elem declare func $target)
  (func $target (type $target_type) local.get 0 i32.const 3 i32.add)
  (global $a (ref $closure) (struct.new $closure (ref.func $target)))
  (global $b (ref $closure) (struct.new $closure (ref.func $target)))
  (func $dispatch (param (ref null $closure) i32) (result i32)
    local.get 1 local.get 0 struct.get $closure 0
    ref.cast (ref $target_type) call_ref $target_type)
  (func (export "success") (result i32) global.get $a i32.const 5 call $dispatch)
  (func (export "fault") (result i32) ref.null $closure i32.const 5 call $dispatch)
  (func (export "identity") (result i32)
    global.get $a global.get $a ref.eq
    global.get $a global.get $b ref.eq i32.sub)
  (func $keep (param i32 i32 i32) (result i32)
    local.get 0 local.get 2 i32.add)
  (func (export "effects") (param i32 i32) (result i32)
    local.get 0 i32.const 31 call $effect local.get 1 call $keep
    local.get 0 i32.const 7 local.get 1 call $keep i32.add
    local.get 0 i32.const 8 local.get 1 call $keep i32.add)
  (func $pair (result i32 i64)
    block $caught (result i32)
      try_table (result i32) (catch $error $caught)
        i32.const 47 throw $error end end
    i64.const 19)
  (func (export "discard") call $pair drop drop)
  (func (export "catch") (result i32)
    block $caught (result i32)
      try_table (result i32) (catch $error $caught)
        i32.const 47 throw $error end end))
