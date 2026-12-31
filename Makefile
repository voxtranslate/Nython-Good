# ══════════════════════════════════════════════════════════════════════
# Nython — Makefile
#
# Targets:
#   make            Build with IDE support (default)
#   make ide        Same as above (explicit)
#   make cli        Build CLI-only (no IDE launcher, opens REPL)
#   make clean      Remove all build artifacts
#   make help       Show this message
#
# Variables:
#   NYTHON_WITH_IDE=1   (default) Binary opens NythonIDE on no arguments
#   NYTHON_WITH_IDE=0   Binary opens terminal REPL on no arguments
#
# SDL3 is always required. Install: libsdl3-dev libsdl3-ttf-dev libsdl3-image-dev
#
# Example:
#   make                       # Build IDE binary
#   make cli                   # Build CLI-only binary
# ══════════════════════════════════════════════════════════════════════

CXX     = g++
CXXSTD  = -std=c++20
# -Weffc++ is off by default, as in nython.cbp (-Wno-effc++): it checks the
# guidelines of Effective C++'s 1990s edition (every member in the
# constructor's initialiser list, copy operations for classes holding
# pointers), which the standard library's own headers do not follow, and it
# buried the build log under ~20,000 lines (752 members x every unit that
# includes them) so that a real warning could not be seen. `make EFFC=1`
# (or `make cli EFFC=1`) turns it back on for an audit.
CXXWARN = -Wall -Wextra -Wpedantic
ifeq ($(EFFC),1)
  CXXWARN += -Weffc++
endif
CXXOPT  = -O2
INCLUDE = -I include

SRCS = $(wildcard src/*.cpp) $(wildcard src/builtins/*.cpp)

ifeq ($(OS),Windows_NT)
  LDFLAGS = -lws2_32
  EXE     = .exe
else
  LDFLAGS = -lpthread
  EXE     =
endif

# ── SDL3 GUI backend (always enabled) ─────────────────────────────
# Detection order: sdl3-config, pkg-config, then sane defaults.
#
# NYTHON_SDL_STUB controls whether the real SDL3/SDL3_ttf/SDL3_image is
# linked or the headless stub under thirdparty/sdl3-stub/ is used instead:
#   NYTHON_SDL_STUB=0    force the real SDL3 path (fail if not found)
#   NYTHON_SDL_STUB=1    force the stub, even if a real SDL3 is installed
#   (unset)              auto-detect: use the stub only if no real SDL3
#                         can be found via sdl3-config/pkg-config or the
#                         standard header search paths.
NYTHON_SDL_STUB ?= auto

STUB_DIR     = thirdparty/sdl3-stub
STUB_INCLUDE = -I$(STUB_DIR)/include
STUB_SRC     = $(STUB_DIR)/src/sdl3_stub.cpp

SDL3_CFLAGS_REAL  := $(shell sdl3-config --cflags 2>/dev/null || pkg-config --cflags sdl3 2>/dev/null)
SDL3_LDFLAGS_REAL := $(shell sdl3-config --libs   2>/dev/null || pkg-config --libs   sdl3 2>/dev/null)
HAVE_SDL3_CONFIG  := $(shell (sdl3-config --version >/dev/null 2>&1 || pkg-config --exists sdl3 2>/dev/null) && echo yes)
HAVE_SDL3_HEADER  := $(shell test -f /usr/local/include/SDL3/SDL.h -o -f /usr/include/SDL3/SDL.h && echo yes)

ifeq ($(NYTHON_SDL_STUB),1)
  USE_SDL_STUB := yes
else ifeq ($(NYTHON_SDL_STUB),0)
  USE_SDL_STUB := no
else
  ifeq ($(HAVE_SDL3_CONFIG)$(HAVE_SDL3_HEADER),)
    USE_SDL_STUB := yes
  else
    USE_SDL_STUB := no
  endif
endif

ifeq ($(USE_SDL_STUB),yes)
  # Headless SDL3/SDL3_ttf/SDL3_image stand-in — see thirdparty/sdl3-stub/.
  # No real SDL3 is linked; the stub's own .cpp is added to the object list
  # below and provides every symbol gui.cpp needs as a headless no-op.
  SDL3_CFLAGS  := $(STUB_INCLUDE) -DNYTHON_SDL_STUB=1
  SDL3_LDFLAGS :=
else
  SDL3_CFLAGS  := $(SDL3_CFLAGS_REAL)
  SDL3_LDFLAGS := $(SDL3_LDFLAGS_REAL)
  # If neither tool found anything, fall back to standard search paths
  ifeq ($(strip $(SDL3_CFLAGS)),)
    SDL3_CFLAGS  = -I/usr/local/include
  endif
  ifeq ($(strip $(SDL3_LDFLAGS)),)
    SDL3_LDFLAGS = -L/usr/local/lib -lSDL3
  endif
  SDL3_LDFLAGS += -lSDL3_ttf -lSDL3_image
  # An SDL3 outside the system library path (e.g. built from source into
  # /opt/sdl3 with PKG_CONFIG_PATH=/opt/sdl3/lib/pkgconfig) is found at run
  # time through an rpath, so the binary runs without LD_LIBRARY_PATH.
  SDL3_LIBDIR := $(shell pkg-config --variable=libdir sdl3 2>/dev/null)
  ifneq ($(filter-out /usr/lib /usr/lib64 /usr/lib/x86_64-linux-gnu /usr/lib/aarch64-linux-gnu,$(SDL3_LIBDIR)),)
    SDL3_LDFLAGS += -Wl,-rpath,$(SDL3_LIBDIR)
  endif
endif

# ── Objects ────────────────────────────────────────────────────────
# Every translation unit except main.cpp is identical in the IDE and CLI
# builds, so it is compiled once into build/obj and shared; only main.cpp
# (which reads NYTHON_WITH_IDE) is compiled per flavour. -MMD -MP records
# each object's header dependencies, so editing a header such as
# NythonExecutor.hpp rebuilds exactly the objects that include it - the
# stale-object trap (CLAUDE.md, "Stale object files") no longer needs a
# `make clean`.
# BUILD selects the output directory, so a real-SDL3 build can live next to
# the stub build: make BUILD=build-sdl NYTHON_SDL_STUB=0
BUILD         ?= build
OBJDIR         = $(BUILD)/obj
DEPFLAGS       = -MMD -MP
BASE_CXXFLAGS  = $(CXXSTD) $(CXXOPT) $(CXXWARN) $(INCLUDE) $(SDL3_CFLAGS)
COMMON_SRCS    = $(filter-out src/main.cpp,$(SRCS))
COMMON_OBJS    = $(patsubst src/%.cpp,$(OBJDIR)/%.o,$(COMMON_SRCS))
ifeq ($(USE_SDL_STUB),yes)
  COMMON_OBJS += $(OBJDIR)/sdl3_stub.o
endif

# ── IDE build (default) ────────────────────────────────────────────
IDE_OBJS       = $(OBJDIR)/main_ide.o $(COMMON_OBJS)
IDE_TARGET     = $(BUILD)/nython$(EXE)
IDE_CXXFLAGS   = $(BASE_CXXFLAGS) -DNYTHON_WITH_IDE=1

# ── CLI build ──────────────────────────────────────────────────────
CLI_OBJS       = $(OBJDIR)/main_cli.o $(COMMON_OBJS)
CLI_TARGET     = $(BUILD)/nython-cli$(EXE)
CLI_CXXFLAGS   = $(BASE_CXXFLAGS) -DNYTHON_WITH_IDE=0

.PHONY: all ide cli clean help asan

# ── Default: IDE build ──────────────────────────────────────────────
all: ide

ide: $(IDE_TARGET)
	@echo ""
	@echo "  ✓  $(IDE_TARGET)  [IDE build]"
	@echo "     No-arg: launches NythonIDE GUI"
	@echo "     --cli:  forces terminal REPL"
	@echo "     SDL3:   $(if $(filter yes,$(USE_SDL_STUB)),headless stub (thirdparty/sdl3-stub),real SDL3)"
	@echo ""

cli: $(CLI_TARGET)
	@echo ""
	@echo "  ✓  $(CLI_TARGET)  [CLI build]"
	@echo "     No-arg: terminal REPL"
	@echo "     SDL3:   $(if $(filter yes,$(USE_SDL_STUB)),headless stub (thirdparty/sdl3-stub),real SDL3)"
	@echo ""

# ── Link ───────────────────────────────────────────────────────────
$(IDE_TARGET): $(IDE_OBJS) | $(BUILD)
	$(CXX) $(IDE_CXXFLAGS) $^ -o $@ $(LDFLAGS) $(SDL3_LDFLAGS)

$(CLI_TARGET): $(CLI_OBJS) | $(BUILD)
	$(CXX) $(CLI_CXXFLAGS) $^ -o $@ $(LDFLAGS) $(SDL3_LDFLAGS)

# ── Compile ────────────────────────────────────────────────────────
$(OBJDIR)/%.o: src/%.cpp
	@mkdir -p $(dir $@)
	$(CXX) $(BASE_CXXFLAGS) $(DEPFLAGS) -c $< -o $@

$(OBJDIR)/main_ide.o: src/main.cpp
	@mkdir -p $(dir $@)
	$(CXX) $(IDE_CXXFLAGS) $(DEPFLAGS) -c $< -o $@

$(OBJDIR)/main_cli.o: src/main.cpp
	@mkdir -p $(dir $@)
	$(CXX) $(CLI_CXXFLAGS) $(DEPFLAGS) -c $< -o $@

# ── Compile SDL3 stub (only when USE_SDL_STUB=yes) ────────────────
$(OBJDIR)/sdl3_stub.o: $(STUB_SRC)
	@mkdir -p $(dir $@)
	$(CXX) $(BASE_CXXFLAGS) $(DEPFLAGS) -c $< -o $@

-include $(COMMON_OBJS:.o=.d) $(OBJDIR)/main_ide.d $(OBJDIR)/main_cli.d

# ── Sanitizer build (round 75) ─────────────────────────────────────
# AddressSanitizer (use-after-free, double free, overflows) + LeakSanitizer
# (leaks at exit) + UBSan, in its own tree so it never mixes with the normal
# objects:  make asan  ->  build-asan/nython-cli
#   ulimit -s 65536   # ASan frames overflow 8 MB in the deep-recursion tests
#   LSAN_OPTIONS=suppressions=tools/lsan.supp build-asan/nython-cli examples/vm_audit55.ny
# UBSan reports and continues ("runtime error:" lines); grep the output.
ASAN_CXXOPT = -O1 -g -fsanitize=address,undefined -fno-omit-frame-pointer
asan:
	$(MAKE) cli BUILD=build-asan CXXOPT="$(ASAN_CXXOPT)"

# ── Directories ────────────────────────────────────────────────────
$(BUILD):
	mkdir -p $(BUILD)

# ── Clean ──────────────────────────────────────────────────────────
clean:
	rm -rf $(BUILD) build-asan

# ── Help ───────────────────────────────────────────────────────────
help:
	@echo ""
	@echo "  Nython Build System"
	@echo ""
	@echo "  make          Build IDE version → build/nython"
	@echo "  make ide      Same as above"
	@echo "  make cli      Build CLI version → build/nython-cli"
	@echo "  make asan     ASan+UBSan+LSan CLI build → build-asan/nython-cli"
	@echo "  make clean    Remove all build artifacts"
	@echo ""
	@echo "  SDL3 is always required:"
	@echo "    apt install libsdl3-dev libsdl3-ttf-dev libsdl3-image-dev"
	@echo ""
	@echo "  Produced binaries:"
	@echo "    build/nython      IDE build (opens NythonIDE by default)"
	@echo "    build/nython-cli  CLI build (opens REPL by default)"
	@echo ""
