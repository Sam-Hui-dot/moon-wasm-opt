///|
priv struct BinReader {
  data : Bytes
  mut pos : Int32
  end : Int32
}

///|
fn BinReader::new(data : Bytes) -> BinReader {
  { data, pos: 0, end: data.length(), }
}

///|
fn BinReader::slice(data : Bytes, start : Int32, end : Int32) -> BinReader {
  { data, pos: start, end, }
}

///|
fn BinReader::eof(self : BinReader) -> Bool {
  self.pos >= self.end
}

///|
fn BinReader::remaining(self : BinReader) -> Int32 {
  self.end - self.pos
}

///|
fn BinReader::peek_byte(self : BinReader) -> Byte raise WasmError {
  guard self.pos < self.end else {
    raise InvalidBinary("unexpected EOF at offset \{self.pos}")
  }
  self.data[self.pos]
}

///|
fn BinReader::read_byte(self : BinReader) -> Byte raise WasmError {
  guard self.pos < self.end else {
    raise InvalidBinary("unexpected EOF at offset \{self.pos}")
  }
  let b = self.data[self.pos]
  self.pos += 1
  b
}

///|
fn BinReader::read_bytes(
  self : BinReader,
  len : Int32,
) -> Bytes raise WasmError {
  guard len >= 0 && len <= self.remaining() else {
    raise InvalidBinary(
      "truncated slice of \{len} bytes at offset \{self.pos} (end=\{self.end})",
    )
  }
  let start = self.pos
  self.pos += len
  Bytes::makei(len, i => self.data[start + i])
}

///|
/// WebAssembly allows non-minimal LEB128 encodings within the declared width.
fn BinReader::read_leb(
  self : BinReader,
  width : Int32,
  signed : Bool,
) -> UInt64 raise WasmError {
  let start = self.pos
  let mut result = 0UL
  for shift = 0; shift < width; shift = shift + 7 {
    let byte = self.read_byte().to_int()
    let payload = byte & 0x7f
    let remaining = width - shift
    if remaining <= 7 {
      let valid_payload = if signed {
        let sign = 1 << (remaining - 1)
        payload < sign || payload >= 0x80 - sign
      } else {
        payload < 1 << remaining
      }
      if (byte & 0x80) != 0 || !valid_payload {
        raise InvalidBinary("invalid \{width}-bit LEB128 at offset \{start}")
      }
    }
    result = result | (payload.to_uint64() << shift)
    if (byte & 0x80) == 0 {
      if signed && (byte & 0x40) != 0 && shift + 7 < 64 {
        result = result | (0xffff_ffff_ffff_ffffUL << (shift + 7))
      }
      return result
    }
  }
  raise InvalidBinary("unterminated \{width}-bit LEB128 at offset \{start}")
}

///|
fn BinReader::read_u32(self : BinReader) -> UInt32 raise WasmError {
  self.read_leb(32, false).to_uint()
}

///|
fn BinReader::read_count(self : BinReader) -> Int32 raise WasmError {
  let offset = self.pos
  let count = self.read_u32()
  guard count <= self.remaining().reinterpret_as_uint() else {
    raise InvalidBinary(
      "vector count \{count} exceeds remaining bytes at offset \{offset}",
    )
  }
  count.reinterpret_as_int()
}

///|
fn BinReader::read_u64(self : BinReader) -> UInt64 raise WasmError {
  self.read_leb(64, false)
}

///|
fn BinReader::read_i32(self : BinReader) -> Int32 raise WasmError {
  self.read_leb(32, true).to_uint().reinterpret_as_int()
}

///|
fn BinReader::read_i33(self : BinReader) -> Int64 raise WasmError {
  self.read_leb(33, true).reinterpret_as_int64()
}

///|
fn BinReader::read_i64(self : BinReader) -> Int64 raise WasmError {
  self.read_leb(64, true).reinterpret_as_int64()
}

///|
fn BinReader::read_fixed_u32(self : BinReader) -> UInt32 raise WasmError {
  let b0 = self.read_byte().to_int().reinterpret_as_uint()
  let b1 = self.read_byte().to_int().reinterpret_as_uint()
  let b2 = self.read_byte().to_int().reinterpret_as_uint()
  let b3 = self.read_byte().to_int().reinterpret_as_uint()
  b0 | (b1 << 8) | (b2 << 16) | (b3 << 24)
}

///|
fn BinReader::read_fixed_u64(self : BinReader) -> UInt64 raise WasmError {
  let lo = self.read_fixed_u32().to_uint64()
  let hi = self.read_fixed_u32().to_uint64()
  lo | (hi << 32)
}

///|
fn BinReader::read_name(self : BinReader) -> String raise WasmError {
  let len = self.read_u32().reinterpret_as_int()
  let start = self.pos
  let bytes = self.read_bytes(len)
  @utf8.decode(bytes[:]) catch {
    _ => raise InvalidBinary("invalid UTF-8 name at offset \{start}")
  }
}

///|
priv struct BinWriter {
  buf : @buffer.Buffer?
  mut size : Int32
}

///|
fn BinWriter::new() -> BinWriter {
  { buf: Some(@buffer.Buffer()), size: 0, }
}

///|
fn BinWriter::sizer() -> BinWriter {
  { buf: None, size: 0, }
}

///|
fn BinWriter::child(self : BinWriter) -> BinWriter {
  if self.buf is None {
    BinWriter::sizer()
  } else {
    BinWriter::new()
  }
}

///|
fn BinWriter::length(self : BinWriter) -> Int32 {
  match self.buf {
    Some(buf) => buf.length()
    None => self.size
  }
}

///|
fn BinWriter::to_bytes(self : BinWriter) -> Bytes {
  guard self.buf is Some(buf) else { abort("size-only writer") }
  buf.to_bytes()
}

///|
fn BinWriter::write_byte(self : BinWriter, b : Byte) -> Unit {
  match self.buf {
    Some(buf) => buf.write_byte(b)
    None => self.size += 1
  }
}

///|
fn BinWriter::write_bytes(self : BinWriter, bs : Bytes) -> Unit {
  match self.buf {
    Some(buf) => buf.write_bytesview(bs[:])
    None => self.size += bs.length()
  }
}

///|
fn BinWriter::write_u32(self : BinWriter, v : UInt32) -> Unit {
  let mut x = v
  while true {
    let byte = (x & 0x7FU).reinterpret_as_int()
    x = x >> 7
    if x == 0U {
      self.write_byte(byte.to_byte())
      break
    } else {
      self.write_byte((byte | 0x80).to_byte())
    }
  }
}

///|
fn BinWriter::write_u64(self : BinWriter, v : UInt64) -> Unit {
  let mut x = v
  while true {
    let byte = (x & 0x7FUL).to_int()
    x = x >> 7
    if x == 0UL {
      self.write_byte(byte.to_byte())
      break
    } else {
      self.write_byte((byte | 0x80).to_byte())
    }
  }
}

///|
fn BinWriter::write_i32(self : BinWriter, v : Int32) -> Unit {
  let mut x = v
  while true {
    let byte = x & 0x7F
    x = x >> 7
    let done = (x == 0 && (byte & 0x40) == 0) || (x == -1 && (byte & 0x40) != 0)
    if done {
      self.write_byte(byte.to_byte())
      break
    } else {
      self.write_byte((byte | 0x80).to_byte())
    }
  }
}

///|
fn BinWriter::write_i64(self : BinWriter, v : Int64) -> Unit {
  let mut x = v
  while true {
    let byte = (x & 0x7FL).to_int()
    x = x >> 7
    let done = (x == 0L && (byte & 0x40) == 0) ||
      (x == -1L && (byte & 0x40) != 0)
    if done {
      self.write_byte(byte.to_byte())
      break
    } else {
      self.write_byte((byte | 0x80).to_byte())
    }
  }
}

///|
fn BinWriter::write_fixed_u32(self : BinWriter, v : UInt32) -> Unit {
  self.write_byte((v & 0xFFU).reinterpret_as_int().to_byte())
  self.write_byte(((v >> 8) & 0xFFU).reinterpret_as_int().to_byte())
  self.write_byte(((v >> 16) & 0xFFU).reinterpret_as_int().to_byte())
  self.write_byte(((v >> 24) & 0xFFU).reinterpret_as_int().to_byte())
}

///|
fn BinWriter::write_fixed_u64(self : BinWriter, v : UInt64) -> Unit {
  self.write_fixed_u32((v & 0xFFFF_FFFFUL).to_uint())
  self.write_fixed_u32((v >> 32).to_uint())
}

///|
fn encode_utf8(text : String) -> Bytes {
  let b = @buffer.Buffer()
  for ch in text {
    let cp = ch.to_int()
    if cp < 0x80 {
      b.write_byte(cp.to_byte())
    } else if cp < 0x800 {
      b.write_byte((0xC0 | (cp >> 6)).to_byte())
      b.write_byte((0x80 | (cp & 0x3F)).to_byte())
    } else if cp < 0x10000 {
      b.write_byte((0xE0 | (cp >> 12)).to_byte())
      b.write_byte((0x80 | ((cp >> 6) & 0x3F)).to_byte())
      b.write_byte((0x80 | (cp & 0x3F)).to_byte())
    } else {
      b.write_byte((0xF0 | (cp >> 18)).to_byte())
      b.write_byte((0x80 | ((cp >> 12) & 0x3F)).to_byte())
      b.write_byte((0x80 | ((cp >> 6) & 0x3F)).to_byte())
      b.write_byte((0x80 | (cp & 0x3F)).to_byte())
    }
  }
  b.to_bytes()
}

///|
fn BinWriter::write_name(self : BinWriter, text : String) -> Unit {
  let raw = encode_utf8(text)
  self.write_u32(raw.length().reinterpret_as_uint())
  self.write_bytes(raw)
}

///|
fn BinWriter::write_section(
  self : BinWriter,
  sec_id : Byte,
  payload : BinWriter,
) -> Unit {
  self.write_byte(sec_id)
  self.write_u32(payload.length().reinterpret_as_uint())
  match self.buf {
    Some(_) => self.write_bytes(payload.to_bytes())
    None => self.size += payload.length()
  }
}
