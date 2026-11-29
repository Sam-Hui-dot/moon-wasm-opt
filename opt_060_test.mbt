///|
test "v0.6.0: wasmgc-type-refine GUFA constant field propagation & non-trailing field pruning" {
  // Struct type 0: { field 0: imm i32 (always 42), field 1: imm i32 (varying, read), field 2: imm i32 (never read) }
  // Function 0: (param i32) (result i32) creates struct(42, p0, 99), reads field 0 + field 1
  let m : @moon-wasm-opt.WasmModule = {
    type_groups: [
      {
        explicit_rec: false,
        subtypes: [
          {
            is_final: true,
            explicit_sub: false,
            supers: [],
            comp: Struct([
              { storage: Val(I32), mutable: false, },
              { storage: Val(I32), mutable: false, },
              { storage: Val(I32), mutable: false, },
            ]),
          },
        ],
      },
      {
        explicit_rec: false,
        subtypes: [
          {
            is_final: true,
            explicit_sub: false,
            supers: [],
            comp: Func([I32], [I32]),
          },
        ],
      },
    ],
    imports: [],
    func_types: [1U],
    tables: [],
    memories: [],
    tags: [],
    globals: [],
    exports: [{ name: "f", kind: Func, idx: 0U, }],
    start_func: None,
    elements: [],
    has_data_count: false,
    codes: [
      {
        locals: [{ count: 1U, val_type: RefNull(Concrete(0U)), }],
        body: [
          I32Const(42),
          LocalGet(0U),
          I32Const(99),
          StructNew(0U),
          LocalTee(1U),
          StructGet(0U, 0U),
          LocalGet(1U),
          StructGet(0U, 1U),
          NumOp(b'\x6A'),
        ],
      },
    ],
    datas: [],
    custom_sections: [],
    module_name: "",
    func_names: Map([]),
  }
  let opt = @moon-wasm-opt.pass_wasmgc_type_refine(m)
  // Struct 0 should have pruned field 0 (constant-propagated) and field 2 (unread), leaving only 1 field (old field 1 -> new field 0)
  match opt.flat_types()[0].comp {
    Struct(fs) => assert_eq(fs.length(), 1)
    _ => fail("expected Struct")
  }
  // Body should contain I32Const(42) and remapped StructGet(0, 0)
  let body = opt.codes[0].body
  assert_true(body.contains(I32Const(42)))
  assert_true(body.contains(StructGet(0U, 0U)))
  // Round-trip encode/decode must succeed cleanly
  let raw = @moon-wasm-opt.encode_module(opt)
  let dec = @moon-wasm-opt.decode_module(raw)
  assert_eq(dec.codes.length(), 1)
}

///|
test "v0.6.0: wasmgc-type-refine internal non-null parameter refining & safety counterexample" {
  // Type 0: Struct { i32 }
  // Type 1: Func [RefNull(0)] -> [I32]
  // Type 2: Func [] -> [I32]
  // Func 0 (exported): creates StructNewDefault(0), calls internal Func 1 & Func 2
  // Func 1 (internal, param 0 not written, has RefAsNonNull): should refine param 0 to Ref(0) and drop RefAsNonNull!
  // Func 2 (internal, param 0 IS written via LocalSet): MUST NOT refine param 0!
  let m : @moon-wasm-opt.WasmModule = {
    type_groups: [
      {
        explicit_rec: false,
        subtypes: [
          {
            is_final: true,
            explicit_sub: false,
            supers: [],
            comp: Struct([{ storage: Val(I32), mutable: true, }]),
          },
        ],
      },
      {
        explicit_rec: false,
        subtypes: [
          {
            is_final: true,
            explicit_sub: false,
            supers: [],
            comp: Func([RefNull(Concrete(0U))], [I32]),
          },
        ],
      },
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
    func_types: [2U, 1U, 1U],
    tables: [],
    memories: [],
    tags: [],
    globals: [],
    exports: [{ name: "entry", kind: Func, idx: 0U, }],
    start_func: None,
    elements: [],
    has_data_count: false,
    codes: [
      {
        locals: [],
        body: [
          StructNewDefault(0U),
          Call(1U),
          StructNewDefault(0U),
          Call(2U),
          NumOp(b'\x6A'),
        ],
      },
      { locals: [], body: [LocalGet(0U), RefAsNonNull, StructGet(0U, 0U)], },
      {
        locals: [],
        body: [
          RefNull(Concrete(0U)),
          LocalSet(0U),
          LocalGet(0U),
          RefAsNonNull,
          StructGet(0U, 0U),
        ],
      },
    ],
    datas: [],
    custom_sections: [],
    module_name: "",
    func_names: Map([]),
  }
  let opt = @moon-wasm-opt.pass_wasmgc_type_refine(m)
  let fts = opt.flat_types()
  // Func 1 must have its parameter refined to Ref(Concrete(0)) and RefAsNonNull removed
  let f1_tid = opt.func_types[1].reinterpret_as_int()
  match fts[f1_tid].comp {
    Func(ps, _) => assert_eq(ps[0], Ref(Concrete(0U)))
    _ => fail("expected Func")
  }
  assert_true(!opt.codes[1].body.contains(RefAsNonNull))
  // Func 2 writes LocalSet(0), so its parameter MUST remain RefNull(Concrete(0))
  let f2_tid = opt.func_types[2].reinterpret_as_int()
  match fts[f2_tid].comp {
    Func(ps, _) => assert_eq(ps[0], RefNull(Concrete(0U)))
    _ => fail("expected Func")
  }
}

///|
test "v0.6.0: cse-v2 single-use local sinking and cost-gated expression hoisting" {
  let m : @moon-wasm-opt.WasmModule = {
    type_groups: [
      {
        explicit_rec: false,
        subtypes: [
          {
            is_final: true,
            explicit_sub: false,
            supers: [],
            comp: Func([I32, I32], [I32]),
          },
        ],
      },
    ],
    imports: [],
    func_types: [0U],
    tables: [],
    memories: [],
    tags: [],
    globals: [],
    exports: [{ name: "f", kind: Func, idx: 0U, }],
    start_func: None,
    elements: [],
    has_data_count: false,
    codes: [
      {
        locals: [{ count: 1U, val_type: I32, }],
        body: [
          // Single-use local 2: I32Const(123456); LocalSet(2); ...; LocalGet(2)
          I32Const(123456),
          LocalSet(2U),
          // 3 repeated occurrences of (p0 + p1) -> should hoist into a new temp local
          LocalGet(0U),
          LocalGet(1U),
          NumOp(b'\x6A'),
          LocalGet(0U),
          LocalGet(1U),
          NumOp(b'\x6A'),
          NumOp(b'\x6A'),
          LocalGet(0U),
          LocalGet(1U),
          NumOp(b'\x6A'),
          NumOp(b'\x6A'),
          LocalGet(2U),
          NumOp(b'\x6A'),
        ],
      },
    ],
    datas: [],
    custom_sections: [],
    module_name: "",
    func_names: Map([]),
  }
  let opt = @moon-wasm-opt.pass_cse_v2(m)
  // Local 2 sinked -> no LocalSet(2U) remains
  assert_true(!opt.codes[0].body.contains(LocalSet(2U)))
  // Repeated (p0 + p1) hoisted -> LocalTee(3U) introduced
  assert_true(opt.codes[0].body.contains(LocalTee(3U)))
  let raw_before = @moon-wasm-opt.encode_module(m)
  let raw_after = @moon-wasm-opt.encode_module(opt)
  assert_true(raw_after.length() < raw_before.length())
}

///|
test "v0.6.0: merge-similar-funcs and cold trap outlining reduce module size" {
  // Build 3 large identical functions differing only in 1 I32Const, each containing the same cold trap block
  fn make_body(tag : Int32) -> Array[@moon-wasm-opt.Instr] {
    [
      LocalGet(0U),
      I32Const(tag),
      NumOp(b'\x6A'),
      I32Const(17),
      NumOp(b'\x6C'),
      I32Const(31),
      NumOp(b'\x73'),
      LocalGet(0U),
      I32Const(5),
      NumOp(b'\x6B'),
      NumOp(b'\x6A'),
      I32Const(99),
      NumOp(b'\x71'),
      I32Const(11),
      NumOp(b'\x6A'),
      LocalGet(0U),
      NumOp(b'\x45'),
      If(
        Empty,
        [
          I32Const(100000),
          I32Const(200000),
          I32Const(300000),
          Drop,
          Drop,
          Drop,
          Unreachable,
        ],
        [],
      ),
    ]
  }
  let m : @moon-wasm-opt.WasmModule = {
    type_groups: [
      {
        explicit_rec: false,
        subtypes: [
          {
            is_final: true,
            explicit_sub: false,
            supers: [],
            comp: Func([I32], [I32]),
          },
        ],
      },
    ],
    imports: [],
    func_types: [0U, 0U, 0U],
    tables: [],
    memories: [],
    tags: [],
    globals: [],
    exports: [
      { name: "f0", kind: Func, idx: 0U, },
      { name: "f1", kind: Func, idx: 1U, },
      { name: "f2", kind: Func, idx: 2U, },
    ],
    start_func: None,
    elements: [],
    has_data_count: false,
    codes: [
      { locals: [], body: make_body(10), },
      { locals: [], body: make_body(20), },
      { locals: [], body: make_body(30), },
    ],
    datas: [],
    custom_sections: [],
    module_name: "",
    func_names: Map([]),
  }
  let before_len = @moon-wasm-opt.encode_module(m).length()
  let merged = @moon-wasm-opt.pass_merge_similar_funcs(m)
  assert_eq(merged.codes.length(), 4) // 3 tiny thunks + 1 shared parameterized helper
  let after_merge_len = @moon-wasm-opt.encode_module(merged).length()
  assert_true(after_merge_len < before_len)

  // Also test cold trap outlining directly on 3 identical trap sequences in the same module
  let outlined = @moon-wasm-opt.pass_outline(m)
  assert_eq(outlined.codes.length(), 4)
  assert_true(@moon-wasm-opt.encode_module(outlined).length() < before_len)
}
