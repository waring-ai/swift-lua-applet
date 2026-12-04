#import "LuaMetal.h"
#import "lauxlib.h"

// The host links one Lua VM. All handles and quotas belong to that VM.
#define PIPELINE "lua-metal.pipeline"
#define BUFFER "lua-metal.buffer"
#define TEXTURE "lua-metal.texture"
#define ENCODER "lua-metal.encoder"
#define CONTEXT "lua-metal.context"
enum { SlotCount = 8, MaxBytes = 4096, TextureBudget = 32 << 20 };

typedef struct {
    CFTypeRef object;
    size_t cost;
    size_t *usage;
} MetalHandle;

typedef struct {
    MetalHandle handle;
    NSUInteger vertex[SlotCount], fragment[SlotCount];
} Pipeline;

typedef struct {
    __unsafe_unretained id<MTLRenderCommandEncoder> encoder;
    Pipeline *pipeline;
    NSUInteger commands;
    NSUInteger vertex[SlotCount], fragment[SlotCount];
    NSUInteger draws, vertices, uploadedBytes;
} Encoding;

typedef struct {
    CFTypeRef queue;
    size_t textureBytes, bufferBytes, pipelines;
    BOOL rendering;
} Context;

static int releaseHandle(lua_State *L) {
    MetalHandle *handle = lua_touserdata(L, 1);
    if (handle->object) {
        CFRelease(handle->object);
        *handle->usage -= handle->cost;
        handle->object = NULL;
    }
    return 0;
}

static int releaseContext(lua_State *L) {
    Context *context = lua_touserdata(L, 1);
    if (context->queue) CFRelease(context->queue);
    return 0;
}

static void *newHandle(lua_State *L, const char *type, size_t size) {
    void *handle = lua_newuserdatauv(L, size, 1);
    memset(handle, 0, size);
    luaL_setmetatable(L, type);
    lua_pushvalue(L, lua_upvalueindex(1));
    lua_setiuservalue(L, -2, 1);
    return handle;
}

static id<MTLCommandQueue> queueFor(Context *context) {
    if (!context->queue) {
        id<MTLCommandQueue> queue = [MTLCreateSystemDefaultDevice() newCommandQueue];
        if (queue) context->queue = CFRetain((__bridge CFTypeRef)queue);
    }
    return (__bridge id<MTLCommandQueue>)context->queue;
}

static BOOL bindings(NSArray<id<MTLBinding>> *bindings, NSUInteger sizes[SlotCount]) {
    for (id<MTLBinding> binding in bindings) {
        if (!binding.used) continue;
        if (binding.type != MTLBindingTypeBuffer || binding.index >= SlotCount ||
            binding.access != MTLBindingAccessReadOnly) return NO;
        id<MTLBufferBinding> buffer = (id<MTLBufferBinding>)binding;
        if (!buffer.bufferDataSize || buffer.bufferDataSize > MaxBytes ||
            buffer.bufferDataType == MTLDataTypePointer) return NO;
        sizes[binding.index] = buffer.bufferDataSize;
    }
    return YES;
}

static int makePipeline(lua_State *L) {
    Context *context = lua_touserdata(L, lua_upvalueindex(1));
    size_t length;
    const char *bytes = luaL_checklstring(L, 1, &length);
    const char *vertex = luaL_checkstring(L, 2);
    const char *fragment = luaL_checkstring(L, 3);
    luaL_argcheck(L, length && length <= 65536, 1, "expected 1 to 65536 bytes of Metal source");
    if (context->pipelines >= 32) lua_gc(L, LUA_GCCOLLECT);
    if (context->pipelines >= 32) return luaL_error(L, "Metal pipeline limit reached");
    char failure[2048] = {0};
    Pipeline *pipeline = newHandle(L, PIPELINE, sizeof(Pipeline));
    @autoreleasepool {
        id<MTLDevice> device = queueFor(context).device;
        NSString *source = [[NSString alloc] initWithBytes:bytes length:length encoding:NSUTF8StringEncoding];
        NSString *vertexName = [NSString stringWithUTF8String:vertex];
        NSString *fragmentName = [NSString stringWithUTF8String:fragment];
        if (!device || !source || !vertexName || !fragmentName) {
            strlcpy(failure, "Metal unavailable or shader source/name is invalid UTF-8", sizeof(failure));
        } else {
            NSError *error = nil;
            id<MTLLibrary> library = [device newLibraryWithSource:source options:nil error:&error];
            MTLRenderPipelineDescriptor *desc = [MTLRenderPipelineDescriptor new];
            desc.vertexFunction = [library newFunctionWithName:vertexName];
            desc.fragmentFunction = [library newFunctionWithName:fragmentName];
            desc.colorAttachments[0].pixelFormat = MTLPixelFormatBGRA8Unorm;
            MTLRenderPipelineReflection *reflection = nil;
            id<MTLRenderPipelineState> state = nil;
            if (desc.vertexFunction && desc.fragmentFunction &&
                desc.vertexFunction.functionType == MTLFunctionTypeVertex &&
                desc.fragmentFunction.functionType == MTLFunctionTypeFragment) {
                state = [device newRenderPipelineStateWithDescriptor:desc options:MTLPipelineOptionBindingInfo
                                                          reflection:&reflection error:&error];
            }
            if (!state) strlcpy(failure, error.localizedDescription.UTF8String ?: "Invalid Metal entry points", sizeof(failure));
            else if (!reflection || !bindings(reflection.vertexBindings, pipeline->vertex) ||
                     !bindings(reflection.fragmentBindings, pipeline->fragment)) {
                strlcpy(failure, "Shaders accept fixed-size read-only buffers at slots 0 through 7", sizeof(failure));
            } else {
                pipeline->handle = (MetalHandle){ CFRetain((__bridge CFTypeRef)state), 1, &context->pipelines };
                context->pipelines++;
            }
        }
    }
    return pipeline->handle.object ? 1 : luaL_error(L, "%s", failure);
}

static Encoding *active(lua_State *L) {
    Encoding *scope = luaL_checkudata(L, 1, ENCODER);
    if (!scope->encoder) luaL_error(L, "Metal render encoder has ended");
    if (++scope->commands > 4096) luaL_error(L, "Metal encoder command limit reached");
    return scope;
}

static int setBytes(lua_State *L, BOOL vertex) {
    Encoding *scope = active(L);
    lua_Integer slot = luaL_checkinteger(L, 2);
    size_t count;
    const char *bytes = luaL_checklstring(L, 3, &count);
    luaL_argcheck(L, slot >= 0 && slot < SlotCount, 2, "slot must be 0 through 7");
    luaL_argcheck(L, count && count <= MaxBytes, 3, "expected 1 through 4096 packed bytes");
    if (scope->uploadedBytes + count > (1 << 20)) return luaL_error(L, "Metal pass upload limit reached");
    scope->uploadedBytes += count;
    if (vertex) {
        [scope->encoder setVertexBytes:bytes length:count atIndex:slot];
        scope->vertex[slot] = count;
    } else {
        [scope->encoder setFragmentBytes:bytes length:count atIndex:slot];
        scope->fragment[slot] = count;
    }
    return 0;
}

static int makeBuffer(lua_State *L) {
    Context *context = lua_touserdata(L, lua_upvalueindex(1));
    size_t count;
    const char *bytes = luaL_checklstring(L, 1, &count);
    luaL_argcheck(L, count && count <= (4 << 20), 1, "expected 1 byte through 4 MiB");
    size_t cost = (count + 4095) & ~(size_t)4095;
    if (context->bufferBytes + cost > TextureBudget) lua_gc(L, LUA_GCCOLLECT);
    if (context->bufferBytes + cost > TextureBudget) return luaL_error(L, "Metal buffer limit reached");
    MetalHandle *handle = newHandle(L, BUFFER, sizeof(MetalHandle));
    @autoreleasepool {
        id<MTLBuffer> buffer = [queueFor(context).device newBufferWithBytes:bytes length:count
                                                                    options:MTLResourceStorageModeShared];
        if (buffer) {
            *handle = (MetalHandle){ CFRetain((__bridge CFTypeRef)buffer), cost, &context->bufferBytes };
            context->bufferBytes += cost;
        }
    }
    return handle->object ? 1 : luaL_error(L, "Unable to allocate Metal buffer");
}

static int setBuffer(lua_State *L, BOOL vertex) {
    Encoding *scope = active(L);
    lua_Integer slot = luaL_checkinteger(L, 2);
    MetalHandle *handle = luaL_checkudata(L, 3, BUFFER);
    lua_Integer offset = luaL_optinteger(L, 4, 0);
    id<MTLBuffer> buffer = (__bridge id<MTLBuffer>)handle->object;
    luaL_argcheck(L, slot >= 0 && slot < SlotCount, 2, "slot must be 0 through 7");
    luaL_argcheck(L, offset >= 0 && (NSUInteger)offset < buffer.length && offset % 256 == 0,
                  4, "offset must be inside the buffer and aligned to 256 bytes");
    if (vertex) {
        [scope->encoder setVertexBuffer:buffer offset:offset atIndex:slot];
        scope->vertex[slot] = buffer.length - offset;
    } else {
        [scope->encoder setFragmentBuffer:buffer offset:offset atIndex:slot];
        scope->fragment[slot] = buffer.length - offset;
    }
    return 0;
}

static int setVertexBuffer(lua_State *L) { return setBuffer(L, YES); }
static int setFragmentBuffer(lua_State *L) { return setBuffer(L, NO); }

static int setVertexBytes(lua_State *L) { return setBytes(L, YES); }
static int setFragmentBytes(lua_State *L) { return setBytes(L, NO); }

static int draw(lua_State *L) {
    static const char *const modes[] = {"point", "line", "lineStrip", "triangle", "triangleStrip", NULL};
    static const MTLPrimitiveType types[] = { MTLPrimitiveTypePoint, MTLPrimitiveTypeLine, MTLPrimitiveTypeLineStrip,
                                              MTLPrimitiveTypeTriangle, MTLPrimitiveTypeTriangleStrip };
    Encoding *scope = active(L);
    int mode = luaL_checkoption(L, 2, NULL, modes);
    lua_Integer start = luaL_checkinteger(L, 3), count = luaL_checkinteger(L, 4);
    luaL_argcheck(L, start >= 0 && start <= 65535, 3, "invalid vertex start");
    luaL_argcheck(L, count > 0 && count <= 65535, 4, "invalid vertex count");
    if (scope->draws >= 256 || scope->vertices + count > 262144) return luaL_error(L, "Metal draw limit reached");
    for (int i = 0; i < SlotCount; i++) {
        if (scope->vertex[i] < scope->pipeline->vertex[i] || scope->fragment[i] < scope->pipeline->fragment[i])
            return luaL_error(L, "missing or short Metal shader buffer at slot %d", i);
    }
    scope->draws++;
    scope->vertices += count;
    [scope->encoder drawPrimitives:types[mode] vertexStart:start vertexCount:count];
    return 0;
}

static int render(lua_State *L) {
    Context *context = lua_touserdata(L, lua_upvalueindex(1));
    Pipeline *pipeline = luaL_checkudata(L, 1, PIPELINE);
    lua_Integer width = luaL_checkinteger(L, 2), height = luaL_checkinteger(L, 3);
    luaL_argcheck(L, width > 0 && width <= 2048, 2, "width must be 1 through 2048");
    luaL_argcheck(L, height > 0 && height <= 2048, 3, "height must be 1 through 2048");
    luaL_checktype(L, 4, LUA_TFUNCTION);
    if (context->rendering) return luaL_error(L, "nested Metal passes are unavailable");
    size_t cost = ((width * 4 + 255) & ~(size_t)255) * height;
    if (cost < 4096) cost = 4096;
    if (context->textureBytes + cost > TextureBudget) lua_gc(L, LUA_GCCOLLECT);
    if (context->textureBytes + cost > TextureBudget) return luaL_error(L, "Metal texture limit reached");
    MetalHandle *output = newHandle(L, TEXTURE, sizeof(MetalHandle));
    Encoding *scope = lua_newuserdatauv(L, sizeof(Encoding), 0);
    memset(scope, 0, sizeof(*scope));
    luaL_setmetatable(L, ENCODER);
    lua_pushvalue(L, 4);
    lua_pushvalue(L, -2);
    BOOL ok = NO;
    char failure[2048] = {0};
    @autoreleasepool {
        id<MTLCommandQueue> queue = queueFor(context);
        MTLTextureDescriptor *desc = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm
                                                                                        width:width height:height mipmapped:NO];
        desc.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
        id<MTLTexture> texture = [queue.device newTextureWithDescriptor:desc];
        MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
        pass.colorAttachments[0].texture = texture;
        pass.colorAttachments[0].loadAction = MTLLoadActionClear;
        pass.colorAttachments[0].storeAction = MTLStoreActionStore;
        id<MTLCommandBuffer> command = [queue commandBuffer];
        id<MTLRenderCommandEncoder> encoder = texture ? [command renderCommandEncoderWithDescriptor:pass] : nil;
        if (!encoder) strlcpy(failure, "Unable to allocate Metal render target", sizeof(failure));
        else {
            [encoder setRenderPipelineState:(__bridge id<MTLRenderPipelineState>)pipeline->handle.object];
            scope->pipeline = pipeline;
            scope->encoder = encoder;
            context->rendering = YES;
            int status = lua_pcall(L, 1, 0, 0);
            context->rendering = NO;
            scope->encoder = nil;
            [encoder endEncoding];
            if (status == LUA_OK) {
                [command commit];
                [command waitUntilCompleted];
                if (command.status == MTLCommandBufferStatusCompleted) {
                    output->object = CFRetain((__bridge CFTypeRef)texture);
                    output->usage = &context->textureBytes;
                    output->cost = cost;
                    context->textureBytes += cost;
                    ok = YES;
                } else strlcpy(failure, command.error.localizedDescription.UTF8String ?: "Metal command failed", sizeof(failure));
            }
        }
    }
    if (failure[0]) return luaL_error(L, "%s", failure);
    if (!ok) return lua_error(L);
    lua_pop(L, 1); // Encoder. The result texture is now on top.
    return 1;
}

id<MTLTexture> lm_texture(lua_State *L, int index) {
    MetalHandle *handle = luaL_testudata(L, index, TEXTURE);
    return handle ? (__bridge id<MTLTexture>)handle->object : nil;
}

// Copy through a shared staging buffer so private and discrete-GPU textures also work.
static int readPixels(lua_State *L) {
    MetalHandle *handle = luaL_checkudata(L, 1, TEXTURE);
    lua_getiuservalue(L, 1, 1);
    Context *context = luaL_checkudata(L, -1, CONTEXT);
    __unsafe_unretained id<MTLTexture> texture = (__bridge id<MTLTexture>)handle->object;
    size_t row = texture.width * 4;
    size_t stride = (row + 255) & ~(size_t)255;
    luaL_Buffer result;
    char *bytes = luaL_buffinitsize(L, &result, row * texture.height);
    BOOL copied = NO;
    @autoreleasepool {
        id<MTLCommandQueue> queue = queueFor(context);
        id<MTLBuffer> staging = [queue.device newBufferWithLength:stride * texture.height
                                                          options:MTLResourceStorageModeShared];
        id<MTLCommandBuffer> command = [queue commandBuffer];
        id<MTLBlitCommandEncoder> blit = staging ? [command blitCommandEncoder] : nil;
        if (blit) {
            [blit copyFromTexture:texture sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0, 0, 0)
                       sourceSize:MTLSizeMake(texture.width, texture.height, 1) toBuffer:staging destinationOffset:0
               destinationBytesPerRow:stride destinationBytesPerImage:stride * texture.height];
            [blit endEncoding];
            [command commit];
            [command waitUntilCompleted];
            if (command.status == MTLCommandBufferStatusCompleted) {
                for (NSUInteger y = 0; y < texture.height; y++)
                    memcpy(bytes + y * row, (const char *)staging.contents + y * stride, row);
                copied = YES;
            }
        }
    }
    if (!copied) return luaL_error(L, "Metal texture readback failed");
    luaL_pushresultsize(&result, row * texture.height);
    return 1;
}

static void metatable(lua_State *L, const char *name, lua_CFunction gc) {
    luaL_newmetatable(L, name);
    lua_pushboolean(L, 0);
    lua_setfield(L, -2, "__metatable");
    if (gc) {
        lua_pushcfunction(L, gc);
        lua_setfield(L, -2, "__gc");
    }
    lua_pop(L, 1);
}

int luaopen_metal(lua_State *L) {
    luaL_checkversion(L);
    metatable(L, CONTEXT, releaseContext);
    metatable(L, BUFFER, releaseHandle);
    metatable(L, PIPELINE, releaseHandle);
    metatable(L, TEXTURE, releaseHandle);
    luaL_getmetatable(L, TEXTURE);
    lua_newtable(L);
    lua_pushcfunction(L, readPixels);
    lua_setfield(L, -2, "readPixels");
    lua_setfield(L, -2, "__index");
    lua_pop(L, 1);
    metatable(L, ENCODER, NULL);
    luaL_getmetatable(L, ENCODER);
    const luaL_Reg methods[] = {
        {"setVertexBuffer", setVertexBuffer}, {"setFragmentBuffer", setFragmentBuffer},
        {"setVertexBytes", setVertexBytes}, {"setFragmentBytes", setFragmentBytes}, {"drawPrimitives", draw}, {NULL, NULL}
    };
    luaL_newlib(L, methods);
    lua_setfield(L, -2, "__index");
    lua_pop(L, 1);
    lua_newtable(L);
    Context *context = lua_newuserdatauv(L, sizeof(Context), 0);
    memset(context, 0, sizeof(*context));
    luaL_setmetatable(L, CONTEXT);
    const luaL_Reg functions[] = {{"makeBuffer", makeBuffer}, {"makeRenderPipelineState", makePipeline}, {"render", render}, {NULL, NULL}};
    luaL_setfuncs(L, functions, 1);
    return 1;
}
