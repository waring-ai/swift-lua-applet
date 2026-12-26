/*
** Kando's shim over the stock Lua 5.4 sources. See include/kando_lua.h for the contract.
*/
#include "kando_lua.h"

#include <stdatomic.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

#include "lua.h"
#include "lauxlib.h"
#include "lualib.h"

#define KLUA_HOOK_INTERVAL 1000

_Static_assert(KLUA_TNIL == LUA_TNIL && KLUA_TBOOLEAN == LUA_TBOOLEAN && KLUA_TNUMBER == LUA_TNUMBER
               && KLUA_TSTRING == LUA_TSTRING && KLUA_TTABLE == LUA_TTABLE && KLUA_TFUNCTION == LUA_TFUNCTION
               && KLUA_TUSERDATA == LUA_TUSERDATA && KLUA_TTHREAD == LUA_TTHREAD
               && KLUA_TLIGHTUSERDATA == LUA_TLIGHTUSERDATA, "type tags follow lua.h");
_Static_assert(KLUA_OK == LUA_OK && KLUA_ERRRUN == LUA_ERRRUN && KLUA_ERRSYNTAX == LUA_ERRSYNTAX
               && KLUA_ERRMEM == LUA_ERRMEM && KLUA_ERRERR == LUA_ERRERR, "status codes follow lua.h");
_Static_assert(sizeof(lua_Integer) == sizeof(int64_t), "Lua integers are 64-bit");

struct klua_State {
    lua_State *L;
    void *context;
    klua_host_fn host;
    size_t limit;
    size_t used;
    /* Above zero while script code runs; the memory cap applies only then. */
    int enforcing;
    int64_t budget;
    uint64_t deadline;
    int killed;
    atomic_int cancelled;
};

static klua_State *owner(lua_State *L) {
    return *(klua_State **)lua_getextraspace(L);
}

/* ---- Memory ---- */

static void *allocate(void *ud, void *ptr, size_t osize, size_t nsize) {
    klua_State *S = (klua_State *)ud;
    /* For a new block Lua passes the kind of object in osize, not a size. */
    size_t old = ptr ? osize : 0;
    if (nsize == 0) {
        S->used -= old;
        free(ptr);
        return NULL;
    }
    if (nsize > old && S->enforcing > 0 && S->limit > 0 && S->used - old + nsize > S->limit) return NULL;
    void *block = realloc(ptr, nsize);
    if (block) S->used = S->used - old + nsize;
    return block;
}

/* ---- Budget ---- */

static const char *stop_message(int killed) {
    switch (killed) {
    case KLUA_KILLED_BUDGET: return "stopped: the script ran too many instructions";
    case KLUA_KILLED_DEADLINE: return "stopped: the script ran too long";
    default: return "stopped: the script was cancelled";
    }
}

static void count_hook(lua_State *L, lua_Debug *ar) {
    (void)ar;
    klua_State *S = owner(L);
    if (S->killed == KLUA_ALIVE) {
        S->budget -= KLUA_HOOK_INTERVAL;
        if (atomic_load_explicit(&S->cancelled, memory_order_relaxed)) S->killed = KLUA_KILLED_CANCELLED;
        else if (S->budget <= 0) S->killed = KLUA_KILLED_BUDGET;
        else if (S->deadline != 0 && clock_gettime_nsec_np(CLOCK_UPTIME_RAW) > S->deadline) S->killed = KLUA_KILLED_DEADLINE;
    }
    /* Raised again on every later hook, so a script that catches the stop gets nowhere. */
    if (S->killed != KLUA_ALIVE) luaL_error(L, "%s", stop_message(S->killed));
}

/* pcall and xpcall that will not swallow a stop. */
static int guarded_pcall(lua_State *L) {
    luaL_checkany(L, 1);
    int status = lua_pcall(L, lua_gettop(L) - 1, LUA_MULTRET, 0);
    if (status != LUA_OK) {
        if (owner(L)->killed != KLUA_ALIVE) return lua_error(L);
        lua_pushboolean(L, 0);
        lua_insert(L, -2);
        return 2;
    }
    lua_pushboolean(L, 1);
    lua_insert(L, 1);
    return lua_gettop(L);
}

static int guarded_xpcall(lua_State *L) {
    int n = lua_gettop(L);
    luaL_checktype(L, 2, LUA_TFUNCTION);
    lua_pushboolean(L, 1);
    lua_pushvalue(L, 1);
    lua_rotate(L, 3, 2);
    int status = lua_pcall(L, n - 2, LUA_MULTRET, 2);
    if (status != LUA_OK) {
        if (owner(L)->killed != KLUA_ALIVE) return lua_error(L);
        lua_pushboolean(L, 0);
        lua_pushvalue(L, -2);
        return 2;
    }
    return lua_gettop(L) - 2;
}

/*
** Lua switches hooks off while a finalizer runs, so the budget could not stop one. An object is
** only ever marked for finalization here, when its metatable is set, so refusing __gc at this
** point keeps finalizers out of the sandbox altogether.
*/
static int guarded_setmetatable(lua_State *L) {
    if (lua_type(L, 2) == LUA_TTABLE) {
        lua_pushliteral(L, "__gc");
        if (lua_rawget(L, 2) != LUA_TNIL) return luaL_error(L, "finalizers (__gc) are not available to applets");
        lua_pop(L, 1);
    }
    lua_pushvalue(L, lua_upvalueindex(1));
    lua_insert(L, 1);
    lua_call(L, lua_gettop(L) - 1, LUA_MULTRET);
    return lua_gettop(L);
}

/* ---- Setup ---- */

static void remove_global(lua_State *L, const char *name) {
    lua_pushnil(L);
    lua_setglobal(L, name);
}

static int open_sandbox(lua_State *L) {
    luaL_requiref(L, LUA_GNAME, luaopen_base, 1);
    luaL_requiref(L, LUA_TABLIBNAME, luaopen_table, 1);
    luaL_requiref(L, LUA_STRLIBNAME, luaopen_string, 1);
    luaL_requiref(L, LUA_MATHLIBNAME, luaopen_math, 1);
    luaL_requiref(L, LUA_UTF8LIBNAME, luaopen_utf8, 1);
    lua_pop(L, 5);
    /* Anything that reads files, loads code from strings or steers the collector. */
    remove_global(L, "dofile");
    remove_global(L, "loadfile");
    remove_global(L, "load");
    remove_global(L, "collectgarbage");
    remove_global(L, "warn");
    remove_global(L, "print");
    lua_getglobal(L, LUA_STRLIBNAME);
    lua_pushnil(L);
    lua_setfield(L, -2, "dump");
    lua_pop(L, 1);
    lua_getglobal(L, "setmetatable");
    lua_pushcclosure(L, guarded_setmetatable, 1);
    lua_setglobal(L, "setmetatable");
    lua_pushcfunction(L, guarded_pcall);
    lua_setglobal(L, "pcall");
    lua_pushcfunction(L, guarded_xpcall);
    lua_setglobal(L, "xpcall");
    return 0;
}

klua_State *klua_open(size_t memory_limit, klua_host_fn host) {
    klua_State *S = (klua_State *)calloc(1, sizeof(klua_State));
    if (!S) return NULL;
    S->limit = memory_limit;
    S->host = host;
    atomic_init(&S->cancelled, 0);
    S->L = lua_newstate(allocate, S);
    if (!S->L) {
        free(S);
        return NULL;
    }
    *(klua_State **)lua_getextraspace(S->L) = S;
    lua_pushcfunction(S->L, open_sandbox);
    if (lua_pcall(S->L, 0, 0, 0) != LUA_OK) {
        lua_close(S->L);
        free(S);
        return NULL;
    }
    lua_sethook(S->L, count_hook, LUA_MASKCOUNT, KLUA_HOOK_INTERVAL);
    return S;
}

void klua_set_context(klua_State *S, void *context) {
    S->context = context;
}

void klua_close(klua_State *S) {
    lua_close(S->L);
    free(S);
}

void klua_set_budget(klua_State *S, int64_t instructions, uint64_t deadline_uptime_ns) {
    S->budget = instructions;
    S->deadline = deadline_uptime_ns;
    S->killed = atomic_load_explicit(&S->cancelled, memory_order_relaxed) ? KLUA_KILLED_CANCELLED : KLUA_ALIVE;
}

void klua_extend_deadline(klua_State *S, uint64_t nanoseconds) {
    if (S->deadline != 0) S->deadline += nanoseconds;
}

void klua_cancel(klua_State *S) {
    atomic_store_explicit(&S->cancelled, 1, memory_order_relaxed);
}

int klua_killed(klua_State *S) {
    return S->killed;
}

size_t klua_memory_used(klua_State *S) {
    return S->used;
}

/* ---- Protected entry points ---- */

/* Callers read the failure as text, so whatever was raised becomes a string. */
static void normalize_error(lua_State *L, int status) {
    if (status == LUA_OK || lua_type(L, -1) == LUA_TSTRING) return;
    lua_pop(L, 1);
    lua_pushliteral(L, "the script raised an error that is not a string");
}

/*
** A call that ran out of memory leaves what it built behind as garbage, with the state still at
** its cap. Most allocations would collect it when they next fail, but growing the Lua stack never
** does, so the next call could fail for want of memory that is already free to take back.
*/
static void reclaim(klua_State *S, int status) {
    if (status == LUA_ERRMEM && S->enforcing == 0) lua_gc(S->L, LUA_GCCOLLECT);
}

int klua_load(klua_State *S, const uint8_t *source, size_t length, const char *name) {
    S->enforcing++;
    int status = luaL_loadbufferx(S->L, (const char *)source, length, name, "t");
    S->enforcing--;
    normalize_error(S->L, status);
    reclaim(S, status);
    return status;
}

int klua_call(klua_State *S, int nargs, int nresults) {
    S->enforcing++;
    int status = lua_pcall(S->L, nargs, nresults, 0);
    S->enforcing--;
    normalize_error(S->L, status);
    reclaim(S, status);
    return status;
}

/* Runs the host function named by the closure's upvalue and returns its result count, raising its failure. */
static int call_host(lua_State *L) {
    klua_State *S = owner(L);
    int function_id = (int)lua_tointeger(L, lua_upvalueindex(1));
    int enforcing = S->enforcing;
    S->enforcing = 0;
    int results = S->host ? S->host(S->context, S, function_id) : -1;
    S->enforcing = enforcing;
    if (results < 0) {
        /* Prefix the script position of the caller, as error() would. */
        if (lua_type(L, -1) != LUA_TSTRING) lua_pushliteral(L, "host function failed");
        luaL_where(L, 1);
        lua_insert(L, -2);
        lua_concat(L, 2);
        return lua_error(L);
    }
    return results;
}

static int host_trampoline(lua_State *L) {
    return call_host(L);
}

/*
** The host hands back a chunk's source and name, which are compiled here as text, never as bytecode, under the
** script's memory cap. The script gets the compiled function, so it runs code the host chose without ever
** holding load() itself.
*/
static int chunk_trampoline(lua_State *L) {
    int results = call_host(L);
    if (results != 2 || lua_type(L, -2) != LUA_TSTRING || lua_type(L, -1) != LUA_TSTRING) {
        return luaL_error(L, "the host gave no source to compile");
    }
    size_t length = 0;
    const char *source = lua_tolstring(L, -2, &length);
    const char *name = lua_tostring(L, -1);
    if (luaL_loadbufferx(L, source, length, name, "t") != LUA_OK) return lua_error(L);
    return 1;
}

void klua_push_host_function(klua_State *S, int function_id) {
    lua_pushinteger(S->L, function_id);
    lua_pushcclosure(S->L, host_trampoline, 1);
}

void klua_push_chunk_function(klua_State *S, int function_id) {
    lua_pushinteger(S->L, function_id);
    lua_pushcclosure(S->L, chunk_trampoline, 1);
}

/* ---- Raw stack access ---- */

int klua_gettop(klua_State *S) { return lua_gettop(S->L); }
void klua_settop(klua_State *S, int index) { lua_settop(S->L, index); }
int klua_checkstack(klua_State *S, int extra) { return lua_checkstack(S->L, extra); }
int klua_type(klua_State *S, int index) { return lua_type(S->L, index); }
void klua_pushnil(klua_State *S) { lua_pushnil(S->L); }
void klua_pushboolean(klua_State *S, int value) { lua_pushboolean(S->L, value); }
void klua_pushinteger(klua_State *S, int64_t value) { lua_pushinteger(S->L, (lua_Integer)value); }
void klua_pushnumber(klua_State *S, double value) { lua_pushnumber(S->L, value); }

void klua_pushlstring(klua_State *S, const uint8_t *bytes, size_t length) {
    lua_pushlstring(S->L, length ? (const char *)bytes : "", length);
}

void klua_newtable(klua_State *S, int array_size, int field_count) {
    lua_createtable(S->L, array_size, field_count);
}

void klua_rawseti(klua_State *S, int table, int64_t position) {
    lua_rawseti(S->L, table, (lua_Integer)position);
}

void klua_rawsetfield(klua_State *S, int table, const uint8_t *key, size_t length) {
    klua_pushlstring(S, key, length);
    lua_insert(S->L, -2);
    lua_rawset(S->L, table);
}

int klua_rawgeti(klua_State *S, int table, int64_t position) {
    return lua_rawgeti(S->L, table, (lua_Integer)position);
}

int klua_rawgetfield(klua_State *S, int table, const uint8_t *key, size_t length) {
    klua_pushlstring(S, key, length);
    return lua_rawget(S->L, table);
}

int klua_next(klua_State *S, int table) { return lua_next(S->L, table); }
size_t klua_rawlen(klua_State *S, int index) { return (size_t)lua_rawlen(S->L, index); }
int klua_toboolean(klua_State *S, int index) { return lua_toboolean(S->L, index); }
int klua_isinteger(klua_State *S, int index) { return lua_isinteger(S->L, index); }
int64_t klua_tointeger(klua_State *S, int index) { return (int64_t)lua_tointegerx(S->L, index, NULL); }
double klua_tonumber(klua_State *S, int index) { return lua_tonumberx(S->L, index, NULL); }

const uint8_t *klua_tolstring(klua_State *S, int index, size_t *length) {
    if (lua_type(S->L, index) != LUA_TSTRING) return NULL;
    return (const uint8_t *)lua_tolstring(S->L, index, length);
}

void klua_setglobal(klua_State *S, const char *name) {
    lua_rawgeti(S->L, LUA_REGISTRYINDEX, LUA_RIDX_GLOBALS);
    lua_pushstring(S->L, name);
    lua_rotate(S->L, -3, -1);
    lua_rawset(S->L, -3);
    lua_pop(S->L, 1);
}

int klua_getglobal(klua_State *S, const char *name) {
    lua_rawgeti(S->L, LUA_REGISTRYINDEX, LUA_RIDX_GLOBALS);
    lua_pushstring(S->L, name);
    int type = lua_rawget(S->L, -2);
    lua_remove(S->L, -2);
    return type;
}

struct lua_State *klua_native_state(klua_State *S) { return S->L; }

int klua_open_module(klua_State *S, const char *name, klua_module_fn open) {
    lua_pushcfunction(S->L, open);
    int status = lua_pcall(S->L, 0, 1, 0);
    if (status == LUA_OK) klua_setglobal(S, name);
    return status;
}
