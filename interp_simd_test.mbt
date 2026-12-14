///|
fn vector_lane(body : String, expected : Int32) -> Unit raise {
  let wasm = @moon-wasm-opt.wat_to_wasm(
    "(module (func (export \"run\") (result i32) \{body}))",
  )
  guard @moon-wasm-opt.run_wasm_bytes(wasm, "run", []) is [Int32(n)] else {
    fail("expected an i32 lane")
  }
  assert_eq(n, expected)
}

///|
test "SIMD unsigned comparison sets all mask bits" {
  vector_lane(
    "i32.const -1 i32x4.splat i32.const 1 i32x4.splat i32x4.gt_u i32x4.extract_lane 3",
    -1,
  )
}

///|
test "SIMD narrow unsigned saturates signed inputs from both halves" {
  vector_lane(
    "i32.const -1 i16x8.splat i32.const 300 i16x8.splat i8x16.narrow_i16x8_u i16x8.bitmask",
    240,
  )
}

///|
test "SIMD widened high lanes preserve signedness" {
  vector_lane(
    "i32.const -2 i16x8.splat i32.const 3 i16x8.splat i32x4.extmul_high_i16x8_s i32x4.extract_lane 2",
    -6,
  )
  vector_lane(
    "i32.const -1 i16x8.splat i32x4.extend_high_i16x8_u i32x4.extract_lane 3", 65535,
  )
}

///|
test "SIMD pairwise extension and signed dot product" {
  vector_lane(
    "i32.const -2 i8x16.splat i16x8.extadd_pairwise_i8x16_s i16x8.extract_lane_s 7",
    -4,
  )
  vector_lane(
    "i32.const 5 i16x8.splat i32.const -3 i16x8.splat i32x4.dot_i16x8_s i32x4.extract_lane 1",
    -30,
  )
}

///|
test "SIMD saturation, extrema and rounded average" {
  vector_lane(
    "i32.const 120 i8x16.splat i32.const 8 i8x16.splat i8x16.add_sat_s i8x16.extract_lane_s 0",
    127,
  )
  vector_lane(
    "i32.const 120 i8x16.splat i32.const -2 i8x16.splat i8x16.min_u i8x16.extract_lane_u 1",
    120,
  )
  vector_lane(
    "i32.const 3 i16x8.splat i32.const 4 i16x8.splat i16x8.avgr_u i16x8.extract_lane_u 2",
    4,
  )
  vector_lane(
    "i32.const -32768 i16x8.splat i32.const -32768 i16x8.splat i16x8.q15mulr_sat_s i16x8.extract_lane_s 3",
    32767,
  )
}

///|
test "SIMD float rounding and pseudo-min preserve negative zero" {
  vector_lane(
    "f32.const -0.5 f32x4.splat f32x4.nearest i32x4.extract_lane 0", -2147483648,
  )
  vector_lane(
    "f32.const -0 f32x4.splat f32.const 0 f32x4.splat f32x4.pmin i32x4.extract_lane 0",
    -2147483648,
  )
  vector_lane(
    "f64.const nan f64x2.splat f64.const 1 f64x2.splat f64x2.ne i64x2.bitmask", 3,
  )
}

///|
test "SIMD conversions saturate or clear the high lanes" {
  vector_lane(
    "f64.const inf f64x2.splat i32x4.trunc_sat_f64x2_s_zero i32x4.extract_lane 1",
    2147483647,
  )
  vector_lane(
    "f64.const 2 f64x2.splat f32x4.demote_f64x2_zero i32x4.extract_lane 2", 0,
  )
  vector_lane(
    "i32.const -1 i32x4.splat f32x4.convert_i32x4_u i32x4.trunc_sat_f32x4_u i32x4.extract_lane 2",
    -1,
  )
}

///|
test "relaxed SIMD deterministic choices" {
  vector_lane(
    "f32.const 2 f32x4.splat f32.const 3 f32x4.splat f32.const 7 f32x4.splat f32x4.relaxed_nmadd i32x4.extract_lane 1",
    1065353216,
  )
  vector_lane(
    "i32.const 2 i8x16.splat i32.const -1 i8x16.splat i32.const 10 i32x4.splat i32x4.relaxed_dot_i8x16_i7x16_add_s i32x4.extract_lane 3",
    2,
  )
  vector_lane(
    "i32.const -1 i8x16.splat i32.const 16 i8x16.splat i8x16.relaxed_swizzle i32x4.extract_lane 0",
    0,
  )
  vector_lane(
    "i32.const 1 i32x4.splat i32.const 2 i32x4.splat i32.const -1 i32x4.splat i32x4.relaxed_laneselect i32x4.extract_lane 0",
    1,
  )
}
