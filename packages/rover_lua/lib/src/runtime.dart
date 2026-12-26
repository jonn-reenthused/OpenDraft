import 'dart:ffi';

import 'package:ffi/ffi.dart';

import 'ffi/lua_bindings.dart';
import 'lua_state.dart';

/// A Dart function exposed to Lua. It reads arguments from [l] and returns
/// either a list of results, or throws [LuaApiError] to raise a Lua error.
typedef LuaNative = List<Object?> Function(LuaState l, List<Object?> args);

/// Raised by a [LuaNative] to report an error to the calling Lua code.
class LuaApiError implements Exception {
  final String message;
  const LuaApiError(this.message);
  @override
  String toString() => message;
}

/// Result of resuming a coroutine.
sealed class ResumeResult {
  const ResumeResult();
}

final class ResumeYield extends ResumeResult {
  final List<Object?> values;
  const ResumeYield(this.values);
}

final class ResumeDone extends ResumeResult {
  final List<Object?> values;
  const ResumeDone(this.values);
}

/// A coroutine created from a registry reference.
class LuaThread {
  final LuaRuntime runtime;
  final LuaState state;
  final int _ref;
  bool _closed = false;
  bool _started = false;
  LuaThread._(this.runtime, this.state, this._ref);

  /// Resumes with [args]. Throws [LuaException] on error.
  ResumeResult resume(List<Object?> args) {
    if (_closed) throw const LuaException('coroutine is closed');
    if (!_started) {
      _started = true;
      // The function to run is on the stack; arm the hook above it.
      runtime._armThread(state);
    }
    runtime._resetBudget();
    for (final a in args) {
      state.push(a);
    }
    final nres = calloc<Int>();
    try {
      final status = lua_resume(state.ptr, runtime.main.ptr, args.length, nres);
      final n = nres.value;
      if (status == luaOk || status == luaYield) {
        final top = state.top;
        final values = [for (var i = top - n + 1; i <= top; i++) state.toDart(i)];
        state.pop(n);
        return status == luaOk ? ResumeDone(values) : ResumeYield(values);
      }
      final msg = state.toStr(-1) ?? 'error object is not a string';
      using((arena) => luaL_traceback(runtime.main.ptr, state.ptr, msg.toNativeUtf8(allocator: arena).cast(), 0));
      final tb = runtime.main.toStr(-1) ?? msg;
      runtime.main.pop();
      close();
      throw LuaException(tb);
    } finally {
      calloc.free(nres);
    }
  }

  void close() {
    if (_closed) return;
    _closed = true;
    lua_closethread(state.ptr, runtime.main.ptr);
    runtime.main.unref(_ref);
  }
}

const _prelude = r'''
local N, BUDGET = ...
local sethook = debug.sethook
local pack, unpack = table.pack, table.unpack

-- Sandbox: no file system, process, native module, or debug access.
io, debug, package, require, dofile, loadfile = nil, nil, nil, nil, nil, nil
local clock, time, date, difftime = os.clock, os.time, os.date, os.difftime
os = { clock = clock, time = time, date = date, difftime = difftime }
local raw_load = load
load = function(chunk, name, _, env) return raw_load(chunk, name, "t", env) end
string.dump = nil
local cg = collectgarbage
collectgarbage = function(opt, ...)
  if opt == nil or opt == "collect" or opt == "count" or opt == "step" then return cg(opt, ...) end
end

local count = 0
local function guard() count = count + 1; if count > BUDGET then error("script exceeded its instruction budget", 2) end end
local function arm() sethook(guard, "", 1000000) end
local function reset() count = 0 end

-- Native calls return (true, ...) or (false, message).
local function wrap(f)
  return function(...)
    local r = pack(f(...))
    if r[1] then return unpack(r, 2, r.n) end
    error(r[2], 2)
  end
end

local W = {}
for k, f in pairs(N) do W[k] = wrap(f) end

print = function(...)
  local t = pack(...)
  for i = 1, t.n do t[i] = tostring(t[i]) end
  W.message(table.concat(t, "\t"))
end

return arm, reset, W
''';

/// A sandboxed Lua 5.4 state with Dart-implemented natives.
class LuaRuntime {
  static final Map<int, LuaRuntime> _byId = {};
  static int _nextId = 1;
  static NativeCallable<LuaCFunctionNative>? _dispatcher;

  final int id = _nextId++;
  final LuaState main;
  final List<LuaNative> _natives = [];
  int? _armRef;
  int? _resetRef;
  int? _wrappedRef;
  bool _closed = false;

  /// Instruction budget per resume or call, in units of one million.
  final int budgetMillions;

  LuaRuntime({Map<String, LuaNative> natives = const {}, this.budgetMillions = 2000})
      : main = LuaState(luaL_newstate()) {
    if (main.ptr == nullptr) throw const LuaException('Could not create Lua state');
    _byId[id] = this;
    luaL_openlibs(main.ptr);
    _dispatcher ??= NativeCallable<LuaCFunctionNative>.isolateLocal(_dispatch, exceptionalReturn: 0);
    // Build the natives table.
    lua_createtable(main.ptr, 0, natives.length);
    for (final e in natives.entries) {
      _pushNative(e.value);
      main.setField(-2, e.key);
    }
    main.load(_prelude, 'rover_prelude');
    lua_rotate(main.ptr, -2, 1); // chunk, natives
    main.pushInt(budgetMillions);
    main.pcall(2, 3);
    _wrappedRef = main.ref();
    _resetRef = main.ref();
    _armRef = main.ref();
    _armThread(main);
  }

  bool get isClosed => _closed;

  /// The table of wrapped natives (functions that raise on error), to pass
  /// as an argument to [run].
  LuaRef get wrappedNatives => LuaRef(_wrappedRef!);

  /// Compiles [source] and stores the chunk function (not yet run) in the
  /// registry; returns its reference.
  int loadForRef(String source, {String name = 'chunk'}) {
    main.load(source, name);
    return main.ref();
  }

  /// Runs [source] and stores its first result in the registry.
  int runForRef(String source, {String name = 'chunk', List<Object?> args = const []}) {
    final base = main.top;
    main.load(source, name);
    for (final a in args) {
      main.push(a);
    }
    _resetBudget();
    main.pcall(args.length, 1);
    final r = main.ref();
    main.top = base;
    return r;
  }

  void unref(int ref) => main.unref(ref);

  void _pushNative(LuaNative f) {
    _natives.add(f);
    main.pushInt(id);
    main.pushInt(_natives.length - 1);
    lua_pushcclosure(main.ptr, _dispatcher!.nativeFunction, 2);
  }

  static int _dispatch(LuaStatePtr ptr) {
    final l = LuaState(ptr);
    final rt = _byId[lua_tointegerx(ptr, luaUpvalueIndex(1), nullptr)];
    final idx = lua_tointegerx(ptr, luaUpvalueIndex(2), nullptr);
    if (rt == null || idx < 0 || idx >= rt._natives.length) {
      l.pushBool(false);
      l.pushString('invalid native call');
      return 2;
    }
    final n = l.top;
    try {
      final args = [for (var i = 1; i <= n; i++) l.type(i) == luaTFunction ? LuaFunctionArg(rt, l, i) : l.toDart(i)];
      final results = rt._natives[idx](l, args);
      l.pushBool(true);
      for (final r in results) {
        l.push(r);
      }
      return results.length + 1;
    } on LuaApiError catch (e) {
      l.pushBool(false);
      l.pushString(e.message);
      return 2;
    } catch (e) {
      l.pushBool(false);
      l.pushString('$e');
      return 2;
    }
  }

  /// Installs the instruction-budget hook on [thread] (before it first runs).
  void _armThread(LuaState thread) {
    thread.pushRef(_armRef!);
    final status = lua_pcallk(thread.ptr, 0, 0, 0, 0, nullptr);
    if (status != luaOk) thread.pop();
  }

  /// Resets the instruction budget counter.
  void _resetBudget() {
    main.pushRef(_resetRef!);
    main.pcall(0, 0);
  }

  /// Runs a chunk on the main state; returns its results.
  List<Object?> run(String source, {String name = 'chunk', List<Object?> args = const []}) {
    final base = main.top;
    main.load(source, name);
    for (final a in args) {
      main.push(a);
    }
    _resetBudget();
    main.pcall(args.length, luaMultRet);
    final top = main.top;
    final out = [for (var i = base + 1; i <= top; i++) main.toDart(i)];
    main.top = base;
    return out;
  }

  /// Calls a function stored in the registry on the main state.
  List<Object?> callRef(int ref, List<Object?> args) {
    final base = main.top;
    main.pushRef(ref);
    for (final a in args) {
      main.push(a);
    }
    _resetBudget();
    main.pcall(args.length, luaMultRet);
    final top = main.top;
    final out = [for (var i = base + 1; i <= top; i++) main.toDart(i)];
    main.top = base;
    return out;
  }

  /// Creates a coroutine that will run the function stored at [ref].
  LuaThread newThread(int ref) {
    final t = LuaState(lua_newthread(main.ptr));
    final tref = main.ref();
    t.pushRef(ref);
    return LuaThread._(this, t, tref);
  }

  void close() {
    if (_closed) return;
    _closed = true;
    lua_close(main.ptr);
    _byId.remove(id);
  }
}

/// A Lua function passed as an argument to a native; call [ref] to keep it.
class LuaFunctionArg {
  final LuaRuntime runtime;
  final LuaState _l;
  final int _index;
  LuaFunctionArg(this.runtime, this._l, this._index);

  /// Stores the function in the registry and returns a reference.
  int ref() {
    _l.pushRefSafe(_index);
    return luaL_ref(_l.ptr, luaRegistryIndex);
  }
}

extension on LuaState {
  void pushRefSafe(int idx) => lua_pushvalue(ptr, idx);
}
