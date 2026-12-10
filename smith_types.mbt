///|
/// Instruction families used by the deterministic random Wasm generator.
pub(all) enum SmithProfile {
  Core
  Multivalue
  Gc
  Simd
}

///|
/// Bounds include the exported entry and all nested block, loop and if bodies.
/// Supported bounds are 1..64 functions and 0..16 levels of nesting.
pub(all) struct SmithConfig {
  max_functions : Int32
  max_depth : Int32
  profile : SmithProfile
}

///|
/// Defaults used by the CLI and the differential oracle.
pub fn smith_config(
  max_functions~ : Int32 = 8,
  max_depth~ : Int32 = 4,
  profile~ : SmithProfile = Core,
) -> SmithConfig {
  { max_functions, max_depth, profile, }
}

///|
priv struct SmithRandom {
  mut state : UInt64
}

///|
// SplitMix64 with explicit unsigned wrapping arithmetic.
fn SmithRandom::next(self : SmithRandom) -> UInt64 {
  self.state += 0x9e3779b97f4a7c15UL
  let z = self.state
  let z = (z ^ (z >> 30)) * 0xbf58476d1ce4e5b9UL
  let z = (z ^ (z >> 27)) * 0x94d049bb133111ebUL
  z ^ (z >> 31)
}

///|
fn SmithRandom::pick(self : SmithRandom, size : Int32) -> Int32 {
  (self.next() % size.to_uint64()).to_uint().reinterpret_as_int()
}

///|
fn SmithRandom::i32(self : SmithRandom) -> Instr {
  I32Const(self.next().to_uint().reinterpret_as_int())
}

///|
fn smith_type(comp : CompType) -> RecGroup {
  {
    explicit_rec: false,
    subtypes: [{ is_final: true, explicit_sub: false, supers: [], comp, }],
  }
}

///|
priv struct SmithGcTypes {
  parent : UInt32
  child : UInt32
  array : UInt32
  storage : StorageType
  recursive : Bool
}

///|
fn smith_gc_types(
  groups : Array[RecGroup],
  random : SmithRandom,
) -> SmithGcTypes {
  let parent = groups.length().reinterpret_as_uint()
  let child = parent + 1U
  let array = child + 1U
  let fields : Array[FieldType] = [
    { storage: Val(I32), mutable: true, },
    { storage: Val(I32), mutable: false, },
  ]
  groups.push({
    explicit_rec: false,
    subtypes: [
      { is_final: false, explicit_sub: true, supers: [], comp: Struct(fields), },
    ],
  })
  let child_fields = fields.copy()
  child_fields.push({ storage: I16, mutable: true, })
  let recursive = random.pick(2) == 0
  if recursive {
    child_fields.push({
      storage: Val(RefNull(Concrete(child))),
      mutable: false,
    })
  }
  groups.push({
    explicit_rec: recursive,
    subtypes: [
      {
        is_final: true,
        explicit_sub: true,
        supers: [parent],
        comp: Struct(child_fields),
      },
    ],
  })
  let storage : StorageType = match random.pick(3) {
    0 => I8
    1 => I16
    _ => Val(I32)
  }
  groups.push(smith_type(Array({ storage, mutable: true, })))
  { parent, child, array, storage, recursive, }
}
