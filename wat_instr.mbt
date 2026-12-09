///|
priv struct WatExpr {
  ctx : WatContext
  locals : WatIndex
  labels : Array[String]
  mut level : Int32
}

///|
fn WatExpr::new(ctx : WatContext) -> WatExpr {
  { ctx, locals: WatIndex::new("local"), labels: [], level: 0, }
}

///|
fn WatExpr::label(self : WatExpr, node : WatNode) -> UInt32 raise WatError {
  let word = node.word()
  if !word.has_prefix("$") {
    return node.u32()
  }
  for depth in 0..<self.labels.length() {
    if self.labels[self.labels.length() - 1 - depth] == word {
      return depth.reinterpret_as_uint()
    }
  }
  node.pos.fail("unknown label \{word}")
}

///|
fn wat_matching_label(c : WatCursor, expected : String) -> Unit raise WatError {
  if c.id() is Some(node) {
    guard node.word() == expected else {
      node.pos.fail("mismatched label, expected \{expected}")
    }
  }
}

///|
fn wat_optional_index(c : WatCursor, space : WatIndex) -> UInt32 raise WatError {
  if wat_index_ahead(c) {
    space.resolve(c.take())
  } else {
    0U
  }
}

///|
fn wat_index_pair(
  c : WatCursor,
  space : WatIndex,
) -> (UInt32, UInt32) raise WatError {
  if wat_index_ahead(c) {
    (space.resolve(c.take()), space.resolve(c.take()))
  } else {
    (0U, 0U)
  }
}

///|
fn wat_init_pair(
  c : WatCursor,
  first : WatIndex,
  second : WatIndex,
) -> (UInt32, UInt32) raise WatError {
  let node = c.take()
  if wat_index_ahead(c) {
    (second.resolve(c.take()), first.resolve(node))
  } else {
    (second.resolve(node), 0U)
  }
}

///|
fn wat_attribute(
  c : WatCursor,
  key : String,
  width : Int32,
) -> UInt64? raise WatError {
  if c.peek() is Some({ form: Word(word), pos, }) && word.has_prefix(key) {
    ignore(c.take())
    let value = @utf8.decode(encode_utf8(word)[key.length():]) catch {
      _ => pos.fail("invalid memory attribute")
    }
    let token : WatNode = { pos, form: Word(value), }
    return Some(token.int_bits(width, false))
  }
  None
}

///|
fn WatExpr::memarg(
  self : WatExpr,
  c : WatCursor,
  natural : UInt32,
  lane~ : Bool = false,
) -> MemArg raise WatError {
  let has_memory = if lane && wat_index_ahead(c) {
    match c.items.get(c.next + 1) {
      Some({ form: Word(next), .. }) => {
        let first = wat_num_char(encode_utf8(next), 0)
        next.has_prefix("offset=") ||
        next.has_prefix("align=") ||
        (first >= 48 && first <= 57)
      }
      _ => false
    }
  } else {
    !lane
  }
  let mem_idx = if has_memory {
    wat_optional_index(c, self.ctx.memories)
  } else {
    0U
  }
  let offset = wat_attribute(c, "offset=", 64).unwrap_or(0UL)
  let align = match wat_attribute(c, "align=", 32) {
    None => natural
    Some(n) => {
      guard n > 0UL && (n & (n - 1UL)) == 0UL else {
        c.pos.fail("alignment must be a positive power of two")
      }
      (63 - n.clz()).reinterpret_as_uint()
    }
  }
  { mem_idx, offset, align, }
}

///|
fn wat_lane(c : WatCursor, capacity : Int32) -> Byte raise WatError {
  let token = c.take()
  let n = token.u32()
  guard n < capacity.reinterpret_as_uint() else {
    token.pos.fail("SIMD lane index out of range")
  }
  n.reinterpret_as_int().to_byte()
}

///|
fn wat_vector(c : WatCursor) -> Bytes raise WatError {
  let shape = c.take()
  let (width, is_float) = match shape.word() {
    "i8x16" => (8, false)
    "i16x8" => (16, false)
    "i32x4" => (32, false)
    "i64x2" => (64, false)
    "f32x4" => (32, true)
    "f64x2" => (64, true)
    _ => shape.pos.fail("unknown v128.const lane shape")
  }
  let out = @buffer.Buffer()
  for _ in 0..<(128 / width) {
    let lane = c.take()
    let bits = if is_float {
      lane.float_bits(width == 64)
    } else {
      lane.int_bits(width, true)
    }
    for j in 0..<(width / 8) {
      out.write_byte(((bits >> (8 * j)) & 255UL).to_int().to_byte())
    }
  }
  out.to_bytes()
}

///|
fn WatExpr::simd_op(
  self : WatExpr,
  code : UInt32,
  c : WatCursor,
) -> Instr raise WatError {
  let idx = code.reinterpret_as_int()
  if code <= 11U || code == 92U || code == 93U {
    let natural = wat_simd_ops[code].align
    SimdMemOp(code, self.memarg(c, natural))
  } else if code == 12U {
    SimdV128Const(wat_vector(c))
  } else if code == 13U {
    let out = @buffer.Buffer()
    for _ in 0..<16 {
      out.write_byte(wat_lane(c, 32))
    }
    SimdShuffle(out.to_bytes())
  } else if code >= 84U && code <= 91U {
    let natural = wat_simd_ops[code].align
    let ma = self.memarg(c, natural, lane=true)
    SimdMemLaneOp(code, ma, wat_lane(c, 16 >> natural.reinterpret_as_int()))
  } else if code >= 21U && code <= 34U {
    let lanes = if idx <= 23 {
      16
    } else if idx <= 26 {
      8
    } else if idx <= 28 || idx == 31 || idx == 32 {
      4
    } else {
      2
    }
    SimdLaneOp(code, wat_lane(c, lanes))
  } else {
    SimdSimpleOp(code)
  }
}

///|
fn WatExpr::plain(
  self : WatExpr,
  opcode : WatNode,
  c : WatCursor,
) -> Instr raise WatError {
  let op = opcode.word()
  let ctx = self.ctx
  if wat_numeric_codes.get(op) is Some(code) {
    return NumOp(code)
  }
  if wat_memory_codes.get(op) is Some(code) {
    return MemOp(code, self.memarg(c, wat_memory_align(code)))
  }
  if wat_simd_codes.get(op) is Some(code) {
    return self.simd_op(code, c)
  }
  for i, name in wat_sat_names {
    if name == op {
      return MiscSatTrunc(i.reinterpret_as_uint())
    }
  }
  match op {
    "unreachable" => Unreachable
    "nop" => Nop
    "drop" => Drop
    "return" => Return
    "throw_ref" => ThrowRef
    "throw" => Throw(ctx.tags.resolve(c.take()))
    "select" =>
      if c.peek() is Some(node) && node.head() == "result" {
        let results = []
        while c.take_group("result") is Some(r) {
          ctx.bindings(r, false, results, [])
        }
        SelectTyped(results)
      } else {
        Select
      }
    "br" => Br(self.label(c.take()))
    "br_if" => BrIf(self.label(c.take()))
    "br_on_null" => BrOnNull(self.label(c.take()))
    "br_on_non_null" => BrOnNonNull(self.label(c.take()))
    "br_table" => {
      let labels = [self.label(c.take())]
      while wat_index_ahead(c) {
        labels.push(self.label(c.take()))
      }
      let last = labels.pop().unwrap()
      BrTable(labels, last)
    }
    "call" => Call(ctx.funcs.resolve(c.take()))
    "return_call" => ReturnCall(ctx.funcs.resolve(c.take()))
    "call_ref" => CallRef(ctx.types.resolve(c.take()))
    "return_call_ref" => ReturnCallRef(ctx.types.resolve(c.take()))
    "call_indirect" | "return_call_indirect" => {
      let table = wat_optional_index(c, ctx.tables)
      let sig = ctx.signature(c, true, false)
      let (ty, _) = ctx.type_use(sig, opcode.pos)
      if op == "call_indirect" {
        CallIndirect(ty, table)
      } else {
        ReturnCallIndirect(ty, table)
      }
    }
    "local.get" => LocalGet(self.locals.resolve(c.take()))
    "local.set" => LocalSet(self.locals.resolve(c.take()))
    "local.tee" => LocalTee(self.locals.resolve(c.take()))
    "global.get" => GlobalGet(ctx.globals.resolve(c.take()))
    "global.set" => GlobalSet(ctx.globals.resolve(c.take()))
    "i32.const" =>
      I32Const(c.take().int_bits(32, true).to_uint().reinterpret_as_int())
    "i64.const" => I64Const(c.take().int_bits(64, true).reinterpret_as_int64())
    "f32.const" => F32Const(c.take().float_bits(false).to_uint())
    "f64.const" => F64Const(c.take().float_bits(true))
    "memory.size" => MemorySize(wat_optional_index(c, ctx.memories))
    "memory.grow" => MemoryGrow(wat_optional_index(c, ctx.memories))
    "memory.fill" => MemoryFill(wat_optional_index(c, ctx.memories))
    "memory.copy" => {
      let (dst, src) = wat_index_pair(c, ctx.memories)
      MemoryCopy(dst, src)
    }
    "memory.init" => {
      let (seg, mem) = wat_init_pair(c, ctx.memories, ctx.datas)
      ctx.data_count = true
      MemoryInit(seg, mem)
    }
    "data.drop" => {
      ctx.data_count = true
      DataDrop(ctx.datas.resolve(c.take()))
    }
    "table.get" => TableGet(wat_optional_index(c, ctx.tables))
    "table.set" => TableSet(wat_optional_index(c, ctx.tables))
    "table.size" => TableSize(wat_optional_index(c, ctx.tables))
    "table.grow" => TableGrow(wat_optional_index(c, ctx.tables))
    "table.fill" => TableFill(wat_optional_index(c, ctx.tables))
    "table.copy" => {
      let (dst, src) = wat_index_pair(c, ctx.tables)
      TableCopy(dst, src)
    }
    "table.init" => {
      let (seg, table) = wat_init_pair(c, ctx.tables, ctx.elems)
      TableInit(seg, table)
    }
    "elem.drop" => ElemDrop(ctx.elems.resolve(c.take()))
    "ref.func" => RefFunc(ctx.funcs.resolve(c.take()))
    "ref.null" => RefNull(ctx.heap(c.take()))
    "ref.is_null" => RefIsNull
    "ref.eq" => RefEq
    "ref.as_non_null" => RefAsNonNull
    "ref.i31" => RefI31
    "i31.get_s" => I31GetS
    "i31.get_u" => I31GetU
    "extern.convert_any" => ExternConvertAny
    "any.convert_extern" => AnyConvertExtern
    "ref.test" | "ref.cast" => {
      let token = c.take()
      let ty = ctx.ref_value(token)
      guard validation_ref(ty) is Some((nullable, heap)) else {
        token.pos.fail("expected reference")
      }
      if op == "ref.test" {
        if nullable {
          RefTestNull(heap)
        } else {
          RefTest(heap)
        }
      } else if nullable {
        RefCastNull(heap)
      } else {
        RefCast(heap)
      }
    }
    "br_on_cast" | "br_on_cast_fail" => {
      let label = self.label(c.take())
      let first = ctx.ref_value(c.take())
      let second = ctx.ref_value(c.take())
      guard validation_ref(first) is Some((n1, h1)) &&
        validation_ref(second) is Some((n2, h2)) else {
        opcode.pos.fail("expected two reference types")
      }
      let flags = ((if n1 { 1 } else { 0 }) | (if n2 { 2 } else { 0 })).to_byte()
      if op == "br_on_cast" {
        BrOnCast(flags, label, h1, h2)
      } else {
        BrOnCastFail(flags, label, h1, h2)
      }
    }
    "struct.new" => StructNew(ctx.types.resolve(c.take()))
    "struct.new_default" => StructNewDefault(ctx.types.resolve(c.take()))
    "struct.get" | "struct.get_s" | "struct.get_u" | "struct.set" => {
      let ty = ctx.types.resolve(c.take())
      let node = c.take()
      let field = match ctx.fields.get(ty) {
        Some(fields) => fields.resolve(node)
        None => node.u32()
      }
      match op {
        "struct.get" => StructGet(ty, field)
        "struct.get_s" => StructGetS(ty, field)
        "struct.get_u" => StructGetU(ty, field)
        _ => StructSet(ty, field)
      }
    }
    "array.new" => ArrayNew(ctx.types.resolve(c.take()))
    "array.new_default" => ArrayNewDefault(ctx.types.resolve(c.take()))
    "array.new_fixed" =>
      ArrayNewFixed(ctx.types.resolve(c.take()), c.take().u32())
    "array.new_data" | "array.init_data" => {
      let ty = ctx.types.resolve(c.take())
      let seg = ctx.datas.resolve(c.take())
      ctx.data_count = true
      if op == "array.new_data" {
        ArrayNewData(ty, seg)
      } else {
        ArrayInitData(ty, seg)
      }
    }
    "array.new_elem" =>
      ArrayNewElem(ctx.types.resolve(c.take()), ctx.elems.resolve(c.take()))
    "array.init_elem" =>
      ArrayInitElem(ctx.types.resolve(c.take()), ctx.elems.resolve(c.take()))
    "array.get" => ArrayGet(ctx.types.resolve(c.take()))
    "array.get_s" => ArrayGetS(ctx.types.resolve(c.take()))
    "array.get_u" => ArrayGetU(ctx.types.resolve(c.take()))
    "array.set" => ArraySet(ctx.types.resolve(c.take()))
    "array.len" => ArrayLen
    "array.fill" => ArrayFill(ctx.types.resolve(c.take()))
    "array.copy" =>
      ArrayCopy(ctx.types.resolve(c.take()), ctx.types.resolve(c.take()))
    _ => opcode.pos.fail("unknown instruction \{op}")
  }
}

///|
fn WatExpr::catches(
  self : WatExpr,
  c : WatCursor,
) -> Array[CatchClause] raise WatError {
  let out = []
  while c.peek() is Some(node) {
    let head = node.head()
    guard head == "catch" ||
      head == "catch_ref" ||
      head == "catch_all" ||
      head == "catch_all_ref" else {
      break
    }
    ignore(c.take())
    let clause = { items: node.list(), pos: node.pos, next: 1, }
    let item : CatchClause = match head {
      "catch" =>
        Catch(self.ctx.tags.resolve(clause.take()), self.label(clause.take()))
      "catch_ref" =>
        CatchRef(
          self.ctx.tags.resolve(clause.take()),
          self.label(clause.take()),
        )
      "catch_all" => CatchAll(self.label(clause.take()))
      _ => CatchAllRef(self.label(clause.take()))
    }
    clause.end()
    out.push(item)
  }
  out
}

///|
fn WatExpr::control(
  self : WatExpr,
  op : String,
  c : WatCursor,
  out : Array[Instr],
  folded : Bool,
) -> Unit raise WatError {
  let label = match c.id() {
    Some(node) => node.word()
    None => ""
  }
  let ty = self.ctx.block_signature(c)
  let catches = if op == "try_table" { self.catches(c) } else { [] }
  if folded && op == "if" {
    while c.peek() is Some(node) && node.head() != "then" {
      guard node.form is List(_) else {
        node.pos.fail("expected folded if operand")
      }
      self.one(c, out)
    }
  }
  self.labels.push(label)
  let mut otherwise = []
  let body = if folded && op == "if" {
    guard c.take_group("then") is Some(yes) else {
      c.here().fail("expected (then ...)")
    }
    let body = self.instructions(yes)
    if c.take_group("else") is Some(no) {
      otherwise = self.instructions(no)
    }
    c.end()
    body
  } else if folded {
    self.instructions(c)
  } else {
    let body = self.sequence(c, true)
    if op == "if" && c.take_word("else") {
      wat_matching_label(c, label)
      otherwise = self.sequence(c, true)
    }
    guard c.take_word("end") else { c.here().fail("expected end") }
    wat_matching_label(c, label)
    body
  }
  ignore(self.labels.pop())
  let instr : Instr = match op {
    "block" => Block(ty, body)
    "loop" => Loop(ty, body)
    "if" => If(ty, body, otherwise)
    _ => TryTable(ty, catches, body)
  }
  out.push(instr)
}

///|
fn WatExpr::one(
  self : WatExpr,
  parent : WatCursor,
  out : Array[Instr],
) -> Unit raise WatError {
  let node = parent.take()
  guard self.level < 384 else {
    node.pos.fail("instruction nesting exceeds 384 levels")
  }
  self.level += 1
  if node.form is List(items) {
    let c = WatCursor::new(items, node.pos)
    let opcode = c.take()
    let op = opcode.word()
    match op {
      "block" | "loop" | "if" | "try_table" => self.control(op, c, out, true)
      _ => {
        let instr = self.plain(opcode, c)
        while c.peek() is Some(next) {
          guard next.form is List(_) else {
            next.pos.fail("expected folded operand")
          }
          self.one(c, out)
        }
        out.push(instr)
      }
    }
  } else {
    let op = node.word()
    match op {
      "block" | "loop" | "if" | "try_table" =>
        self.control(op, parent, out, false)
      _ => out.push(self.plain(node, parent))
    }
  }
  self.level -= 1
}

///|
fn WatExpr::sequence(
  self : WatExpr,
  c : WatCursor,
  stop_at_end : Bool,
) -> Array[Instr] raise WatError {
  let out = []
  while c.peek() is Some(node) {
    if stop_at_end && (node.form is Word("end") || node.form is Word("else")) {
      break
    }
    self.one(c, out)
  }
  out
}

///|
fn WatExpr::instructions(
  self : WatExpr,
  c : WatCursor,
) -> Array[Instr] raise WatError {
  self.sequence(c, false)
}
