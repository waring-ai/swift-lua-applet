#import "LuaMetalInternal.h"
#import <math.h>

int supportsRaytracing(lua_State *L) {
    Context *context = lua_touserdata(L, lua_upvalueindex(1));
    lua_pushboolean(L, queueFor(context).device.supportsRaytracing);
    return 1;
}

static NSString *updateTriangleMesh(Context *context, MetalHandle *handle, BufferStorage *storage,
                                    const void *bytes, size_t length, MetalHandle *liveWork) {
    id<MTLDevice> device = queueFor(context).device;
    if (!device.supportsRaytracing) return @"Metal ray tracing is unavailable";
    id<MTLBuffer> vertices;
    if (storage) {
        vertices = (__bridge id)storage->handle.object;
    } else {
        if (accelerationAllocationCost(length) > ResourceBudget - context->bufferBytes) return accelerationBudgetExceeded;
        vertices = [device newBufferWithBytes:bytes length:length options:MTLResourceStorageModeShared];
        if (!vertices) return @"Unable to allocate Metal triangle vertices";
    }
    MTLAccelerationStructureTriangleGeometryDescriptor *geometry = [MTLAccelerationStructureTriangleGeometryDescriptor descriptor];
    geometry.vertexBuffer = vertices;
    geometry.vertexFormat = MTLAttributeFormatFloat3;
    geometry.vertexStride = 3 * sizeof(float);
    geometry.triangleCount = vertices.length / (3 * geometry.vertexStride);
    geometry.opaque = YES;
    MTLPrimitiveAccelerationStructureDescriptor *descriptor = [MTLPrimitiveAccelerationStructureDescriptor descriptor];
    descriptor.geometryDescriptors = @[geometry];
    if (storage) descriptor.usage = MTLAccelerationStructureUsageRefit;
    return encodeAccelerationStructure(context, handle, descriptor, storage ? nil : vertices, liveWork);
}

int makeTriangleAccelerationStructure(lua_State *L) {
    Context *context = lua_touserdata(L, lua_upvalueindex(1));
    if (context->frameCommand || context->rendering)
        return luaL_error(L, "build Metal triangle acceleration structures outside a frame or pass");
    BufferStorage *storage = NULL;
    const char *bytes = NULL;
    size_t length;
    if (luaL_testudata(L, 1, BUFFER)) {
        storage = bufferStorage(L, 1);
        checkResourceOwner(L, -1, context);
        luaL_argcheck(L, storage->gpuWritable, 1, "deformable triangles require a compute buffer");
        length = [(__bridge id<MTLBuffer>)storage->handle.object length];
    } else {
        luaL_checktype(L, 1, LUA_TSTRING);
        bytes = lua_tolstring(L, 1, &length);
    }
    luaL_argcheck(L, length && length <= (4 << 20) && length % (9 * sizeof(float)) == 0,
                  1, "expected complete packed float3 triangles up to 4 MiB");
    if (bytes) {
        for (size_t i = 0; i < length; i += sizeof(float)) {
            float coordinate;
            memcpy(&coordinate, bytes + i, sizeof(float));
            luaL_argcheck(L, isfinite(coordinate), 1, "expected finite triangle coordinates");
        }
    }
    MetalHandle *handle = newHandleWithValues(L, TRIANGLE_STRUCTURE, sizeof(*handle), storage ? 2 : 1);
    if (storage) {
        lua_pushvalue(L, -2); // Keep the exact, fixed-size GPU storage and its quota alive.
        lua_setiuservalue(L, -2, 2);
    }
    return runAccelerationUpdate(L, context, 1, ^NSString *(MetalHandle *work) {
        return updateTriangleMesh(context, handle, storage, bytes, length, work);
    });
}

int refitTriangles(lua_State *L) {
    Context *context = lua_touserdata(L, lua_upvalueindex(1));
    MetalHandle *mesh = luaL_checkudata(L, 1, TRIANGLE_STRUCTURE);
    checkResourceOwner(L, 1, context);
    if (context->rendering) return luaL_error(L, "refit triangles between passes");
    if (context->frameCommand) checkFramePass(L, context);
    lua_getiuservalue(L, 1, 2);
    BufferStorage *storage = luaL_testudata(L, -1, BUFFER_STORAGE);
    luaL_argcheck(L, storage, 1, "expected a triangle mesh backed by a compute buffer");
    return runAccelerationUpdate(L, context, 0, ^NSString *(MetalHandle *work) {
        return updateTriangleMesh(context, mesh, storage, NULL, 0, work);
    });
}
