# A loadable Lua 5.4 module for macOS. Lua symbols resolve against the loading interpreter.
SRC = Sources/LuaMetal
SOURCES = $(SRC)/LuaMetal.m $(SRC)/LuaMetalCompute.m $(SRC)/LuaMetalIndirect.m $(SRC)/LuaMetalAcceleration.m $(SRC)/LuaMetalRaytracing.m $(SRC)/LuaMetalInstances.m
OUTPUT ?= metal.so

$(OUTPUT): $(SOURCES) $(SRC)/LuaMetalInternal.h $(SRC)/include/LuaMetal.h $(wildcard $(SRC)/LuaHeaders/*.h)
	xcrun clang -O2 -fobjc-arc -bundle -undefined dynamic_lookup -mmacosx-version-min=15.0 \
	    -I$(SRC)/include -I$(SRC)/LuaHeaders $(SOURCES) -framework Metal -framework Foundation -o "$@"
