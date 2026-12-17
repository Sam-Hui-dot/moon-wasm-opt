///|
fn imported_mem_count(mod : WasmModule) -> UInt32 {
  let mut count = 0U
  for imp in mod.imports {
    match imp.desc {
      Mem(_) => count += 1U
      _ => ()
    }
  }
  count
}

///|
fn instrs_have_data_refs(instrs : Array[Instr]) -> Bool {
  for ins in instrs {
    match ins {
      MemoryInit(_, _)
      | DataDrop(_)
      | ArrayNewData(_, _)
      | ArrayInitData(_, _) => return true
      Block(_, b) | Loop(_, b) | TryTable(_, _, b) =>
        if instrs_have_data_refs(b) {
          return true
        }
      If(_, t, e) =>
        if instrs_have_data_refs(t) || instrs_have_data_refs(e) {
          return true
        }
      _ => ()
    }
  }
  false
}

///|
fn module_has_data_refs(mod : WasmModule) -> Bool {
  for fb in mod.codes {
    if instrs_have_data_refs(fb.body) {
      return true
    }
  }
  false
}

///|
fn parse_const_mem_offset(offset : Array[Instr]?) -> (Bool, UInt64)? {
  match offset {
    Some(expr) =>
      if expr.length() == 1 {
        match expr[0] {
          I32Const(v) => Some((false, v.reinterpret_as_uint().to_uint64()))
          I64Const(v) => Some((true, v.reinterpret_as_uint64()))
          _ => None
        }
      } else {
        None
      }
    None => None
  }
}

///|
fn make_const_mem_offset(is_i64 : Bool, off : UInt64) -> Array[Instr] {
  if is_i64 {
    [I64Const(off.reinterpret_as_int64())]
  } else {
    [I32Const(off.to_uint().reinterpret_as_int())]
  }
}

///|
fn slice_bytes(src : Bytes, start : Int32, end : Int32) -> Bytes {
  let len = end - start
  if len <= 0 {
    b""
  } else {
    Bytes::makei(len, i => src[start + i])
  }
}

///|
fn encode_data_segment_size(ds : DataSegment) -> Int32 {
  let w = BinWriter::new()
  w.write_u32(ds.flags)
  if ds.flags == 2U {
    w.write_u32(ds.mem_idx)
  }
  match ds.offset {
    Some(expr) => write_expr(w, expr)
    None => ()
  }
  w.write_u32(ds.data.length().reinterpret_as_uint())
  w.write_bytes(ds.data)
  w.to_bytes().length()
}

///|
fn split_active_zero_runs(
  flags : UInt32,
  mem_idx : UInt32,
  is_i64 : Bool,
  base_off : UInt64,
  data : Bytes,
  min_zero_run : Int32,
) -> Array[DataSegment] {
  let n = data.length()
  let pieces : Array[DataSegment] = []
  let mut seg_start = 0
  let mut i = 0
  while i < n {
    if data[i] == b'\x00' {
      let z_start = i
      while i < n && data[i] == b'\x00' {
        i += 1
      }
      let z_len = i - z_start
      if z_len >= min_zero_run {
        if z_start > seg_start {
          pieces.push({
            flags,
            mem_idx,
            offset: Some(
              make_const_mem_offset(is_i64, base_off + seg_start.to_uint64()),
            ),
            data: slice_bytes(data, seg_start, z_start),
          })
        }
        seg_start = i
      }
    } else {
      i += 1
    }
  }
  if seg_start < n {
    pieces.push({
      flags,
      mem_idx,
      offset: Some(
        make_const_mem_offset(is_i64, base_off + seg_start.to_uint64()),
      ),
      data: slice_bytes(data, seg_start, n),
    })
  }
  pieces
}

///|
/// Pass 10: Trim leading/trailing zero padding and split long internal zero runs in active Data segments.
/// Strictly preserves passive segments, imported memories, overlapping active writes, and out-of-bounds trap semantics.
pub fn pass_opt_data(
  mod : WasmModule,
  allow_split~ : Bool = true,
) -> WasmModule {
  if mod.datas.is_empty() {
    return mod
  }
  let imp_mems = imported_mem_count(mod)
  let has_refs = module_has_data_refs(mod)

  // Track seen active ranges per memory: None means dynamic/unknown offset (blocks trimming subsequent segments on that mem)
  let seen_ranges : Map[UInt32, Array[(UInt64, UInt64)?]] = Map([])
  let new_datas : Array[DataSegment] = []
  let mut changed = false

  for ds in mod.datas {
    // Passive segment (flags == 1): never alter
    if ds.flags == 1U || (ds.flags != 0U && ds.flags != 2U) {
      new_datas.push(ds)
      continue
    }
    let midx = if ds.flags == 0U { 0U } else { ds.mem_idx }
    let ranges = match seen_ranges.get(midx) {
      Some(r) => r
      None => {
        let r : Array[(UInt64, UInt64)?] = []
        seen_ranges[midx] = r
        r
      }
    }

    // Must target a module-defined memory (imported memory could be pre-populated with non-zero bytes)
    if midx < imp_mems {
      ranges.push(None)
      new_datas.push(ds)
      continue
    }
    let def_mem_i = (midx - imp_mems).reinterpret_as_int()
    if def_mem_i < 0 || def_mem_i >= mod.memories.length() {
      ranges.push(None)
      new_datas.push(ds)
      continue
    }
    let mem_lim = mod.memories[def_mem_i]

    match parse_const_mem_offset(ds.offset) {
      None => {
        ranges.push(None)
        new_datas.push(ds)
      }
      Some((is_i64, start)) => {
        let orig_len = ds.data.length()
        let orig_len_u64 = orig_len.to_uint64()
        let end = start + orig_len_u64
        let overflow = end < start || (!is_i64 && end > 0xFFFF_FFFFUL)
        // Only trim if proven strictly in-bounds of initial memory (preserves OOB instantiation traps)
        let max_safe_pages = 65536UL
        let proven_in_bounds = !overflow &&
          mem_lim.min <= max_safe_pages &&
          end <= mem_lim.min * 65536UL

        // Check overlap with any earlier active segment on the same memory
        let mut overlaps_earlier = false
        for prev in ranges {
          match prev {
            None => {
              overlaps_earlier = true
              break
            }
            Some((ps, pe)) =>
              if ps < end && start < pe {
                overlaps_earlier = true
                break
              }
          }
        }
        ranges.push(Some((start, end)))

        if !proven_in_bounds || overlaps_earlier {
          new_datas.push(ds)
          continue
        }

        // Trim leading and trailing zero bytes
        let mut lead = 0
        while lead < orig_len && ds.data[lead] == b'\x00' {
          lead += 1
        }
        let mut tail = orig_len
        while tail > lead && ds.data[tail - 1] == b'\x00' {
          tail -= 1
        }

        if lead >= tail {
          // Entire segment is zero bytes
          if !has_refs {
            changed = true
            continue
          } else if orig_len > 0 {
            changed = true
            new_datas.push({
              flags: ds.flags,
              mem_idx: ds.mem_idx,
              offset: ds.offset,
              data: b"",
            })
            continue
          } else {
            new_datas.push(ds)
            continue
          }
        }

        let trimmed_off = start + lead.to_uint64()
        let trimmed_data = if lead > 0 || tail < orig_len {
          slice_bytes(ds.data, lead, tail)
        } else {
          ds.data
        }
        let trimmed_seg : DataSegment = {
          flags: ds.flags,
          mem_idx: ds.mem_idx,
          offset: Some(make_const_mem_offset(is_i64, trimmed_off)),
          data: trimmed_data,
        }

        // Optionally split internal zero runs >= 16 bytes when no data segment indices are referenced
        if allow_split && !has_refs && trimmed_data.length() >= 32 {
          let split_segs = split_active_zero_runs(
            ds.flags,
            ds.mem_idx,
            is_i64,
            trimmed_off,
            trimmed_data,
            16,
          )
          if split_segs.length() > 1 {
            let unsplit_sz = encode_data_segment_size(trimmed_seg)
            let mut split_sz = 0
            for sp in split_segs {
              split_sz += encode_data_segment_size(sp)
            }
            if split_sz < unsplit_sz {
              changed = true
              for sp in split_segs {
                new_datas.push(sp)
              }
              continue
            }
          }
        }

        if lead > 0 || tail < orig_len {
          changed = true
          new_datas.push(trimmed_seg)
        } else {
          new_datas.push(ds)
        }
      }
    }
  }

  let new_has_dc = if !has_refs && mod.has_data_count {
    changed = true
    false
  } else {
    mod.has_data_count
  }

  if !changed {
    mod
  } else {
    { ..mod, datas: new_datas, has_data_count: new_has_dc, }
  }
}

///|
// Only literal elements have a representation independent of execution.
// Packed array writes truncate to the low bits, just like the data decoder.
fn append_array_literal(w : BinWriter, ty : StorageType, op : Instr) -> Bool {
  match (ty, op) {
    (I8, I32Const(x)) => w.write_byte(x.to_byte())
    (I16, I32Const(x)) => {
      w.write_byte(x.to_byte())
      w.write_byte((x >> 8).to_byte())
    }
    (Val(I32), I32Const(x)) => w.write_fixed_u32(x.reinterpret_as_uint())
    (Val(I64), I64Const(x)) => w.write_fixed_u64(x.reinterpret_as_uint64())
    (Val(F32), F32Const(x)) => w.write_fixed_u32(x)
    (Val(F64), F64Const(x)) => w.write_fixed_u64(x)
    _ => return false
  }
  true
}

///|
// Recognize a fresh array filled in order, with index zero supplied by
// array.new. No operation can observe it until all in-bounds stores finish.
// The appended passive segment is private: no original data.drop names it.
fn pass_gc_array_literals(
  mod : WasmModule,
  body_lens~ : Array[Int32]? = None,
) -> WasmModule {
  let types = mod.flat_types()
  let datas = mod.datas.copy()
  fn rewrite(seq : Array[Instr]) -> Array[Instr] {
    let mut start = 0
    let out : Array[Instr] = []
    fn flush(end : Int32) -> Unit {
      for j in start..<end {
        out.push(seq[j])
      }
    }
    for i = 0; i < seq.length(); {
      let op = seq[i]
      if op is ArrayNew(t) &&
        i >= start + 2 &&
        seq[i - 1] is I32Const(n) &&
        n >= 4 &&
        n - 1 <= (seq.length() - i - 1) / 4 &&
        seq[i + 1] is LocalTee(slot) &&
        types.get(t.reinterpret_as_int())
        is Some({ comp: Array({ storage, mutable: true, }), .. }) {
        let bytes = BinWriter::new()
        let mut ok = append_array_literal(bytes, storage, seq[i - 2])
        for k = 1; ok && k < n; k = k + 1 {
          let j = i + 1 + (k - 1) * 4
          ok = (k == 1 || seq[j] == LocalGet(slot)) &&
            seq[j + 1] == I32Const(k) &&
            seq[j + 3] == ArraySet(t) &&
            append_array_literal(bytes, storage, seq[j + 2])
        }
        if ok {
          let end = i + 1 + (n - 1) * 4
          let data : DataSegment = {
            flags: 1U,
            mem_idx: 0U,
            offset: None,
            data: bytes.to_bytes(),
          }
          let replacement : Array[Instr] = [
            I32Const(0),
            I32Const(n),
            ArrayNewData(t, datas.length().reinterpret_as_uint()),
            LocalSet(slot),
          ]
          let original = BinWriter::sizer()
          for k in (i - 2)..<end {
            write_instr(original, seq[k])
          }
          if instrs_encoded_size(replacement) + encode_data_segment_size(data) <
            original.length() {
            flush(i - 2)
            out.append(replacement)
            datas.push(data)
            start = end
            continue end
          }
        }
      }
      let before = datas.length()
      let next = match op {
        Block(bt, b) => Block(bt, rewrite(b))
        Loop(bt, b) => Loop(bt, rewrite(b))
        If(bt, a, b) => {
          let yes = rewrite(a)
          If(bt, yes, rewrite(b))
        }
        TryTable(bt, cs, b) => TryTable(bt, cs, rewrite(b))
        _ => op
      }
      if before != datas.length() {
        flush(i)
        out.push(next)
        start = i + 1
      }
      continue i + 1
    }
    if start == 0 {
      return seq
    }
    flush(seq.length())
    out
  }
  let codes = mod.codes.map(fb => {
    let body = rewrite(fb.body)
    if physical_equal(body, fb.body) {
      fb
    } else {
      { ..fb, body, }
    }
  })
  if datas.length() == mod.datas.length() {
    return mod
  }
  let candidate = { ..mod, codes, datas, has_data_count: true, }
  let old = match body_lens {
    Some(lengths) => lengths
    None => mod.codes.map(func_body_len)
  }
  let next = codes.mapi((i, fb) => {
    if physical_equal(fb, mod.codes[i]) {
      old[i]
    } else {
      func_body_len(fb)
    }
  })
  if encode_non_code_prefix_len(candidate) +
    code_section_total_len(next) +
    encode_non_code_suffix_len(candidate) >=
    encode_non_code_prefix_len(mod) +
    code_section_total_len(old) +
    encode_non_code_suffix_len(mod) {
    return mod
  }
  validate_decoded(candidate, None, unchanged_from=mod.codes) catch {
    _ => return mod
  }
  candidate
}
