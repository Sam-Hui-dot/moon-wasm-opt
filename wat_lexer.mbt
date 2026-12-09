///|
#derive(Debug, Eq)
pub(all) suberror WatError {
  WatSyntax(Int32, Int32, String)
}

///|
priv struct WatPos {
  line : Int32
  column : Int32
}

///|
fn[A] WatPos::fail(self : WatPos, message : String) -> A raise WatError {
  raise WatSyntax(self.line, self.column, message)
}

///|
priv enum WatForm {
  Word(String)
  Quoted(Bytes)
  List(Array[WatNode])
}

///|
priv struct WatNode {
  pos : WatPos
  form : WatForm
}

///|
priv struct WatScan {
  bytes : Bytes
  mut next : Int32
  mut line : Int32
  mut col : Int32
}

///|
fn WatScan::pos(self : WatScan) -> WatPos {
  { line: self.line, column: self.col, }
}

///|
fn WatScan::peek(self : WatScan, offset~ : Int32 = 0) -> Int32 {
  match self.bytes.get(self.next + offset) {
    Some(b) => b.to_int()
    None => -1
  }
}

///|
fn WatScan::take(self : WatScan) -> Int32 {
  let b = self.peek()
  if b < 0 {
    return b
  }
  let prev_cr = self.next > 0 && self.bytes[self.next - 1] == b'\r'
  self.next += 1
  if b == 13 || (b == 10 && !prev_cr) {
    self.line += 1
    self.col = 1
  } else if b != 10 && (b & 0xC0) != 0x80 {
    self.col += 1
  }
  b
}

///|
fn wat_digit(b : Int32) -> Int32 {
  if b >= 48 && b <= 57 {
    b - 48
  } else if b >= 65 && b <= 70 {
    b - 55
  } else if b >= 97 && b <= 102 {
    b - 87
  } else {
    -1
  }
}

///|
fn wat_id_char(b : Int32) -> Bool {
  (b >= 48 && b <= 57) ||
  (b >= 65 && b <= 90) ||
  (b >= 97 && b <= 122) ||
  (match b {
    33
    | 35
    | 36
    | 37
    | 38
    | 39
    | 42
    | 43
    | 45
    | 46
    | 47
    | 58
    | 60
    | 61
    | 62
    | 63
    | 64
    | 92
    | 94
    | 95
    | 96
    | 124
    | 126 => true
    _ => false
  })
}

///|
fn wat_space(b : Int32) -> Bool {
  b == 9 || b == 10 || b == 13 || b == 32
}

///|
fn WatScan::space(self : WatScan) -> Unit raise WatError {
  while true {
    let b = self.peek()
    let n = self.peek(offset=1)
    if wat_space(b) {
      ignore(self.take())
    } else if b == 59 && n == 59 {
      while self.peek() >= 0 && self.peek() != 10 && self.peek() != 13 {
        ignore(self.take())
      }
    } else if b == 40 && n == 59 {
      let pos = self.pos()
      ignore(self.take())
      ignore(self.take())
      let mut depth = 1
      while depth > 0 {
        let c = self.take()
        guard c >= 0 else { pos.fail("unclosed block comment") }
        if c == 40 && self.peek() == 59 {
          ignore(self.take())
          depth += 1
        } else if c == 59 && self.peek() == 41 {
          ignore(self.take())
          depth -= 1
        }
      }
    } else {
      return
    }
  }
}

///|
fn WatScan::unicode_escape(
  self : WatScan,
  pos : WatPos,
) -> Bytes raise WatError {
  guard self.take() == 123 else {
    pos.fail("expected '{' after Unicode escape")
  }
  let mut value = 0
  let mut has_digit = false
  let mut separator = false
  while self.peek() != 125 {
    let ch = self.take()
    if ch == 95 && has_digit && !separator {
      separator = true
    } else {
      let n = wat_digit(ch)
      guard n >= 0 && value <= 0x10FFFF / 16 else {
        pos.fail("invalid Unicode escape")
      }
      value = value * 16 + n
      has_digit = true
      separator = false
    }
  }
  ignore(self.take())
  guard has_digit &&
    !separator &&
    value <= 0x10FFFF &&
    (value < 0xD800 || value > 0xDFFF) else {
    pos.fail("invalid Unicode scalar escape")
  }
  encode_utf8(value.unsafe_to_char().to_string())
}

///|
fn WatScan::quoted(self : WatScan) -> Bytes raise WatError {
  let start = self.pos()
  ignore(self.take())
  let out = @buffer.Buffer()
  while true {
    let pos = self.pos()
    let ch = self.take()
    if ch == 34 {
      return out.to_bytes()
    }
    guard ch >= 0 else { start.fail("unclosed string") }
    if ch == 92 {
      let e = self.take()
      match e {
        116 => out.write_byte(b'\t')
        110 => out.write_byte(b'\n')
        114 => out.write_byte(b'\r')
        34 | 39 | 92 => out.write_byte(e.to_byte())
        117 => {
          let raw = self.unicode_escape(pos)
          out.write_bytesview(raw[:])
        }
        _ => {
          let a = wat_digit(e)
          let b = wat_digit(self.take())
          guard a >= 0 && b >= 0 else { pos.fail("invalid string escape") }
          out.write_byte((a * 16 + b).to_byte())
        }
      }
    } else {
      guard ch >= 32 && ch != 127 else {
        pos.fail("control character in string")
      }
      out.write_byte(ch.to_byte())
    }
  }
  out.to_bytes()
}

///|
priv struct WatTreeFrame {
  pos : WatPos
  items : Array[WatNode]
  annotation : Bool
}

///|
fn wat_lex(bytes : Bytes) -> (Array[WatNode], WatPos) raise WatError {
  let _ = @utf8.decode(bytes[:]) catch {
    _ => raise WatSyntax(1, 1, "invalid source UTF-8")
  }
  let scan : WatScan = { bytes, next: 0, line: 1, col: 1, }
  let frames : Array[WatTreeFrame] = [
    { pos: scan.pos(), items: [], annotation: false, },
  ]
  while true {
    scan.space()
    let pos = scan.pos()
    let frame = frames[frames.length() - 1]
    let b = scan.peek()
    match b {
      -1 => {
        guard frames.length() == 1 else {
          frame.pos.fail("unclosed parenthesis")
        }
        return (frame.items, pos)
      }
      40 => {
        ignore(scan.take())
        let mut annotation = frame.annotation || scan.peek() == 64
        let items = []
        if !frame.annotation && scan.peek() == 64 {
          ignore(scan.take())
          if scan.peek() == 34 {
            let id = scan.quoted()
            guard !id.is_empty() else { pos.fail("empty annotation name") }
            let _ = @utf8.decode(id[:]) catch {
              _ => pos.fail("invalid UTF-8 annotation name")
            }
          } else {
            let start = scan.next
            while wat_id_char(scan.peek()) {
              ignore(scan.take())
            }
            guard scan.next > start else { pos.fail("empty annotation name") }
            if !frame.annotation &&
              scan.next - start == 6 &&
              bytes[start:scan.next].to_owned() == b"custom" {
              annotation = false
              items.push({ pos, form: Word("@custom"), })
            }
          }
        }
        guard frames.length() < 512 else {
          pos.fail("WAT nesting exceeds 511 levels")
        }
        frames.push({ pos, items, annotation, })
      }
      41 => {
        guard frames.length() > 1 else { pos.fail("unexpected ')'") }
        ignore(scan.take())
        ignore(frames.pop())
        if !frame.annotation {
          frames[frames.length() - 1].items.push({
            pos: frame.pos,
            form: List(frame.items),
          })
        }
      }
      34 => {
        let raw = scan.quoted()
        guard frame.annotation ||
          (!wat_id_char(scan.peek()) && scan.peek() != 34) else {
          pos.fail("reserved token adjacent to string")
        }
        frame.items.push({ pos, form: Quoted(raw), })
      }
      _ => {
        let start = scan.next
        while wat_id_char(scan.peek()) {
          ignore(scan.take())
        }
        if scan.next == start {
          if frame.annotation &&
            (b == 44 || b == 59 || b == 91 || b == 93 || b == 123 || b == 125) {
            ignore(scan.take())
            continue
          }
          pos.fail("illegal character in WAT")
        }
        let word = @utf8.decode(bytes[start:scan.next]) catch {
          _ => pos.fail("invalid UTF-8 token")
        }
        if word == "$" && scan.peek() == 34 {
          let raw = scan.quoted()
          let id = @utf8.decode(raw[:]) catch {
            _ => pos.fail("invalid UTF-8 identifier")
          }
          guard !id.is_empty() else { pos.fail("empty identifier") }
          guard !wat_id_char(scan.peek()) && scan.peek() != 34 else {
            pos.fail("reserved token adjacent to identifier")
          }
          frame.items.push({ pos, form: Word("$" + id), })
        } else {
          guard frame.annotation || scan.peek() != 34 else {
            pos.fail("reserved token adjacent to string")
          }
          guard frame.annotation || word != "$" else {
            pos.fail("empty identifier")
          }
          frame.items.push({ pos, form: Word(word), })
        }
      }
    }
  }
  ([], scan.pos())
}
