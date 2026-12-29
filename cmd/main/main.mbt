///|
let usage : String =
  #|moon-wasm-opt parse <FILE.wat> --out <FILE.wasm> [--validate]
  #|moon-wasm-opt print <FILE.wasm> [--out FILE.wat]
  #|moon-wasm-opt component inspect <FILE.wasm> [--format md|json] [--out FILE]
  #|moon-wasm-opt component wit <FILE.wasm> [--out FILE]
  #|moon-wasm-opt component validate <FILE.wasm> [--format text|json]
  #|moon-wasm-opt validate <FILE.wasm> [--format text|json]
  #|moon-wasm-opt inspect <FILE.wasm> [--top-k N] [--format text|json|md|svg] [--out FILE]
  #|moon-wasm-opt disasm <FILE.wasm> --func <IDX_OR_NAME> [--out FILE]
  #|moon-wasm-opt opt-component <IN.wasm> --out <OUT.wasm> [-O1|-O2|-Os|-Oz] [--keep-names] [--keep-custom] [--report-format text|json]
  #|moon-wasm-opt opt <IN.wasm> --out <OUT.wasm> [-O1|-O2|-Os|-Oz] [--no-converge] [--no-inline] [--no-coalesce] [--no-dae] [--keep-names] [--keep-custom] [--prune-unused-imports] [--report-format text|json|md|svg] [--report-out FILE]
  #|  --prune-unused-imports may suppress link errors. Use only with a host that satisfies all original imports and has side-effect-free lookups.
  #|moon-wasm-opt diff <BEFORE.wasm> <AFTER.wasm> [--top-k N] [--format text|json|md] [--out FILE]
  #|moon-wasm-opt roundtrip <IN.wasm> --out <OUT.wasm>
  #|moon-wasm-opt verify-equiv <FILE.wasm> (--func NAME [--args JSON] | --script FILE) [-O1] [-O2] [-Oz] [--fuel N] [--max-depth N] [--format json]
  #|moon-wasm-opt run --session FILE [--fuel N] [--max-depth N]
  #|moon-wasm-opt run <FILE.wasm> (--func NAME [--args JSON] | --script FILE) [--fuel N] [--max-depth N] [--format json] [--optimize | --compare FILE.wasm]
  #|moon-wasm-opt synth --seed U64 --out-dir DIR [--count N] [--max-functions N] [--max-depth N] [--profile core|multivalue|gc|simd]

///|
fn parse_int_arg(
  flag : String,
  raw : String,
) -> Int32 raise @moon-wasm-opt.WasmError {
  @string.parse_int(raw) catch {
    _ =>
      raise @moon-wasm-opt.WasmError::InvalidInput(
        "invalid integer for \{flag}: \{raw}",
      )
  }
}

///|
fn next_flag_value(
  args : Array[String],
  index : Int32,
  flag : String,
) -> String raise @moon-wasm-opt.WasmError {
  guard index + 1 < args.length() else {
    raise @moon-wasm-opt.WasmError::InvalidInput("\{flag} requires a value")
  }
  args[index + 1]
}

///|
async fn emit_text(content : String, out_path : String?) -> Unit {
  match out_path {
    Some(p) => @fs.write_file(p, content, create_mode=CreateOrTruncate)
    None => println(content)
  }
}

///|
async fn cmd_inspect(args : Array[String]) -> Int32 {
  guard args.length() >= 2 else {
    raise @moon-wasm-opt.WasmError::InvalidInput(usage)
  }
  let file = args[1]
  let mut top_k = 25
  let mut format = "text"
  let mut out_path : String? = None
  let mut i = 2
  while i < args.length() {
    match args[i] {
      "--top-k" => {
        top_k = parse_int_arg("--top-k", next_flag_value(args, i, "--top-k"))
        i += 2
      }
      "--format" => {
        format = next_flag_value(args, i, "--format")
        i += 2
      }
      "--out" => {
        out_path = Some(next_flag_value(args, i, "--out"))
        i += 2
      }
      other =>
        raise @moon-wasm-opt.WasmError::InvalidInput("unknown option: \{other}")
    }
  }
  let bytes = @fs.read_file(file).binary()
  let report = @moon-wasm-opt.analyze_module(bytes, top_k~)
  let rendered = match format {
    "text" => @moon-wasm-opt.render_module_text(report)
    "json" => @json.ToJson::to_json(report).stringify()
    "md" | "markdown" => @moon-wasm-opt.render_module_markdown(report)
    "svg" => @moon-wasm-opt.render_treemap_svg(report)
    _ =>
      raise @moon-wasm-opt.WasmError::InvalidInput(
        "unsupported --format: \{format}",
      )
  }
  emit_text(rendered, out_path)
  0
}

///|
async fn cmd_disasm(args : Array[String]) -> Int32 {
  guard args.length() >= 2 else {
    raise @moon-wasm-opt.WasmError::InvalidInput(usage)
  }
  let file = args[1]
  let mut func_q = ""
  let mut out_path : String? = None
  let mut i = 2
  while i < args.length() {
    match args[i] {
      "--func" => {
        func_q = next_flag_value(args, i, "--func")
        i += 2
      }
      "--out" => {
        out_path = Some(next_flag_value(args, i, "--out"))
        i += 2
      }
      other =>
        raise @moon-wasm-opt.WasmError::InvalidInput("unknown option: \{other}")
    }
  }
  guard !func_q.is_empty() else {
    raise @moon-wasm-opt.WasmError::InvalidInput(
      "disasm requires --func <IDX_OR_NAME>",
    )
  }
  let bytes = @fs.read_file(file).binary()
  let mod = @moon-wasm-opt.decode_module(bytes)
  guard @moon-wasm-opt.find_function_index(mod, func_q) is Some(fidx) else {
    raise @moon-wasm-opt.WasmError::InvalidInput(
      "no function matching '\{func_q}'",
    )
  }
  let wat = @moon-wasm-opt.disassemble_function(mod, fidx)
  emit_text(wat, out_path)
  0
}

///|
async fn cmd_opt(args : Array[String]) -> Int32 {
  guard args.length() >= 2 else {
    raise @moon-wasm-opt.WasmError::InvalidInput(usage)
  }
  let file = args[1]
  let mut out_path : String? = None
  let mut level : @moon-wasm-opt.OptLevel = Oz
  let mut converge = true
  let mut enable_inline : Bool? = None
  let mut enable_coalesce : Bool? = None
  let mut enable_dae : Bool? = None
  let mut strip_custom = true
  let mut keep_names = false
  let mut prune_unused_imports = false
  let mut report_format = "text"
  let mut report_out : String? = None
  let mut i = 2
  while i < args.length() {
    match args[i] {
      "--out" | "-o" => {
        out_path = Some(next_flag_value(args, i, args[i]))
        i += 2
      }
      "-O1" => {
        level = O1
        i += 1
      }
      "-O2" => {
        level = O2
        i += 1
      }
      "-Os" => {
        level = Os
        i += 1
      }
      "-Oz" => {
        level = Oz
        i += 1
      }
      "--converge" => {
        converge = true
        i += 1
      }
      "--no-converge" => {
        converge = false
        i += 1
      }
      "--no-inline" => {
        enable_inline = Some(false)
        i += 1
      }
      "--no-coalesce" => {
        enable_coalesce = Some(false)
        i += 1
      }
      "--no-dae" => {
        enable_dae = Some(false)
        i += 1
      }
      "--keep-names" => {
        keep_names = true
        i += 1
      }
      "--prune-unused-imports" => {
        prune_unused_imports = true
        i += 1
      }
      "--keep-custom" => {
        strip_custom = false
        i += 1
      }
      "--report-format" => {
        report_format = next_flag_value(args, i, "--report-format")
        i += 2
      }
      "--report-out" => {
        report_out = Some(next_flag_value(args, i, "--report-out"))
        i += 2
      }
      other =>
        raise @moon-wasm-opt.WasmError::InvalidInput("unknown option: \{other}")
    }
  }
  guard out_path is Some(dest) else {
    raise @moon-wasm-opt.WasmError::InvalidInput("opt requires --out <FILE>")
  }
  let raw = @fs.read_file(file).binary()
  let cfg = @moon-wasm-opt.opt_config(
    level~,
    converge~,
    strip_custom~,
    keep_names~,
    enable_inline~,
    enable_coalesce~,
    enable_dae~,
    prune_unused_imports~,
  )
  if args[0] == "opt-component" {
    if prune_unused_imports {
      raise @moon-wasm-opt.WasmError::InvalidInput(
        "opt-component always preserves imports",
      )
    }
    let (output, report) = @moon-wasm-opt.optimize_component_bytes(
      raw,
      config=cfg,
    )
    let content = match report_format {
      "text" => @moon-wasm-opt.render_component_opt_text(report)
      "json" => @json.ToJson::to_json(report).stringify()
      _ =>
        raise @moon-wasm-opt.WasmError::InvalidInput(
          "opt-component expects text or json",
        )
    }
    @fs.write_file(dest, output, create_mode=CreateOrTruncate)
    emit_text(content, report_out)
    return 0
  }
  let (opt_bytes, report) = @moon-wasm-opt.optimize_bytes(raw, config=cfg)
  @fs.write_file(dest, opt_bytes, create_mode=CreateOrTruncate)
  let rendered = match report_format {
    "text" => @moon-wasm-opt.render_opt_report_text(report)
    "json" => @json.ToJson::to_json(report).stringify()
    "md" | "markdown" => @moon-wasm-opt.render_opt_report_markdown(report)
    "svg" => @moon-wasm-opt.render_opt_waterfall_svg(report)
    _ =>
      raise @moon-wasm-opt.WasmError::InvalidInput(
        "unsupported --report-format: \{report_format}",
      )
  }
  emit_text(rendered, report_out)
  0
}

///|
async fn cmd_diff(args : Array[String]) -> Int32 {
  guard args.length() >= 3 else {
    raise @moon-wasm-opt.WasmError::InvalidInput(usage)
  }
  let before_file = args[1]
  let after_file = args[2]
  let mut top_k = 30
  let mut format = "text"
  let mut out_path : String? = None
  let mut i = 3
  while i < args.length() {
    match args[i] {
      "--top-k" => {
        top_k = parse_int_arg("--top-k", next_flag_value(args, i, "--top-k"))
        i += 2
      }
      "--format" => {
        format = next_flag_value(args, i, "--format")
        i += 2
      }
      "--out" => {
        out_path = Some(next_flag_value(args, i, "--out"))
        i += 2
      }
      other =>
        raise @moon-wasm-opt.WasmError::InvalidInput("unknown option: \{other}")
    }
  }
  let b1 = @fs.read_file(before_file).binary()
  let b2 = @fs.read_file(after_file).binary()
  let diff = @moon-wasm-opt.diff_modules(b1, b2, top_k~)
  let rendered = match format {
    "json" => @json.ToJson::to_json(diff).stringify()
    "md" | "markdown" => @moon-wasm-opt.render_diff_markdown(diff)
    "text" =>
      "Diff: \{diff.before_bytes} B -> \{diff.after_bytes} B (saved \{diff.saved_bytes} B / \{diff.saved_pct}%), funcs \{diff.before_funcs} -> \{diff.after_funcs}, instrs \{diff.before_instrs} -> \{diff.after_instrs}"
    _ =>
      raise @moon-wasm-opt.WasmError::InvalidInput(
        "unsupported --format: \{format}",
      )
  }
  emit_text(rendered, out_path)
  0
}

///|
async fn cmd_roundtrip(args : Array[String]) -> Int32 {
  guard args.length() >= 2 else {
    raise @moon-wasm-opt.WasmError::InvalidInput(usage)
  }
  let file = args[1]
  let mut out_path : String? = None
  let mut i = 2
  while i < args.length() {
    match args[i] {
      "--out" | "-o" => {
        out_path = Some(next_flag_value(args, i, args[i]))
        i += 2
      }
      other =>
        raise @moon-wasm-opt.WasmError::InvalidInput("unknown option: \{other}")
    }
  }
  guard out_path is Some(dest) else {
    raise @moon-wasm-opt.WasmError::InvalidInput(
      "roundtrip requires --out <FILE>",
    )
  }
  let raw = @fs.read_file(file).binary()
  let mod = @moon-wasm-opt.decode_module(raw)
  let encoded = @moon-wasm-opt.encode_module(mod)
  @fs.write_file(dest, encoded, create_mode=CreateOrTruncate)
  println(
    "roundtrip \{file} -> \{dest} (\{raw.length()} B -> \{encoded.length()} B, \{mod.codes.length()} funcs, \{mod.total_type_count()} types)",
  )
  0
}

///|
async fn cmd_validate(args : Array[String]) -> Int32 {
  guard args.length() >= 2 else {
    raise @moon-wasm-opt.WasmError::InvalidInput(usage)
  }
  let file = args[1]
  let format = match args.length() {
    2 => "text"
    4 if args[2] == "--format" => args[3]
    _ => raise @moon-wasm-opt.WasmError::InvalidInput(usage)
  }
  guard format == "text" || format == "json" else {
    raise @moon-wasm-opt.WasmError::InvalidInput(
      "unsupported --format: \{format}",
    )
  }
  let diagnostic = try {
    let bytes = @fs.read_file(file).binary()
    @moon-wasm-opt.validate_bytes(bytes)
    None
  } catch {
    err => Some(@moon-wasm-opt.error_message(err))
  }
  let valid = diagnostic is None
  if format == "json" {
    let error : Json = match diagnostic {
      Some(message) => @json.ToJson::to_json(message)
      None => @json.null
    }
    println(
      @json.Json::object({
        "ok": @json.ToJson::to_json(valid),
        "file": @json.ToJson::to_json(file),
        "error": error,
      }).stringify(),
    )
  } else {
    match diagnostic {
      Some(message) => println("\{file}: \{message}")
      None => println("\{file}: valid")
    }
  }
  if valid {
    0
  } else {
    1
  }
}

///|
async fn cmd_wat(args : Array[String], assemble : Bool) -> Int32 {
  guard args.length() >= 2 else {
    raise @moon-wasm-opt.WasmError::InvalidInput(usage)
  }
  let mut destination = None
  let mut validate = false
  let mut i = 2
  while i < args.length() {
    match args[i] {
      "--out" | "-o" if destination is None => {
        destination = Some(next_flag_value(args, i, args[i]))
        i += 2
      }
      "--validate" if assemble && !validate => {
        validate = true
        i += 1
      }
      option =>
        raise @moon-wasm-opt.WasmError::InvalidInput(
          "unexpected option \{option}",
        )
    }
  }
  try {
    let input = @fs.read_file(args[1]).binary()
    if assemble {
      guard destination is Some(path) else {
        raise @moon-wasm-opt.WasmError::InvalidInput(
          "parse requires --out FILE.wasm",
        )
      }
      let mod = @moon-wasm-opt.parse_wat_module_bytes(input)
      let output = @moon-wasm-opt.encode_module(mod)
      if validate {
        @moon-wasm-opt.validate_bytes(output)
      }
      @fs.write_file(path, output, create_mode=CreateOrTruncate)
    } else {
      emit_text(@moon-wasm-opt.wasm_to_wat(input), destination)
    }
    0
  } catch {
    error => {
      println("\{args[1]}: \{@moon-wasm-opt.error_message(error)}")
      1
    }
  }
}

///|
async fn cmd_synth(args : Array[String]) -> Int32 {
  let mut seed : UInt64? = None
  let mut out_dir = None
  let mut count = 1
  let mut max_functions = 8
  let mut max_depth = 4
  let mut profile : @moon-wasm-opt.SmithProfile = Core
  for i = 1; i < args.length(); i = i + 2 {
    let flag = args[i]
    let raw = next_flag_value(args, i, flag)
    match flag {
      "--seed" =>
        seed = Some(@string.parse_uint64(raw)) catch {
          _ =>
            raise @moon-wasm-opt.WasmError::InvalidInput(
              "invalid unsigned 64-bit seed: \{raw}",
            )
        }
      "--out-dir" => out_dir = Some(raw)
      "--count" => count = parse_int_arg(flag, raw)
      "--max-functions" => max_functions = parse_int_arg(flag, raw)
      "--max-depth" => max_depth = parse_int_arg(flag, raw)
      "--profile" =>
        profile = match raw {
          "core" => Core
          "multivalue" => Multivalue
          "gc" => Gc
          "simd" => Simd
          _ =>
            raise @moon-wasm-opt.WasmError::InvalidInput(
              "unknown profile: \{raw}",
            )
        }
      _ =>
        raise @moon-wasm-opt.WasmError::InvalidInput("unknown option: \{flag}")
    }
  }
  guard seed is Some(first) && out_dir is Some(dir) && !dir.is_empty() else {
    raise @moon-wasm-opt.WasmError::InvalidInput(
      "synth requires --seed and --out-dir",
    )
  }
  guard count > 0 && (count - 1).to_uint64() <= 0xffffffffffffffffUL - first else {
    raise @moon-wasm-opt.WasmError::InvalidInput(
      "synth requires a positive count and a seed range within UInt64",
    )
  }
  let config = @moon-wasm-opt.smith_config(max_functions~, max_depth~, profile~)
  let first_bytes = @moon-wasm-opt.generate_test_wasm_bytes(first, config~)
  @fs.mkdir(dir, recursive=true, allow_exist=true)
  for i in 0..<count {
    let current = first + i.to_uint64()
    let bytes = if i == 0 {
      first_bytes
    } else {
      @moon-wasm-opt.generate_test_wasm_bytes(current, config~)
    }
    @fs.write_file(
      "\{dir}/\{current}.wasm",
      bytes,
      create_mode=CreateOrTruncate,
    )
  }
  0
}

///|
async fn run(args : Array[String]) -> Int32 {
  match args.get(0) {
    Some("parse") => cmd_wat(args, true)
    Some("print") => cmd_wat(args, false)
    Some("component") => cmd_component(args)
    Some("validate") => cmd_validate(args)
    Some("inspect") => cmd_inspect(args)
    Some("disasm") => cmd_disasm(args)
    Some("opt") | Some("opt-component") => cmd_opt(args)
    Some("diff") => cmd_diff(args)
    Some("roundtrip") => cmd_roundtrip(args)
    Some("synth") => cmd_synth(args)
    Some("run" | "verify-equiv") => cmd_run(args)
    _ => raise @moon-wasm-opt.WasmError::InvalidInput(usage)
  }
}

///|
async fn main {
  let args = @env.args()
  if args.length() == 2 && (args[1] == "--help" || args[1] == "-h") {
    println(usage)
    return
  }
  let exit_code = match
    (@async.with_timeout_opt(60_000, () => run(args[1:].to_owned())) catch {
      error => {
        println(@moon-wasm-opt.error_message(error))
        Some(2)
      }
    }) {
    Some(code) => code
    None => {
      println("operation timed out after 60s")
      2
    }
  }
  @env.exit(exit_code)
}
