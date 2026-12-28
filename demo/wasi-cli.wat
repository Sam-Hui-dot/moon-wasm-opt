;; Host the original CLI core's serial argument reader and fd_write.
;; No filesystem or async jobs. Unused host calls are replaced at assembly.
(component
  (import "wasi:cli/environment@0.2.0" (instance $env
    (export "get-arguments" (func (result (list string))))))
  (import "wasi:cli/exit@0.2.0" (instance $exit
    (export "exit" (func (param "status" (result))))))
  (import "wasi:io/error@0.2.0" (instance $errors (export "error" (type (sub resource)))))
  (alias export $errors "error" (type $err))
  (import "wasi:io/streams@0.2.0" (instance $streams
    (export "output-stream" (type (sub resource)))
    (export "error" (type (eq $err)))
    (type $failure (variant (case "last-operation-failed" (own 2)) (case "closed")))
    (export "stream-error" (type (eq $failure)))
    (export "[method]output-stream.blocking-write-and-flush"
      (func (param "self" (borrow 0)) (param "contents" (list u8))
        (result (result (error 5)))))))
  (alias export $streams "output-stream" (type $stream))
  (import "wasi:cli/stdout@0.2.0" (instance $stdout
    (export "output-stream" (type (eq $stream)))
    (export "get-stdout" (func (result (own 1))))))
  (core module $arena
    (memory (export "memory") 1)
    (global $top (mut i32) (i32.const 128))
    ;; Single-shot arena for the incoming argument list.
    (func (export "cabi_realloc") (param i32 i32 i32 i32) (result i32)
      (if (local.get 0) (then unreachable))
      global.get $top
      global.get $top local.get 3 i32.add i32.const 7 i32.add i32.const -8 i32.and
      global.set $top))
  (core instance $a (instantiate $arena))
  (alias core export $a "memory" (core memory $mem))
  (alias core export $a "cabi_realloc" (core func $alloc))
  (alias export $env "get-arguments" (func $args))
  (alias export $exit "exit" (func $terminate))
  (core func $get (canon lower (func $args) (memory $mem) (realloc $alloc)))
  (core func $end (canon lower (func $terminate)))
  (core module $host
    (import "w" "memory" (memory 1))
    (import "w" "args" (func $args (param i32)))
    (import "w" "exit" (func $exit (param i32)))
    (table (export "table") 1 funcref)
    (func (export "fd_write") (param i32 i32 i32 i32) (result i32)
      local.get 0 local.get 1 local.get 2 local.get 3 i32.const 0
      call_indirect (param i32 i32 i32 i32) (result i32))
    (func (export "runtime/exit") (export "proc_exit") (param i32)
      local.get 0 i32.eqz i32.eqz call $exit unreachable)
    ;; This MoonBit ABI consumes one iterator at a time. The end marker is
    ;; part of the ABI. Only ASCII arguments are supported by this host.
    (data (i32.const 32) "ffi_end_of_/string_array")
    (global $index (mut i32) (i32.const 0))
    (global $ptr (mut i32) (i32.const 0))
    (global $left (mut i32) (i32.const 0))
    (func (export "args_get") (result externref)
      i32.const 0 call $args ref.null extern)
    (func (export "string_array_read_string") (param externref) (result externref) (local $p i32)
      (if (i32.lt_u (global.get $index) (i32.load (i32.const 4))) (then
        (local.set $p (i32.add (i32.load (i32.const 0)) (i32.mul (global.get $index) (i32.const 8))))
        local.get $p i32.load global.set $ptr
        local.get $p i32.load offset=4 global.set $left
        global.get $index i32.const 1 i32.add global.set $index)
        (else i32.const 32 global.set $ptr i32.const 24 global.set $left))
      ref.null extern)
    (func (export "string_read_char") (param externref) (result i32)
      (if (i32.eqz (global.get $left)) (then i32.const -1 return))
      global.get $left i32.const 1 i32.sub global.set $left
      global.get $ptr i32.load8_u
      global.get $ptr i32.const 1 i32.add global.set $ptr)
    ;; STUBS
  )
  (core instance $h (instantiate $host (with "w" (instance
    (export "memory" (memory $mem)) (export "args" (func $get)) (export "exit" (func $end))))))
  (core module $cli)
  (core instance $app (instantiate $cli
    (with "__moonbit_fs_unstable" (instance $h))
    (with "moonbitlang/async" (instance $h))
    (with "wasi_snapshot_preview1" (instance $h))))
  (alias core export $app "memory" (core memory $appmem))
  (alias export $stdout "get-stdout" (func $out))
  (alias export $streams "[method]output-stream.blocking-write-and-flush" (func $write))
  (core func $open (canon lower (func $out)))
  (core func $send (canon lower (func $write) (memory $appmem)))
  (core func $close (canon resource.drop $stream))
  ;; Link the write trampoline after the guest memory is available.
  (core module $writer
    (import "app" "memory" (memory 1))
    (import "app" "_start" (func $start))
    (import "h" "table" (table 1 funcref))
    (import "w" "open" (func $open (result i32)))
    (import "w" "send" (func $send (param i32 i32 i32 i32)))
    (import "w" "close" (func $close (param i32)))
    (elem (i32.const 0) $write)
    (func $write (param $fd i32) (param $iov i32) (param $n i32) (param $ret i32) (result i32)
      (local $s i32) (local $len i32)
      (if (i32.ne (local.get $fd) (i32.const 1)) (then unreachable))
      (if (i32.ne (local.get $n) (i32.const 1)) (then unreachable))
      local.get $iov i32.load offset=4 local.set $len
      call $open local.tee $s local.get $iov i32.load local.get $len local.get $ret call $send
      local.get $s call $close
      (if (i32.load8_u (local.get $ret)) (then unreachable))
      local.get $ret local.get $len i32.store i32.const 0)
    (func (export "run") (result i32) call $start i32.const 0))
  (core instance $linked (instantiate $writer (with "app" (instance $app)) (with "h" (instance $h))
    (with "w" (instance (export "open" (func $open)) (export "send" (func $send))
      (export "close" (func $close))))))
  (func $run (result (result)) (canon lift (core func $linked "run")))
  (instance $api (export "run" (func $run)))
  (export "wasi:cli/run@0.2.0" (instance $api)))
