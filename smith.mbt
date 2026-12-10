///|
/// Generate an import-free module with a single `run(i32)` export.
/// The result is i32, i64, f32, f64, or (i32, i64) for the multivalue profile.
/// Some seeds test an input-dependent integer division trap. Every call resets
/// its private mutable global before using it, even after a previous trap.
pub fn generate_test_module(
  seed : UInt64,
  config~ : SmithConfig = smith_config(),
) -> WasmModule raise WasmError {
  guard config.max_functions >= 1 && config.max_functions <= 64 else {
    raise InvalidInput("smith max_functions must be in 1..64")
  }
  guard config.max_depth >= 0 && config.max_depth <= 16 else {
    raise InvalidInput("smith max_depth must be in 0..16")
  }
  let random : SmithRandom = { state: seed, }
  let scalar = match random.pick(4) {
    0 => I32
    1 => I64
    2 => F32
    _ => F64
  }
  let results = if config.profile is Multivalue { [I32, I64] } else { [scalar] }
  let groups = [smith_type(Func([I32], results))]
  let mod = blank_module(groups)
  let pair_type = if config.profile is Multivalue {
    groups.push(smith_type(Func([], [I32, I64])))
    Some(1U)
  } else {
    None
  }
  let gc_types = if config.profile is Gc {
    Some(smith_gc_types(groups, random))
  } else {
    None
  }
  mod.globals.append([
    { global_type: { val_type: I32, mutable: true, }, init: [I32Const(0)], },
    { global_type: { val_type: I32, mutable: false, }, init: [random.i32()], },
  ])
  mod.exports.push({ name: "run", kind: Func, idx: 0U, })

  let locals : Array[LocalGroup] = [{ count: 3U, val_type: I32, }]
  let body : Array[Instr] = [
    LocalGet(0U),
    GlobalSet(0U),
    GlobalGet(1U),
    LocalSet(1U),
  ]
  smith_i32_expr(random, body, 3, 4)
  body.push(LocalSet(3U))
  smith_i32_expr(random, body, 3, 4)
  body.push(LocalSet(1U))
  smith_control(random, body, config.max_depth, pair_type)

  mod.func_types.push(0U)
  mod.codes.push({ locals: [], body: [], })
  let helpers = random.pick(config.max_functions)
  if helpers > 0 {
    smith_add_helpers(mod, random, helpers)
    // Each call chain only goes to lower-index helpers.
    body.append([
      LocalGet(1U),
      Call(helpers.reinterpret_as_uint()),
      LocalSet(1U),
      LocalGet(1U),
      LocalGet(0U),
      I32Const(helpers),
      NumOp(b'\x70'),
      CallIndirect(mod.func_types[1], 0U),
      LocalGet(1U),
      NumOp(b'\x73'),
      LocalSet(1U),
    ])
  }
  if gc_types is Some(types) {
    locals.append([
      { count: 1U, val_type: RefNull(Concrete(types.child)), },
      { count: 1U, val_type: RefNull(Concrete(types.array)), },
    ])
    smith_gc_expr(random, body, types, config.max_depth)
  }
  if config.profile is Simd {
    smith_simd_expr(random, body)
  }
  if pair_type is Some(_) {
    smith_i32_expr(random, body, 2, 4)
    smith_result(random, body, I64, config.max_depth)
  } else {
    smith_result(random, body, scalar, config.max_depth)
  }
  mod.codes[0] = { locals, body, }
  mod
}

///|
fn smith_add_helpers(
  mod : WasmModule,
  random : SmithRandom,
  count : Int32,
) -> Unit {
  let helper_type = mod.total_type_count()
  mod.type_groups.push(smith_type(Func([I32], [I32])))
  let indices : Array[UInt32] = []
  for idx in 1..<=count {
    let body : Array[Instr] = [LocalGet(0U), LocalSet(1U)]
    smith_i32_expr(random, body, 2, 4)
    body.append([LocalGet(0U), NumOp(b'\x73')])
    if idx > 1 && random.pick(2) == 0 {
      body.push(Call((idx - 1).reinterpret_as_uint()))
    }
    mod.func_types.push(helper_type)
    mod.codes.push({ locals: [{ count: 3U, val_type: I32, }], body, })
    indices.push(idx.reinterpret_as_uint())
  }
  let size = count.to_uint64()
  mod.tables.push({
    elem_type: ShortRef(b'\x70'),
    limits: { flags: b'\x01', min: size, max: Some(size), },
    init_expr: None,
  })
  mod.elements.push({
    flags: 0U,
    table_idx: 0U,
    offset: Some([I32Const(0)]),
    elem_kind: b'\x00',
    ref_type: None,
    func_indices: indices,
    init_exprs: [],
  })
}

///|
/// Encode the deterministic module for the given seed and configuration.
pub fn generate_test_wasm_bytes(
  seed : UInt64,
  config~ : SmithConfig = smith_config(),
) -> Bytes raise WasmError {
  encode_module(generate_test_module(seed, config~))
}
