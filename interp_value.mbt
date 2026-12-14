///|
/// Values at the interpreter boundary. Floating-point variants carry IEEE bits.
pub(all) enum InterpValue {
  Int32(Int32)
  Int64(Int64)
  Float32(UInt32)
  Float64(UInt64)
  Vector128(UInt64, UInt64)
  Null
  I31(Int32)
  Reference(InterpRef)
}

///|
/// An opaque, identity-bearing reference. References belong to their store.
pub struct InterpRef {
  priv owner : Ref[Unit]
  priv kind : InterpRefKind
}

///|
priv enum InterpRefKind {
  Func(InterpFunction)
  Object(ValidationTypes, UInt32, Array[InterpValue])
  Exception(InterpTag, Array[InterpValue])
  Extern(InterpValue)
  HostExtern(String)
  HostAny(InterpRef)
}

///|
/// Execution failures are classified independently of diagnostic wording.
pub(all) suberror Trap {
  Unreachable
  IntegerDivideByZero
  IntegerOverflow
  InvalidConversionToInteger
  MemoryOutOfBounds
  TableOutOfBounds
  ArrayOutOfBounds
  NullReference
  IndirectCallTypeMismatch
  IndirectCallNull
  CastFailure
  UncaughtException
  FuelExhausted
  StackExhausted
  ResourceLimit
  LinkError(String)
  InvalidArgument(String)
  Unsupported(String)
}

///|
pub fn Trap::code(self : Trap) -> String {
  match self {
    Unreachable => "unreachable"
    IntegerDivideByZero => "integer-divide-by-zero"
    IntegerOverflow => "integer-overflow"
    InvalidConversionToInteger => "invalid-conversion-to-integer"
    MemoryOutOfBounds => "memory-out-of-bounds"
    TableOutOfBounds => "table-out-of-bounds"
    ArrayOutOfBounds => "array-out-of-bounds"
    NullReference => "null-reference"
    IndirectCallTypeMismatch => "indirect-call-type-mismatch"
    IndirectCallNull => "indirect-call-null"
    CastFailure => "cast-failure"
    UncaughtException => "uncaught-exception"
    FuelExhausted => "fuel-exhausted"
    StackExhausted => "stack-exhausted"
    ResourceLimit => "resource-limit"
    LinkError(_) => "link-error"
    InvalidArgument(_) => "invalid-argument"
    Unsupported(_) => "unsupported"
  }
}

///|
/// A host may provide imported functions and globals by module and field name.
pub(all) enum InterpImport {
  Function((Array[InterpValue]) -> Array[InterpValue] raise Trap)
  Global(InterpValue)
}

///|
pub(all) struct InterpLimits {
  fuel : UInt64
  call_depth : Int32
  max_memory_pages : Int32
  max_elements : Int32
}

///|
pub fn InterpLimits::default() -> InterpLimits {
  {
    fuel: 10000000UL,
    call_depth: 512,
    max_memory_pages: 1024,
    max_elements: 1048576,
  }
}

///|
fn interp_default(ty : ValType) -> InterpValue {
  match ty {
    I32 => Int32(0)
    I64 => Int64(0L)
    F32 => Float32(0U)
    F64 => Float64(0UL)
    V128 => Vector128(0UL, 0UL)
    _ => Null
  }
}

///|
fn InterpValue::i32(self : InterpValue) -> Int32 {
  match self {
    Int32(v) => v
    _ => 0
  }
}

///|
fn InterpValue::i64(self : InterpValue) -> Int64 {
  match self {
    Int64(v) => v
    _ => 0L
  }
}

///|
fn InterpValue::f32(self : InterpValue) -> Float {
  match self {
    Float32(v) => Float::reinterpret_from_uint(v)
    _ => 0.0F
  }
}

///|
fn InterpValue::f64(self : InterpValue) -> Double {
  match self {
    Float64(v) => v.reinterpret_as_double()
    _ => 0.0
  }
}

///|
fn interp_bool(v : Bool) -> InterpValue {
  Int32(if v { 1 } else { 0 })
}

///|
fn interp_ref_eq(a : InterpValue, b : InterpValue) -> Bool {
  match (a, b) {
    (Null, Null) => true
    (I31(x), I31(y)) => x == y
    (Reference(x), Reference(y)) => physical_equal(x, y)
    _ => false
  }
}
