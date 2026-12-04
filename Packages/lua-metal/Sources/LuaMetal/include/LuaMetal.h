#pragma once
struct lua_State;
// Lua 5.4 module entry point. The embedding host supplies the Lua runtime.
int luaopen_metal(struct lua_State * _Null_unspecified L);
#ifdef __OBJC__
#import <Metal/Metal.h>
// Borrowed texture. The value in the indicated stack slot anchors its lifetime.
id<MTLTexture> _Nullable lm_texture(struct lua_State * _Nonnull L, int index);
#endif
