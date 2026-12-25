// Hand-written bindings for the subset of the Lua 5.4 C API used by OpenDraft.
// The library is built from third_party/lua-5.4.7 by hook/build.dart.
@DefaultAsset('package:rover_lua/src/ffi/lua_bindings.dart')
library;

import 'dart:ffi';

typedef LuaStatePtr = Pointer<Void>;
typedef LuaCFunctionNative = Int Function(LuaStatePtr);
typedef LuaCFunction = Pointer<NativeFunction<LuaCFunctionNative>>;

const int luaOk = 0;
const int luaYield = 1;
const int luaErrRun = 2;
const int luaErrSyntax = 3;
const int luaErrMem = 4;
const int luaErrErr = 5;

const int luaTNone = -1;
const int luaTNil = 0;
const int luaTBoolean = 1;
const int luaTLightUserdata = 2;
const int luaTNumber = 3;
const int luaTString = 4;
const int luaTTable = 5;
const int luaTFunction = 6;
const int luaTUserdata = 7;
const int luaTThread = 8;

const int luaMultRet = -1;
const int luaRegistryIndex = -1000000 - 1000;
int luaUpvalueIndex(int i) => luaRegistryIndex - i;

@Native<LuaStatePtr Function()>()
external LuaStatePtr luaL_newstate();

@Native<Void Function(LuaStatePtr)>()
external void lua_close(LuaStatePtr l);

@Native<Void Function(LuaStatePtr)>()
external void luaL_openlibs(LuaStatePtr l);

@Native<Int Function(LuaStatePtr, Pointer<Char>, Size, Pointer<Char>, Pointer<Char>)>()
external int luaL_loadbufferx(LuaStatePtr l, Pointer<Char> buff, int size, Pointer<Char> name, Pointer<Char> mode);

@Native<Int Function(LuaStatePtr, Int, Int, Int, IntPtr, Pointer<Void>)>()
external int lua_pcallk(LuaStatePtr l, int nargs, int nresults, int errfunc, int ctx, Pointer<Void> k);

@Native<Int Function(LuaStatePtr, LuaStatePtr, Int, Pointer<Int>)>()
external int lua_resume(LuaStatePtr l, LuaStatePtr from, int narg, Pointer<Int> nres);

@Native<LuaStatePtr Function(LuaStatePtr)>()
external LuaStatePtr lua_newthread(LuaStatePtr l);

@Native<Int Function(LuaStatePtr, LuaStatePtr)>()
external int lua_closethread(LuaStatePtr l, LuaStatePtr from);

@Native<Int Function(LuaStatePtr)>()
external int lua_status(LuaStatePtr l);

@Native<Int Function(LuaStatePtr)>()
external int lua_gettop(LuaStatePtr l);

@Native<Void Function(LuaStatePtr, Int)>()
external void lua_settop(LuaStatePtr l, int idx);

@Native<Void Function(LuaStatePtr, Int)>()
external void lua_pushvalue(LuaStatePtr l, int idx);

@Native<Void Function(LuaStatePtr, Int, Int)>()
external void lua_rotate(LuaStatePtr l, int idx, int n);

@Native<Int Function(LuaStatePtr, Int)>()
external int lua_absindex(LuaStatePtr l, int idx);

@Native<Void Function(LuaStatePtr, LuaStatePtr, Int)>()
external void lua_xmove(LuaStatePtr from, LuaStatePtr to, int n);

@Native<Int Function(LuaStatePtr, Int)>()
external int lua_type(LuaStatePtr l, int idx);

@Native<Int Function(LuaStatePtr, Int)>()
external int lua_isinteger(LuaStatePtr l, int idx);

@Native<Double Function(LuaStatePtr, Int, Pointer<Int>)>()
external double lua_tonumberx(LuaStatePtr l, int idx, Pointer<Int> isnum);

@Native<Int64 Function(LuaStatePtr, Int, Pointer<Int>)>()
external int lua_tointegerx(LuaStatePtr l, int idx, Pointer<Int> isnum);

@Native<Int Function(LuaStatePtr, Int)>()
external int lua_toboolean(LuaStatePtr l, int idx);

@Native<Pointer<Char> Function(LuaStatePtr, Int, Pointer<Size>)>()
external Pointer<Char> lua_tolstring(LuaStatePtr l, int idx, Pointer<Size> len);

@Native<Uint64 Function(LuaStatePtr, Int)>()
external int lua_rawlen(LuaStatePtr l, int idx);

@Native<Void Function(LuaStatePtr)>()
external void lua_pushnil(LuaStatePtr l);

@Native<Void Function(LuaStatePtr, Double)>()
external void lua_pushnumber(LuaStatePtr l, double n);

@Native<Void Function(LuaStatePtr, Int64)>()
external void lua_pushinteger(LuaStatePtr l, int n);

@Native<Pointer<Char> Function(LuaStatePtr, Pointer<Char>, Size)>()
external Pointer<Char> lua_pushlstring(LuaStatePtr l, Pointer<Char> s, int len);

@Native<Void Function(LuaStatePtr, Int)>()
external void lua_pushboolean(LuaStatePtr l, int b);

@Native<Void Function(LuaStatePtr, LuaCFunction, Int)>()
external void lua_pushcclosure(LuaStatePtr l, LuaCFunction fn, int n);

@Native<Void Function(LuaStatePtr, Int, Int)>()
external void lua_createtable(LuaStatePtr l, int narr, int nrec);

@Native<Void Function(LuaStatePtr, Int, Pointer<Char>)>()
external void lua_setfield(LuaStatePtr l, int idx, Pointer<Char> k);

@Native<Int Function(LuaStatePtr, Int, Pointer<Char>)>()
external int lua_getfield(LuaStatePtr l, int idx, Pointer<Char> k);

@Native<Void Function(LuaStatePtr, Pointer<Char>)>()
external void lua_setglobal(LuaStatePtr l, Pointer<Char> name);

@Native<Int Function(LuaStatePtr, Pointer<Char>)>()
external int lua_getglobal(LuaStatePtr l, Pointer<Char> name);

@Native<Int Function(LuaStatePtr, Int, Int64)>()
external int lua_rawgeti(LuaStatePtr l, int idx, int n);

@Native<Void Function(LuaStatePtr, Int, Int64)>()
external void lua_rawseti(LuaStatePtr l, int idx, int n);

@Native<Int Function(LuaStatePtr, Int)>()
external int lua_rawget(LuaStatePtr l, int idx);

@Native<Void Function(LuaStatePtr, Int)>()
external void lua_rawset(LuaStatePtr l, int idx);

@Native<Int Function(LuaStatePtr, Int)>()
external int lua_next(LuaStatePtr l, int idx);

@Native<Int Function(LuaStatePtr, Int)>()
external int luaL_ref(LuaStatePtr l, int t);

@Native<Void Function(LuaStatePtr, Int, Int)>()
external void luaL_unref(LuaStatePtr l, int t, int ref);

@Native<Void Function(LuaStatePtr, LuaStatePtr, Pointer<Char>, Int)>()
external void luaL_traceback(LuaStatePtr l, LuaStatePtr l1, Pointer<Char> msg, int level);
