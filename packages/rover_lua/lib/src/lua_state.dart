import 'dart:convert';
import 'dart:ffi';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

import 'ffi/lua_bindings.dart';

/// Error raised by Lua code (syntax or runtime).
class LuaException implements Exception {
  final String message;
  const LuaException(this.message);
  @override
  String toString() => message;
}

/// A registry reference; pushing it pushes the referenced value.
class LuaRef {
  final int ref;
  const LuaRef(this.ref);
}

/// A thin, allocation-safe view over a `lua_State*` (main state or thread).
///
/// Never call functions here that can raise a Lua error from inside a Dart
/// callback invoked by Lua; errors must be returned to the Lua-side wrapper.
class LuaState {
  final LuaStatePtr ptr;
  const LuaState(this.ptr);

  int get top => lua_gettop(ptr);
  set top(int i) => lua_settop(ptr, i);
  void pop([int n = 1]) => lua_settop(ptr, -n - 1);
  int type(int idx) => lua_type(ptr, idx);
  int abs(int idx) => lua_absindex(ptr, idx);

  T _withCString<T>(String s, T Function(Pointer<Char> p, int len) f) {
    final bytes = utf8.encode(s);
    final p = malloc<Uint8>(bytes.length + 1);
    try {
      p.asTypedList(bytes.length + 1)
        ..setAll(0, bytes)
        ..[bytes.length] = 0;
      return f(p.cast(), bytes.length);
    } finally {
      malloc.free(p);
    }
  }

  void pushString(String s) => _withCString(s, (p, n) => lua_pushlstring(ptr, p, n));
  void pushNil() => lua_pushnil(ptr);
  void pushBool(bool b) => lua_pushboolean(ptr, b ? 1 : 0);
  void pushInt(int i) => lua_pushinteger(ptr, i);
  void pushDouble(double d) => lua_pushnumber(ptr, d);

  void setField(int idx, String key) => _withCString(key, (p, _) => lua_setfield(ptr, idx, p));
  int getField(int idx, String key) => _withCString(key, (p, _) => lua_getfield(ptr, idx, p));
  void setGlobal(String name) => _withCString(name, (p, _) => lua_setglobal(ptr, p));
  int getGlobal(String name) => _withCString(name, (p, _) => lua_getglobal(ptr, p));

  /// Pushes a Dart value: null, bool, num, String, List (array table),
  /// Map (record table).
  void push(Object? v) {
    switch (v) {
      case null:
        pushNil();
      case LuaRef():
        pushRef(v.ref);
      case bool():
        pushBool(v);
      case int():
        pushInt(v);
      case double():
        pushDouble(v);
      case String():
        pushString(v);
      case List<Object?>():
        lua_createtable(ptr, v.length, 0);
        for (var i = 0; i < v.length; i++) {
          push(v[i]);
          lua_rawseti(ptr, -2, i + 1);
        }
      case Map<Object?, Object?>():
        lua_createtable(ptr, 0, v.length);
        for (final e in v.entries) {
          push(e.key);
          push(e.value);
          lua_rawset(ptr, -3);
        }
      default:
        pushString(v.toString());
    }
  }

  String? toStr(int idx) {
    final t = type(idx);
    if (t != luaTString && t != luaTNumber) return null;
    return using((arena) {
      final len = arena<Size>();
      final p = lua_tolstring(ptr, idx, len);
      if (p == nullptr) return null;
      return utf8.decode(Uint8List.fromList(p.cast<Uint8>().asTypedList(len.value)), allowMalformed: true);
    });
  }

  double? toDouble(int idx) {
    if (type(idx) != luaTNumber) return null;
    return lua_tonumberx(ptr, idx, nullptr);
  }

  /// Converts the value at [idx] to Dart. Tables with keys 1..n become
  /// lists; other tables become maps with string keys.
  Object? toDart(int idx, [int depth = 0]) {
    final i = abs(idx);
    switch (type(i)) {
      case luaTNil || luaTNone:
        return null;
      case luaTBoolean:
        return lua_toboolean(ptr, i) != 0;
      case luaTNumber:
        return lua_isinteger(ptr, i) != 0 ? lua_tointegerx(ptr, i, nullptr) : lua_tonumberx(ptr, i, nullptr);
      case luaTString:
        return toStr(i);
      case luaTTable:
        if (depth > 32) return null;
        final map = <Object?, Object?>{};
        lua_pushnil(ptr);
        while (lua_next(ptr, i) != 0) {
          final k = type(-2) == luaTString || type(-2) == luaTNumber ? toDart(-2, depth + 1) : null;
          if (k != null) map[k] = toDart(-1, depth + 1);
          pop();
        }
        final n = map.length;
        var isList = true;
        for (var k = 1; k <= n; k++) {
          if (!map.containsKey(k)) {
            isList = false;
            break;
          }
        }
        if (isList && n > 0) return [for (var k = 1; k <= n; k++) map[k]];
        return {for (final e in map.entries) '${e.key}': e.value};
      default:
        return '<${_typeName(type(i))}>';
    }
  }

  static String _typeName(int t) => switch (t) {
        luaTFunction => 'function',
        luaTUserdata || luaTLightUserdata => 'userdata',
        luaTThread => 'thread',
        _ => 'value',
      };

  /// Loads a chunk; throws [LuaException] on syntax errors.
  void load(String source, String chunkName) {
    final status = _withCString(source, (src, n) {
      return _withCString('=$chunkName', (name, _) {
        return _withCString('t', (mode, _) => luaL_loadbufferx(ptr, src, n, name, mode));
      });
    });
    if (status != luaOk) {
      final msg = toStr(-1) ?? 'load error';
      pop();
      throw LuaException(msg);
    }
  }

  /// Calls the function below [nargs] arguments; throws [LuaException] with a
  /// traceback on error.
  void pcall(int nargs, int nresults) {
    final status = lua_pcallk(ptr, nargs, nresults, 0, 0, nullptr);
    if (status != luaOk) {
      final msg = toStr(-1) ?? 'error object is not a string';
      pop();
      throw LuaException(msg);
    }
  }

  int ref() => luaL_ref(ptr, luaRegistryIndex);
  void unref(int r) => luaL_unref(ptr, luaRegistryIndex, r);
  void pushRef(int r) => lua_rawgeti(ptr, luaRegistryIndex, r);
}
