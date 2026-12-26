/*
** The whole C surface Swift sees. Most of Lua's own API is macros Swift cannot import, and any
** Lua call that can raise would longjmp through Swift frames, so Swift gets only these functions:
** protected entry points (load, call) and raw stack accessors that never raise.
**
** Memory: the cap passed to klua_open applies only while script code runs. While the host is
** pushing or reading values the allocator never refuses, so no call below can raise a memory
** error into Swift. The host bounds what it pushes instead.
*/
#ifndef kando_lua_h
#define kando_lua_h

#include <stddef.h>
#include <stdint.h>

typedef struct klua_State klua_State;

/*
** A host function called from a script. Arguments are stack slots 1...klua_gettop. Return the
** number of results pushed, or -1 with an error string on top; the C trampoline then raises it
** as a Lua error, so the unwinding starts in C.
*/
typedef int (*klua_host_fn)(void *context, klua_State *S, int function_id);

enum {
    KLUA_TNIL = 0, KLUA_TBOOLEAN = 1, KLUA_TLIGHTUSERDATA = 2, KLUA_TNUMBER = 3, KLUA_TSTRING = 4,
    KLUA_TTABLE = 5, KLUA_TFUNCTION = 6, KLUA_TUSERDATA = 7, KLUA_TTHREAD = 8
};

enum { KLUA_OK = 0, KLUA_ERRRUN = 2, KLUA_ERRSYNTAX = 3, KLUA_ERRMEM = 4, KLUA_ERRERR = 5 };

enum { KLUA_ALIVE = 0, KLUA_KILLED_BUDGET = 1, KLUA_KILLED_DEADLINE = 2, KLUA_KILLED_CANCELLED = 3 };

/* Opens a sandboxed state: base, table, string, math and utf8 only. NULL when out of memory. */
klua_State *klua_open(size_t memory_limit, klua_host_fn host);
void klua_set_context(klua_State *S, void *context);
void klua_close(klua_State *S);

struct lua_State;
typedef int (*klua_module_fn)(struct lua_State *);
int klua_open_module(klua_State *S, const char *name, klua_module_fn open);
struct lua_State *klua_native_state(klua_State *S);

/*
** Arms the next klua_load or klua_call: at most this many VM instructions, and no later than the
** uptime deadline in nanoseconds (0 for none). Clears an earlier budget or deadline stop.
*/
void klua_set_budget(klua_State *S, int64_t instructions, uint64_t deadline_uptime_ns);
/* Moves an armed deadline back, for time a host function spent waiting on something else. */
void klua_extend_deadline(klua_State *S, uint64_t nanoseconds);
/* Stops the state for good. Safe from any thread. */
void klua_cancel(klua_State *S);
int klua_killed(klua_State *S);
size_t klua_memory_used(klua_State *S);

/* Compiles a text chunk and leaves it on the stack; on failure leaves the message instead. */
int klua_load(klua_State *S, const uint8_t *source, size_t length, const char *name);
/* Protected call. On failure the top of the stack is always a string. nresults -1 keeps all. */
int klua_call(klua_State *S, int nargs, int nresults);
void klua_push_host_function(klua_State *S, int function_id);
/*
** Like a host function, but the host must return exactly two strings, a chunk's source and its name, and the
** script receives the chunk compiled as text (binary chunks are refused) or a Lua error at the calling line.
*/
void klua_push_chunk_function(klua_State *S, int function_id);

/* Raw stack access. None of these raise; push only after klua_checkstack. */
int klua_gettop(klua_State *S);
void klua_settop(klua_State *S, int index);
int klua_checkstack(klua_State *S, int extra);
int klua_type(klua_State *S, int index);
void klua_pushnil(klua_State *S);
void klua_pushboolean(klua_State *S, int value);
void klua_pushinteger(klua_State *S, int64_t value);
void klua_pushnumber(klua_State *S, double value);
void klua_pushlstring(klua_State *S, const uint8_t *bytes, size_t length);
void klua_newtable(klua_State *S, int array_size, int field_count);
/* Both pop the value on top into the table at an absolute index. */
void klua_rawseti(klua_State *S, int table, int64_t position);
void klua_rawsetfield(klua_State *S, int table, const uint8_t *key, size_t length);
/* Both push the value and return its type. */
int klua_rawgeti(klua_State *S, int table, int64_t position);
int klua_rawgetfield(klua_State *S, int table, const uint8_t *key, size_t length);
/* Pops a key, pushes the next key and value; 0 at the end. Pass only keys it returned, or nil. */
int klua_next(klua_State *S, int table);
size_t klua_rawlen(klua_State *S, int index);
int klua_toboolean(klua_State *S, int index);
int klua_isinteger(klua_State *S, int index);
int64_t klua_tointeger(klua_State *S, int index);
double klua_tonumber(klua_State *S, int index);
/* NULL unless the slot holds a string; numbers are never converted in place. */
const uint8_t *klua_tolstring(klua_State *S, int index, size_t *length);
/* Globals, bypassing any metatable a script put on the globals table. */
void klua_setglobal(klua_State *S, const char *name);
int klua_getglobal(klua_State *S, const char *name);

#endif
