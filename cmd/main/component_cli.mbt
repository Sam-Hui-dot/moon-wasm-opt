///|
async fn cmd_component(args : Array[String]) -> Int32 {
  guard args.length() >= 3 else {
    raise @moon-wasm-opt.WasmError::InvalidInput(usage)
  }
  let command = args[1]
  let file = args[2]
  let mut format = match command {
    "inspect" => "md"
    "validate" | "wit" => "text"
    _ => raise @moon-wasm-opt.WasmError::InvalidInput(usage)
  }
  let mut out = None
  for i = 3; i < args.length(); i = i + 2 {
    match args[i] {
      "--format" if command != "wit" =>
        format = next_flag_value(args, i, "--format")
      "--out" if command != "validate" =>
        out = Some(next_flag_value(args, i, "--out"))
      _ => raise @moon-wasm-opt.WasmError::InvalidInput(usage)
    }
  }
  guard format == "json" ||
    (command == "inspect" && (format == "md" || format == "markdown")) ||
    (command != "inspect" && format == "text") else {
    raise @moon-wasm-opt.WasmError::InvalidInput(
      "unsupported --format: \{format}",
    )
  }
  try {
    let bytes = @fs.read_file(file).binary()
    let rendered = match command {
      "validate" => {
        @moon-wasm-opt.validate_component(bytes)
        if format == "json" {
          "{\"ok\":true,\"error\":null}"
        } else {
          "\{file}: component structure and embedded core modules valid"
        }
      }
      "wit" =>
        @moon-wasm-opt.render_component_wit_summary(
          @moon-wasm-opt.decode_component(bytes),
        )
      _ => {
        let report = @moon-wasm-opt.inspect_component(bytes)
        if format == "json" {
          @json.ToJson::to_json(report).stringify()
        } else {
          @moon-wasm-opt.render_component_markdown(report)
        }
      }
    }
    emit_text(rendered, out)
    0
  } catch {
    @moon-wasm-opt.ComponentDecodeError(_, _, _) as err => {
      if format == "json" {
        emit_text(
          @json.Json::object({
            "ok": @json.ToJson::to_json(false),
            "error": @json.ToJson::to_json(err.message()),
            "offset": @json.ToJson::to_json(err.offset()),
            "section": @json.ToJson::to_json(err.section()),
          }).stringify(),
          out,
        )
      } else {
        println(@moon-wasm-opt.error_message(err))
      }
      1
    }
    err => raise err
  }
}
