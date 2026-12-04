#import "LuaMetalInternal.h"

BOOL supportedTextureType(MTLTextureType type) {
    return type == MTLTextureType2D || type == MTLTextureType2DArray ||
           type == MTLTextureTypeCube || type == MTLTextureType3D;
}

static id<MTLTexture> textureStorage(id<MTLTexture> texture) {
    while (texture.parentTexture) texture = texture.parentTexture;
    return texture;
}

BOOL texturesAlias(id<MTLTexture> first, id<MTLTexture> second) {
    return first && second && textureStorage(first) == textureStorage(second);
}

static NSUInteger fieldInteger(lua_State *L, int table, const char *key,
                               NSUInteger fallback, NSUInteger minimum, NSUInteger maximum) {
    lua_pushstring(L, key);
    lua_rawget(L, table);
    lua_Integer value = luaL_optinteger(L, -1, fallback);
    lua_pop(L, 1);
    if (value < 0 || (NSUInteger)value < minimum || (NSUInteger)value > maximum)
        luaL_argerror(L, table, lua_pushfstring(L, "%s must be between %d and %d", key, (int)minimum, (int)maximum));
    return (NSUInteger)value;
}

static BOOL fieldBoolean(lua_State *L, const char *key) {
    lua_pushstring(L, key);
    lua_rawget(L, 1);
    if (!lua_isnil(L, -1) && !lua_isboolean(L, -1))
        luaL_argerror(L, 1, lua_pushfstring(L, "%s must be a boolean", key));
    BOOL value = lua_toboolean(L, -1);
    lua_pop(L, 1);
    return value;
}

static MTLTextureType fieldType(lua_State *L, int table, const char *fallback) {
    static const char *const names[] = {"2d", "2dArray", "cube", "3d", NULL};
    static const MTLTextureType types[] = { MTLTextureType2D, MTLTextureType2DArray, MTLTextureTypeCube, MTLTextureType3D };
    lua_pushliteral(L, "type");
    lua_rawget(L, table);
    MTLTextureType result = types[luaL_checkoption(L, -1, fallback, names)];
    lua_pop(L, 1);
    return result;
}

static NSUInteger sizeAtLevel(NSUInteger base, NSUInteger level) {
    return MAX(1, base >> level);
}

static NSUInteger sliceCount(MTLTextureType type, NSUInteger arrayLength) {
    if (type == MTLTextureTypeCube) return 6;
    if (type == MTLTextureType2DArray) return arrayLength;
    return 1;
}

static size_t alignedRow(NSUInteger row) {
    return (row + 255) & ~(size_t)255;
}

static void checkTextureBudget(lua_State *L, Context *context, NSUInteger cost) {
    if (cost > ResourceBudget) luaL_error(L, "Metal texture limit reached");
    if (context->textureBytes + cost > ResourceBudget) lua_gc(L, LUA_GCCOLLECT);
    if (context->textureBytes + cost > ResourceBudget) luaL_error(L, "Metal texture limit reached");
}

static void retainTexture(MetalHandle *handle, Context *context, id<MTLTexture> texture, NSUInteger cost) {
    *handle = (MetalHandle){ CFRetain((__bridge CFTypeRef)texture), cost, &context->textureBytes };
    context->textureBytes += cost;
}

int makeTextureDescriptor(lua_State *L) {
    luaL_checktype(L, 1, LUA_TTABLE);
    Context *context = lua_touserdata(L, lua_upvalueindex(1));
    MTLTextureType type = fieldType(L, 1, "2d");
    NSUInteger maxDimension = type == MTLTextureType3D ? 512 : 2048;
    NSUInteger width = fieldInteger(L, 1, "width", 0, 1, maxDimension);
    NSUInteger height = fieldInteger(L, 1, "height", type == MTLTextureTypeCube ? width : 0, 1, maxDimension);
    NSUInteger depth = fieldInteger(L, 1, "depth", 1, 1, type == MTLTextureType3D ? maxDimension : 1);
    NSUInteger arrays = fieldInteger(L, 1, "arrayLength", 1, 1, type == MTLTextureType2DArray ? 2048 : 1);
    luaL_argcheck(L, type != MTLTextureTypeCube || width == height, 1, "cube faces must be square");

    NSUInteger maxLevels = 1;
    for (NSUInteger extent = MAX(MAX(width, height), depth); extent > 1; extent >>= 1) maxLevels++;
    NSUInteger levels = fieldInteger(L, 1, "mipmapLevelCount", 1, 1, maxLevels);
    static const char *const names[] = {"bgra8Unorm", "rg16Float", "rgba16Float", NULL};
    static const MTLPixelFormat formats[] = { MTLPixelFormatBGRA8Unorm, MTLPixelFormatRG16Float, MTLPixelFormatRGBA16Float };
    lua_pushliteral(L, "pixelFormat");
    lua_rawget(L, 1);
    MTLPixelFormat format = formats[luaL_checkoption(L, -1, "bgra8Unorm", names)];
    lua_pop(L, 1);
    MTLTextureUsage usage = MTLTextureUsageShaderRead | MTLTextureUsagePixelFormatView;
    if (fieldBoolean(L, "shaderWrite")) usage |= MTLTextureUsageShaderWrite;
    if (fieldBoolean(L, "renderTarget")) {
        luaL_argcheck(L, type != MTLTextureType3D, 1, "volume textures cannot be render targets");
        usage |= MTLTextureUsageRenderTarget;
    }

    lua_pushliteral(L, "heap");
    lua_rawget(L, 1);
    int heapIndex = lua_gettop(L);
    __unsafe_unretained id<MTLHeap> heap = lua_isnil(L, heapIndex) ? nil : checkMetalHeap(L, heapIndex, context);
    NSUInteger cost = 0;
    for (NSUInteger level = 0; level < levels; level++) {
        size_t row = alignedRow(sizeAtLevel(width, level) * bytesPerPixel(format));
        cost += row * sizeAtLevel(height, level) * sizeAtLevel(depth, level) * sliceCount(type, arrays);
    }
    cost = heap ? 0 : MAX(4096, cost);
    MetalHandle *handle = newHandleWithValues(L, TEXTURE, sizeof(MetalHandle), 2);
    checkTextureBudget(L, context, cost);
    if (heap) {
        lua_pushvalue(L, heapIndex);
        lua_setiuservalue(L, -2, 2);
    }
    @autoreleasepool {
        MTLTextureDescriptor *descriptor = [MTLTextureDescriptor new];
        descriptor.textureType = type;
        descriptor.pixelFormat = format;
        descriptor.width = width;
        descriptor.height = height;
        descriptor.depth = depth;
        descriptor.arrayLength = arrays;
        descriptor.mipmapLevelCount = levels;
        descriptor.storageMode = MTLStorageModePrivate;
        descriptor.usage = usage;
        descriptor.hazardTrackingMode = MTLHazardTrackingModeTracked;

        id<MTLDevice> device = queueFor(context).device;
        id<MTLTexture> texture = nil;
        if (heap) {
            MTLSizeAndAlign allocation = [device heapTextureSizeAndAlignWithDescriptor:descriptor];
            if (allocation.size && allocation.align && allocation.size <= [heap maxAvailableSizeWithAlignment:allocation.align])
                texture = [heap newTextureWithDescriptor:descriptor];
        } else {
            texture = [device newTextureWithDescriptor:descriptor];
        }
        if (texture && !heap) cost = MAX(cost, texture.allocatedSize);
        if (texture && cost <= ResourceBudget - context->textureBytes) retainTexture(handle, context, texture, cost);
    }
    if (cost > ResourceBudget - context->textureBytes && !handle->object)
        return luaL_error(L, "Metal texture limit reached");
    return handle->object ? 1 : luaL_error(L, heap ? "Metal heap has insufficient space for texture"
                                                 : "Unable to allocate Metal texture");
}

static id<MTLTexture> checkedTexture(lua_State *L, int argument) {
    MetalHandle *handle = luaL_checkudata(L, argument, TEXTURE);
    __unsafe_unretained id<MTLTexture> texture = (__bridge id<MTLTexture>)handle->object;
    luaL_argcheck(L, supportedTextureType(texture.textureType), argument, "unsupported Metal texture type");
    return texture;
}

int makeTextureView(lua_State *L) {
    __unsafe_unretained id<MTLTexture> source = checkedTexture(L, 1);
    luaL_checktype(L, 2, LUA_TTABLE);
    Context *context = lua_touserdata(L, lua_upvalueindex(1));
    checkResourceOwner(L, 1, context);

    NSUInteger baseLevel = fieldInteger(L, 2, "baseLevel", 0, 0, source.mipmapLevelCount - 1);
    NSUInteger levels = fieldInteger(L, 2, "levelCount", source.mipmapLevelCount - baseLevel, 1,
                                    source.mipmapLevelCount - baseLevel);
    NSUInteger availableSlices = sliceCount(source.textureType, source.arrayLength);
    NSUInteger baseSlice = fieldInteger(L, 2, "baseSlice", 0, 0, availableSlices - 1);
    const char *defaultType = "2d";
    if (source.textureType == MTLTextureType2DArray) defaultType = "2dArray";
    if (source.textureType == MTLTextureTypeCube) defaultType = "cube";
    if (source.textureType == MTLTextureType3D) defaultType = "3d";
    MTLTextureType type = fieldType(L, 2, defaultType);

    BOOL compatible = type == source.textureType ||
                      ((source.textureType == MTLTextureType2DArray || source.textureType == MTLTextureTypeCube) &&
                       type == MTLTextureType2D);
    luaL_argcheck(L, compatible, 2, "incompatible texture view type");
    NSUInteger defaultSlices = type == MTLTextureType2DArray ? availableSlices - baseSlice : sliceCount(type, 1);
    NSUInteger slices = fieldInteger(L, 2, "sliceCount", defaultSlices, 1, availableSlices - baseSlice);
    luaL_argcheck(L, type == MTLTextureType2DArray || slices == defaultSlices, 2, "invalid view slice count");
    luaL_argcheck(L, source.usage & MTLTextureUsagePixelFormatView, 1, "texture was not allocated with view usage");

    NSUInteger cost = 4096;
    MetalHandle *handle = newHandleWithValues(L, TEXTURE, sizeof(MetalHandle), 2);
    checkTextureBudget(L, context, cost);
    // Keep storage and its quota alive for as long as any view can be used or is in flight.
    lua_pushvalue(L, 1);
    lua_setiuservalue(L, -2, 2);
    @autoreleasepool {
        id<MTLTexture> view = [source newTextureViewWithPixelFormat:source.pixelFormat
                                                      textureType:type
                                                           levels:NSMakeRange(baseLevel, levels)
                                                           slices:NSMakeRange(baseSlice, slices)];
        if (view) retainTexture(handle, context, view, cost);
    }
    return handle->object ? 1 : luaL_error(L, "Unable to create Metal texture view");
}

typedef struct {
    NSUInteger level, slice, z, depth, width, height;
} Subresource;

static Subresource readSubresource(lua_State *L, int argument, id<MTLTexture> texture) {
    Subresource region = { .depth = texture.depth, .width = texture.width, .height = texture.height };
    if (lua_isnoneornil(L, argument)) return region;
    luaL_checktype(L, argument, LUA_TTABLE);
    region.level = fieldInteger(L, argument, "level", 0, 0, texture.mipmapLevelCount - 1);
    region.slice = fieldInteger(L, argument, "slice", 0, 0, sliceCount(texture.textureType, texture.arrayLength) - 1);
    region.width = sizeAtLevel(texture.width, region.level);
    region.height = sizeAtLevel(texture.height, region.level);
    NSUInteger levelDepth = sizeAtLevel(texture.depth, region.level);
    region.z = fieldInteger(L, argument, "z", 0, 0, levelDepth - 1);
    region.depth = fieldInteger(L, argument, "depth", levelDepth - region.z, 1, levelDepth - region.z);
    return region;
}

static Context *textureContext(lua_State *L) {
    lua_getiuservalue(L, 1, 1);
    return luaL_checkudata(L, -1, CONTEXT);
}

// Lua calls run outside the blit block, so no Lua error crosses native allocations.
static BOOL runTextureBlit(Context *context, void (^encode)(id<MTLBlitCommandEncoder>)) {
    BOOL live = context->frameCommand != nil;
    @autoreleasepool {
        id<MTLCommandBuffer> command = live ? context->frameCommand : [queueFor(context) commandBuffer];
        id<MTLBlitCommandEncoder> blit = [command blitCommandEncoder];
        if (!blit) return NO;
        encode(blit);
        [blit endEncoding];
        if (live) {
            context->frameFailed = NO;
            return YES;
        }
        [command commit];
        [command waitUntilCompleted];
        return command.status == MTLCommandBufferStatusCompleted;
    }
}

static void pinTextureBlit(lua_State *L, Context *context, int stagingIndex) {
    if (!context->frameCommand) return;
    checkFramePass(L, context);
    lua_createtable(L, stagingIndex ? 2 : 1, 0);
    lua_pushvalue(L, 1);
    lua_rawseti(L, -2, 1);
    if (stagingIndex) {
        lua_pushvalue(L, stagingIndex);
        lua_rawseti(L, -2, 2);
    }
    checkFramePass(L, context);
    context->framePasses++;
    context->frameFailed = YES;
    pinFrameResources(L, context);
}

int generateMipmaps(lua_State *L) {
    __unsafe_unretained id<MTLTexture> texture = checkedTexture(L, 1);
    Context *moduleContext = lua_touserdata(L, lua_upvalueindex(1));
    if (moduleContext) checkResourceOwner(L, 1, moduleContext);
    Context *context = textureContext(L);
    if (context->rendering) return luaL_error(L, "generateMipmaps must be called between Metal passes");
    if (texture.mipmapLevelCount < 2) return luaL_argerror(L, 1, "texture requires at least two mip levels");
    pinTextureBlit(L, context, 0);
    if (!runTextureBlit(context, ^(id<MTLBlitCommandEncoder> blit) {
        [blit generateMipmapsForTexture:texture];
    })) return luaL_error(L, "Metal mipmap generation failed");
    return 0;
}

int writeRegion(lua_State *L) {
    __unsafe_unretained id<MTLTexture> texture = checkedTexture(L, 1);
    lua_Integer x = luaL_checkinteger(L, 2), y = luaL_checkinteger(L, 3);
    NSUInteger width = dimension(L, 4), height = dimension(L, 5);
    Subresource region = readSubresource(L, 7, texture);
    luaL_argcheck(L, x >= 0 && (NSUInteger)x < region.width && width <= region.width - (NSUInteger)x,
                  2, "region exceeds Metal texture bounds");
    luaL_argcheck(L, y >= 0 && (NSUInteger)y < region.height && height <= region.height - (NSUInteger)y,
                  3, "region exceeds Metal texture bounds");
    size_t row = width * bytesPerPixel(texture.pixelFormat), length;
    size_t rows = height * region.depth;
    luaL_checktype(L, 6, LUA_TSTRING);
    const char *pixels = lua_tolstring(L, 6, &length);
    luaL_argcheck(L, length == row * rows, 6, region.depth == 1 ? texelLengthError(texture.pixelFormat) :
                  "expected tightly packed texture bytes for the selected volume");

    Context *context = textureContext(L);
    if (context->rendering) return luaL_error(L, "writeRegion must be called between Metal render passes");
    if (context->frameCommand) checkFramePass(L, context);

    size_t stride = alignedRow(row);
    BufferStorage *storage = newBufferStorage(L, lua_gettop(L), stride * rows);
    int stagingIndex = lua_gettop(L);
    @autoreleasepool {
        id<MTLBuffer> staging = [texture.device newBufferWithLength:stride * rows options:MTLResourceStorageModeShared];
        retainBuffer(storage, staging);
    }
    if (!storage->handle.object) return luaL_error(L, "Unable to allocate Metal texture upload buffer");
    __unsafe_unretained id<MTLBuffer> staging = (__bridge id<MTLBuffer>)storage->handle.object;
    for (NSUInteger i = 0; i < rows; i++)
        memcpy((char *)staging.contents + i * stride, pixels + i * row, row);

    pinTextureBlit(L, context, stagingIndex);
    if (!runTextureBlit(context, ^(id<MTLBlitCommandEncoder> blit) {
        [blit copyFromBuffer:staging sourceOffset:0 sourceBytesPerRow:stride sourceBytesPerImage:stride * height
                  sourceSize:MTLSizeMake(width, height, region.depth)
                   toTexture:texture destinationSlice:region.slice destinationLevel:region.level
           destinationOrigin:MTLOriginMake(x, y, region.z)];
    })) return luaL_error(L, "Metal texture upload failed");
    return 0;
}

int readPixels(lua_State *L) {
    __unsafe_unretained id<MTLTexture> texture = checkedTexture(L, 1);
    Subresource region = readSubresource(L, 2, texture);
    Context *context = textureContext(L);
    if (context->frameCommand || context->rendering) return luaL_error(L, "readPixels requires a completed frame");
    size_t row = region.width * bytesPerPixel(texture.pixelFormat);
    size_t stride = alignedRow(row);
    size_t rows = region.height * region.depth;
    luaL_argcheck(L, stride * rows <= ResourceBudget, 1, "Metal texture readback exceeds the staging limit");

    luaL_Buffer result;
    char *bytes = luaL_buffinitsize(L, &result, row * rows);
    BOOL copied = NO;
    @autoreleasepool {
        id<MTLBuffer> staging = [texture.device newBufferWithLength:stride * rows options:MTLResourceStorageModeShared];
        if (staging) {
            copied = runTextureBlit(context, ^(id<MTLBlitCommandEncoder> blit) {
                [blit copyFromTexture:texture sourceSlice:region.slice sourceLevel:region.level
                         sourceOrigin:MTLOriginMake(0, 0, region.z)
                           sourceSize:MTLSizeMake(region.width, region.height, region.depth)
                             toBuffer:staging destinationOffset:0 destinationBytesPerRow:stride
              destinationBytesPerImage:stride * region.height];
            });
            if (copied) {
                for (NSUInteger i = 0; i < rows; i++)
                    memcpy(bytes + i * row, (const char *)staging.contents + i * stride, row);
            }
        }
    }
    if (!copied) return luaL_error(L, "Metal texture readback failed");
    luaL_pushresultsize(&result, row * rows);
    return 1;
}
