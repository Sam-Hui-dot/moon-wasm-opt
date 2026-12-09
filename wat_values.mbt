///|
fn WatNode::word(self : WatNode) -> String raise WatError {
  guard self.form is Word(value) else { self.pos.fail("expected a token") }
  value
}

///|
fn WatNode::bytes(self : WatNode) -> Bytes raise WatError {
  guard self.form is Quoted(raw) else { self.pos.fail("expected a string") }
  raw
}

///|
fn WatNode::name(self : WatNode) -> String raise WatError {
  let raw = self.bytes()
  @utf8.decode(raw[:]) catch {
    _ => self.pos.fail("invalid UTF-8 name")
  }
}

///|
fn WatNode::list(self : WatNode) -> Array[WatNode] raise WatError {
  guard self.form is List(items) else {
    self.pos.fail("expected a parenthesized expression")
  }
  items
}

///|
fn WatNode::head(self : WatNode) -> String {
  match self.form {
    List(items) if items.get(0) is Some({ form: Word(head), .. }) => head
    _ => ""
  }
}

///|
priv struct WatCursor {
  items : Array[WatNode]
  pos : WatPos
  mut next : Int32
}

///|
fn WatCursor::new(items : Array[WatNode], pos : WatPos) -> WatCursor {
  { items, pos, next: 0, }
}

///|
fn WatCursor::peek(self : WatCursor) -> WatNode? {
  self.items.get(self.next)
}

///|
fn WatCursor::here(self : WatCursor) -> WatPos {
  match self.peek() {
    Some(node) => node.pos
    None => self.pos
  }
}

///|
fn WatCursor::take(self : WatCursor) -> WatNode raise WatError {
  guard self.peek() is Some(node) else {
    self.pos.fail("unexpected end of expression")
  }
  self.next += 1
  node
}

///|
fn WatCursor::take_word(self : WatCursor, word : String) -> Bool {
  if self.peek() is Some({ form: Word(actual), .. }) && actual == word {
    self.next += 1
    true
  } else {
    false
  }
}

///|
fn WatCursor::take_group(self : WatCursor, tag : String) -> WatCursor? {
  if self.peek() is Some(node) && node.head() == tag && node.form is List(items) {
    self.next += 1
    Some({ items, pos: node.pos, next: 1, })
  } else {
    None
  }
}

///|
fn WatCursor::id(self : WatCursor) -> WatNode? {
  if self.peek() is Some({ form: Word(word), .. } as node) &&
    word.has_prefix("$") {
    self.next += 1
    Some(node)
  } else {
    None
  }
}

///|
fn WatCursor::end(self : WatCursor) -> Unit raise WatError {
  if self.peek() is Some(node) {
    node.pos.fail("unexpected extra token")
  }
}

///|
fn wat_num_char(raw : Bytes, index : Int32) -> Int32 {
  match raw.get(index) {
    Some(b) => b.to_int()
    None => -1
  }
}

///|
fn wat_uint(
  raw : Bytes,
  start : Int32,
  end : Int32,
  radix : Int32,
  limit : UInt64,
  pos : WatPos,
) -> UInt64 raise WatError {
  let mut acc = 0UL
  let mut last_digit = false
  for i in start..<end {
    let b = raw[i].to_int()
    if b == 95 && last_digit {
      last_digit = false
      continue
    }
    let digit = wat_digit(b)
    guard digit >= 0 && digit < radix else {
      pos.fail("invalid integer literal")
    }
    let d = digit.to_uint64()
    let base = radix.to_uint64()
    guard d <= limit && acc <= (limit - d) / base else {
      pos.fail("integer literal out of range")
    }
    acc = acc * base + d
    last_digit = true
  }
  guard last_digit else { pos.fail("expected integer digits") }
  acc
}

///|
fn WatNode::int_bits(
  self : WatNode,
  width : Int32,
  signed : Bool,
) -> UInt64 raise WatError {
  let word = self.word()
  let raw = encode_utf8(word)
  let first = wat_num_char(raw, 0)
  let negative = first == 45
  let has_sign = negative || first == 43
  guard !has_sign || signed else {
    self.pos.fail("expected an unsigned integer")
  }
  let start = if has_sign { 1 } else { 0 }
  let hex = wat_num_char(raw, start) == 48 &&
    wat_num_char(raw, start + 1) == 120
  let limit = if negative {
    1UL << (width - 1)
  } else if has_sign {
    (1UL << (width - 1)) - 1UL
  } else if width == 64 {
    0xFFFF_FFFF_FFFF_FFFFUL
  } else {
    (1UL << width) - 1UL
  }
  let number = wat_uint(
    raw,
    start + (if hex { 2 } else { 0 }),
    raw.length(),
    if hex {
      16
    } else {
      10
    },
    limit,
    self.pos,
  )
  if negative {
    0UL - number
  } else {
    number
  }
}

///|
fn WatNode::u32(self : WatNode) -> UInt32 raise WatError {
  self.int_bits(32, false).to_uint()
}

///|
fn wat_index_ahead(cursor : WatCursor) -> Bool {
  match cursor.peek() {
    Some({ form: Word(word), .. }) => {
      let raw = encode_utf8(word)
      let first = wat_num_char(raw, 0)
      first == 36 || (first >= 48 && first <= 57)
    }
    _ => false
  }
}

///|
priv struct WatSignificand {
  value : @bigint.BigInt
  digits : Int32
  fractional : Int32
  next : Int32
}

///|
fn wat_significand(
  raw : Bytes,
  start : Int32,
  base : Int32,
  pos : WatPos,
) -> WatSignificand raise WatError {
  let radix = @bigint.BigInt::from_int(base)
  let mut value = @bigint.BigInt::from_int(0)
  let mut i = start
  let mut fractional = 0
  let mut digits = 0
  let mut before_dot = true
  let mut previous_digit = false
  let mut seen = false
  while i < raw.length() {
    let ch = raw[i].to_int()
    let digit = wat_digit(ch)
    if digit >= 0 && digit < base {
      value = value * radix + @bigint.BigInt::from_int(digit)
      if digits > 0 || digit != 0 {
        digits += 1
      }
      if !before_dot {
        fractional += 1
      }
      previous_digit = true
      seen = true
    } else if ch == 95 {
      let next = wat_digit(wat_num_char(raw, i + 1))
      guard previous_digit && next >= 0 && next < base else {
        pos.fail("misplaced digit separator")
      }
      previous_digit = false
    } else if ch == 46 && before_dot && seen {
      before_dot = false
      previous_digit = false
    } else {
      break
    }
    i += 1
  }
  guard seen else { pos.fail("expected floating-point digits") }
  { value, digits, fractional, next: i, }
}

///|
fn wat_exponent(
  raw : Bytes,
  start : Int32,
  pos : WatPos,
) -> Int32 raise WatError {
  let sign = wat_num_char(raw, start)
  let base = if sign == 45 || sign == 43 { start + 1 } else { start }
  let mut exp = 0
  let mut last = false
  // Values outside this range can only affect zero, underflow, or overflow
  // for a significand of the current token's length.
  let limit = 10000 + raw.length() * 4
  for i in base..<raw.length() {
    let ch = raw[i].to_int()
    if ch == 95 && last {
      last = false
      continue
    }
    let d = wat_digit(ch)
    guard d >= 0 && d < 10 else { pos.fail("invalid floating-point exponent") }
    if exp < limit {
      exp = (exp * 10 + d).min(limit)
    }
    last = true
  }
  guard last else { pos.fail("expected exponent digits") }
  if sign == 45 {
    -exp
  } else {
    exp
  }
}

///|
// Round the exact rational to the target IEEE-754 format, with ties to even.
fn wat_ieee(
  numerator : @bigint.BigInt,
  denominator : @bigint.BigInt,
  exponent2 : Int32,
  fraction : Int32,
  bias : Int32,
  pos : WatPos,
) -> UInt64 raise WatError {
  let mut exponent = numerator.bit_length() - denominator.bit_length()
  let below = if exponent >= 0 {
    numerator < denominator << exponent
  } else {
    numerator << -exponent < denominator
  }
  if below {
    exponent -= 1
  }
  exponent += exponent2
  guard exponent <= bias else {
    pos.fail("floating-point literal out of range")
  }
  let min_exp = 1 - bias
  let shift = exponent2 + fraction - exponent.max(min_exp)
  let (n, d) = if shift >= 0 {
    (numerator << shift, denominator)
  } else {
    (numerator, denominator << -shift)
  }
  let q = n / d
  let remainder = (n % d) << 1
  let mut mantissa = q.to_uint64()
  if remainder > d || (remainder == d && (mantissa & 1UL) != 0UL) {
    mantissa += 1UL
  }
  let hidden = 1UL << fraction
  if exponent < min_exp {
    return mantissa
  }
  if mantissa == hidden << 1 {
    mantissa = hidden
    exponent += 1
  }
  guard exponent <= bias else {
    pos.fail("floating-point literal out of range")
  }
  ((exponent + bias).to_uint64() << fraction) | (mantissa - hidden)
}

///|
fn WatNode::float_bits(self : WatNode, wide : Bool) -> UInt64 raise WatError {
  let raw = encode_utf8(self.word())
  let first = wat_num_char(raw, 0)
  let start = if first == 43 || first == 45 { 1 } else { 0 }
  let sign = if first == 45 { 1UL << (if wide { 63 } else { 31 }) } else { 0UL }
  let fraction = if wide { 52 } else { 23 }
  let bias = if wide { 1023 } else { 127 }
  let inf = (bias * 2 + 1).to_uint64() << fraction
  let special = @utf8.decode(raw[start:]) catch {
    _ => self.pos.fail("invalid floating-point literal")
  }
  if special == "inf" {
    return sign | inf
  }
  if special == "nan" {
    return sign | inf | (1UL << (fraction - 1))
  }
  if special.has_prefix("nan:0x") {
    let payload = wat_uint(
      raw,
      start + 6,
      raw.length(),
      16,
      (1UL << fraction) - 1UL,
      self.pos,
    )
    guard payload != 0UL else { self.pos.fail("NaN payload must be nonzero") }
    return sign | inf | payload
  }
  let hex = special.has_prefix("0x")
  let sig = wat_significand(
    raw,
    start + (if hex { 2 } else { 0 }),
    if hex {
      16
    } else {
      10
    },
    self.pos,
  )
  let e = if sig.next == raw.length() {
    0
  } else {
    let marker = wat_num_char(raw, sig.next)
    guard (if hex {
      marker == 112 || marker == 80
    } else {
      marker == 101 || marker == 69
    }) else {
      self.pos.fail("invalid floating-point suffix")
    }
    wat_exponent(raw, sig.next + 1, self.pos)
  }
  if sig.value.is_zero() {
    return sign
  }
  let one = @bigint.BigInt::from_int(1)
  if hex {
    let exponent = e - 4 * sig.fractional
    if sig.value.bit_length() + exponent < -1200 {
      return sign
    }
    return sign | wat_ieee(sig.value, one, exponent, fraction, bias, self.pos)
  }
  let exponent = e - sig.fractional
  if exponent + sig.digits < -400 {
    return sign
  }
  guard exponent + sig.digits <= 400 else {
    self.pos.fail("floating-point literal out of range")
  }
  let power = @bigint.BigInt::from_int(5).pow(
    @bigint.BigInt::from_int(exponent.abs()),
  )
  let (num, den) = if exponent >= 0 {
    (sig.value * power, one)
  } else {
    (sig.value, power)
  }
  sign | wat_ieee(num, den, exponent, fraction, bias, self.pos)
}
