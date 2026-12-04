# A loadable Lua 5.4 module for macOS. Lua symbols resolve against the loading interpreter.
SRC = Sources/LuaMetal
OUTPUT ?= metal.so

$(OUTPUT): $(SRC)/LuaMetal.m $(SRC)/include/LuaMetal.h $(wildcard $(SRC)/LuaHeaders/*.h)
	xcrun clang -O2 -fobjc-arc -bundle -undefined dynamic_lookup -mmacosx-version-min=15.0 \
	    -I$(SRC)/include -I$(SRC)/LuaHeaders $(SRC)/LuaMetal.m -framework Metal -framework Foundation -o "$@"
