# Acousma build. Compatible with GNU make 3.81.
ODIN ?= $(or $(ODIN_PATH),odin)

UNAME_S := $(shell uname -s)
ifeq ($(UNAME_S),Darwin)
OS  := darwin
EXT := dylib
else
OS  := linux
EXT := so
endif

FLAGS_FILE := tools/odin-flags-$(OS)
# One flag per line; lines starting with # are comments.
ODIN_FLAGS := $(shell grep -v '^[[:space:]]*\#' $(FLAGS_FILE) | grep -v '^[[:space:]]*$$')
COLLECTION := -collection:engine=engine

FIXTURE_DIRS := $(patsubst engine/testdata/%/,%,$(wildcard engine/testdata/*/))
FIXTURE_LIBS := $(foreach d,$(FIXTURE_DIRS),build/fixtures/$(d).$(EXT))
TEST_PKGS    := $(wildcard engine/abi engine/core engine/driver engine/tests)

.PHONY: all engine client fixtures test-odin test-lisp test clean

all: engine client

engine:
	@if [ -d engine/main ]; then mkdir -p build && $(ODIN) build engine/main $(COLLECTION) -out:build/acousma-engine; \
	else echo "skip engine: engine/main not present yet"; fi

client:
	@if [ -d client ]; then mkdir -p build && $(ODIN) build client -build-mode:dll $(COLLECTION) -out:build/libacousma_client.$(EXT); \
	else echo "skip client: client/ not present yet"; fi

fixtures: $(FIXTURE_LIBS)

# Fixtures are always rebuilt: sources may live in several files or import engine/*.
.PHONY: $(FIXTURE_LIBS)
$(FIXTURE_LIBS): build/fixtures/%.$(EXT):
	@mkdir -p build/fixtures
	$(ODIN) build engine/testdata/$* $(COLLECTION) -out:$@ $(ODIN_FLAGS)

test-odin: fixtures
	@for p in $(TEST_PKGS); do \
	  echo "== odin test $$p"; \
	  $(ODIN) test $$p $(COLLECTION) || exit 1; \
	done

test-lisp:
	@if [ -d lisp ]; then echo "test-lisp: not implemented yet"; \
	else echo "skip test-lisp: lisp/ not present yet"; fi

test: test-odin test-lisp

clean:
	rm -rf build
