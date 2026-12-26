// Run the linked CLI with Node Preview1 stdio plus MoonBit's argument ABI.
// The fixture's async ABI is limited here to serial jobs on two local files.
// Complete jobs synchronously and deliver their ids on the next event poll.
const { WASI } = require('node:wasi');
const fs = require('node:fs');
const [shim, command, ...args] = process.argv.slice(2);
const load = file => new WebAssembly.Module(fs.readFileSync(file));
const wasi = new WASI({ version: 'preview1', returnOnExit: true });
const host = new WebAssembly.Instance(load(shim)).exports;
const env = {
  ...host,
  args_get: () => ['moon-wasm-opt', ...args],
  begin_read_string_array: a => a.values(),
  string_array_read_string: a => a.next().value ?? 'ffi_end_of_/string_array',
  begin_read_string: s => s[Symbol.iterator](),
  string_read_char: s => s.next().value?.codePointAt(0) ?? -1,
  begin_create_string: () => [],
  string_append_char: (s, c) => s.push(String.fromCodePoint(c)),
  finish_create_string: s => s.join(''),
};
const memory = () => Buffer.from(app.exports.memory.buffer);
const jobs = new Map();
let next = 1n;
const ready = [];
function job(fields) {
  jobs.set(next, {ret: 0, ...fields});
  return next++;
}
const imports = {
  ...wasi.getImportObject(),
  __moonbit_fs_unstable: env,
  'moonbitlang/async': {
    ...host,
    'runtime/exit': code => process.exit(code),
    'fd_util/invalid_fd': () => -1n,
    'event_bus/create': () => 1n,
    'thread_pool/init_thread_pool': () => 1n,
    'thread_pool/cancel_worker_with_retry': () => 2,
    'thread_pool/spawn_worker': id => { ready.push(id); return 1n; },
    'thread_pool/wake_worker': (_, id) => ready.push(id),
    'event_bus/wait': () => ready.length,
    'event_bus/event_fd': () => 1n,
    'thread_pool/fetch_completion/unix': (_, ptr) => {
      memory().writeInt32LE(ready.shift(), ptr);
      return 4;
    },
    'thread_pool/make_open_stat_job': (ptr, len, access) => {
      const name = memory().toString('utf16le', ptr, ptr + 2 * len);
      if (name !== (access ? 'output.wasm' : 'input.wasm')) throw Error('unexpected file ' + name);
      return job({fd: fs.openSync(name, access ? 'wx' : 'r')});
    },
    'thread_pool/open_job_get_fd': id => BigInt(jobs.get(id).fd),
    'thread_pool/make_fstatx_job': fd => job({fd: Number(fd)}),
    // MoonBit async requests either size (mask 2) or kind/device/id (13).
    'thread_pool/get_stat_result': (id, ptr, len) => {
      const buf = memory();
      if (len === 16) {
        buf.writeUInt32LE(2, ptr + 4);
        buf.writeBigInt64LE(BigInt(fs.fstatSync(jobs.get(id).fd).size), ptr + 8);
        return;
      }
      if (len !== 32) throw Error('unexpected stat buffer');
      buf.writeUInt32LE(13, ptr + 4);
      buf.writeBigInt64LE(1n, ptr + 8);
      buf.writeBigInt64LE(BigInt(jobs.get(id).fd), ptr + 24);
    },
    'thread_pool/make_read_job': (fd, len, pos) => {
      const data = Buffer.alloc(len);
      return job({data, ret: fs.readSync(Number(fd), data, 0, len, Number(pos))});
    },
    'thread_pool/get_read_result': (id, ptr, offset) => {
      const {data, ret} = jobs.get(id);
      data.copy(memory(), ptr + offset, 0, ret);
    },
    'thread_pool/make_write_job': (fd, ptr, offset, len, pos) =>
      job({ret: fs.writeSync(Number(fd), memory(), ptr + offset, len, Number(pos))}),
    'thread_pool/job_get_ret': id => jobs.get(id).ret,
    'thread_pool/free_job': id => jobs.delete(id),
    'fd_util/close_fd': fd => { fs.closeSync(Number(fd)); return 0; },
  },
};
const app = new WebAssembly.Instance(load(command), imports);
process.exitCode = wasi.start(app);
