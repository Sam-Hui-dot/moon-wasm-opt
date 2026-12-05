///|
test "unsigned LEB rejects exceeding byte counts and spare payload bits" {
  for sample in [b"\x80\x80\x80\x80\x80\x00", b"\xff\xff\xff\xff\x10"] {
    assert_true(
      (Ok(BinReader::new(sample).read_u32()) catch { e => Err(e) })
      is Err(InvalidBinary(_)),
    )
  }
  for
    sample in [
      b"\x80\x80\x80\x80\x80\x80\x80\x80\x80\x80\x00", b"\x80\x80\x80\x80\x80\x80\x80\x80\x80\x02",
    ] {
    assert_true(
      (Ok(BinReader::new(sample).read_u64()) catch { e => Err(e) })
      is Err(InvalidBinary(_)),
    )
  }
  assert_eq(BinReader::new(b"\xff\xff\xff\xff\x0f").read_u32(), 0xffffffffU)
  assert_eq(BinReader::new(b"\x80\x80\x80\x80\x00").read_u32(), 0U)
}

///|
test "signed LEB validates sign extension at all supported widths" {
  for
    sample in [
      b"\x80\x80\x80\x80\x80\x00", b"\x80\x80\x80\x80\x08", b"\xff\xff\xff\xff\x77",
    ] {
    assert_true(
      (Ok(BinReader::new(sample).read_i32()) catch { e => Err(e) })
      is Err(InvalidBinary(_)),
    )
  }
  for
    sample in [
      b"\x80\x80\x80\x80\x80\x80\x80\x80\x80\x80\x00", b"\x80\x80\x80\x80\x80\x80\x80\x80\x80\x01",
      b"\x80\x80\x80\x80\x80\x80\x80\x80\x80\x7e",
    ] {
    assert_true(
      (Ok(BinReader::new(sample).read_i64()) catch { e => Err(e) })
      is Err(InvalidBinary(_)),
    )
  }
  assert_eq(BinReader::new(b"\x80\x80\x80\x80\x78").read_i32(), -2147483648)
  assert_eq(BinReader::new(b"\xff\xff\xff\xff\x7f").read_i32(), -1)
  assert_eq(
    BinReader::new(b"\x80\x80\x80\x80\x80\x80\x80\x80\x80\x7f").read_i64(),
    -9223372036854775808L,
  )
  assert_eq(BinReader::new(b"\xff\xff\xff\xff\x0f").read_i33(), 4294967295L)
  assert_true(
    (Ok(BinReader::new(b"\x80\x80\x80\x80\x10").read_i33()) catch {
      e => Err(e)
    })
    is Err(InvalidBinary(_)),
  )
}

///|
test "Wasm names require well-formed UTF-8 and preserve a literal BOM" {
  for
    sample in [
      b"\x02\xc0\x80", // Overlong NUL
       b"\x03\xed\xa0\x80", // Surrogate
       b"\x04\xf4\x90\x80\x80", // Out of Unicode range
       b"\x02\xc2\x41", // Invalid continuation
       b"\x01\xe2", // Truncated UTF-8 sequence
       b"\xff\xff\xff\xff\x07", // Length would overflow addition to current position
    ] {
    assert_true(
      (Ok(BinReader::new(sample).read_name()) catch { e => Err(e) })
      is Err(InvalidBinary(_)),
    )
  }
  assert_eq(BinReader::new(b"\x04\xf0\x9f\x8c\x99").read_name(), "\u{1F319}")
  assert_eq(BinReader::new(b"\x04\xef\xbb\xbf\x78").read_name(), "\u{FEFF}x")
}

///|
test "memory argument decoding rejects reserved flag bits before masking" {
  for sample in [b"\x80\x01\x00", b"\x80\x02\x00", b"\xc0\x01\x00\x00"] {
    assert_true(
      (Ok(read_mem_arg(BinReader::new(sample))) catch { e => Err(e) })
      is Err(InvalidBinary(_)),
    )
  }
  assert_eq(read_mem_arg(BinReader::new(b"\x42\x01\x00")), {
    align: 2U,
    offset: 0UL,
    mem_idx: 1U,
  })
}
