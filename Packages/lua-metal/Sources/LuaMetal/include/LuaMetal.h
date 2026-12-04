#pragma once
struct lua_State;
// Lua 5.4 module entry point. The embedding host supplies the Lua runtime.
int luaopen_metal(struct lua_State * _Null_unspecified L);
#ifdef __OBJC__
#import <Metal/Metal.h>
// Borrowed texture. The value in the indicated stack slot anchors its lifetime.
id<MTLTexture> _Nullable lm_texture(struct lua_State * _Nonnull L, int index);
// Render callbacks use this command buffer until end_frame. The host owns the returned
// command and target throughout encoding. Submit only after a successful callback and end_frame.
// Release frame resource pins on the owning Lua thread after completion or discard.
id<MTLCommandBuffer> _Nullable lm_begin_frame(struct lua_State * _Nonnull L, id<MTLTexture> _Nonnull target);
BOOL lm_end_frame(struct lua_State * _Nonnull L);
void lm_release_frame(struct lua_State * _Nonnull L, id<MTLCommandBuffer> _Nonnull command);
#endif
