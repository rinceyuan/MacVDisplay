BINARY := vdisplay
BUILD_DIR := build
PREFIX ?= /usr/local
BINDIR := $(PREFIX)/bin
MIN_MACOS ?= 12.0

SWIFTC := swiftc
COMMON_FLAGS := -O -import-objc-header Sources/CGVirtualDisplayPrivate.h \
	-framework CoreGraphics -framework Foundation -framework IOKit

.PHONY: all build universal install uninstall test clean

all: build

build:
	@mkdir -p $(BUILD_DIR)
	$(SWIFTC) $(COMMON_FLAGS) Sources/main.swift -o $(BUILD_DIR)/$(BINARY)

universal:
	@mkdir -p $(BUILD_DIR)
	$(SWIFTC) $(COMMON_FLAGS) -target x86_64-apple-macosx$(MIN_MACOS) Sources/main.swift -o $(BUILD_DIR)/$(BINARY)-x86_64
	$(SWIFTC) $(COMMON_FLAGS) -target arm64-apple-macosx$(MIN_MACOS) Sources/main.swift -o $(BUILD_DIR)/$(BINARY)-arm64
	lipo -create -output $(BUILD_DIR)/$(BINARY)-universal $(BUILD_DIR)/$(BINARY)-x86_64 $(BUILD_DIR)/$(BINARY)-arm64
	@lipo -info $(BUILD_DIR)/$(BINARY)-universal

install: build
	@mkdir -p $(BINDIR)
	install -m 755 $(BUILD_DIR)/$(BINARY) $(BINDIR)/$(BINARY)

uninstall:
	rm -f $(BINDIR)/$(BINARY)

test: build
	./Tests/run_tests.sh

clean:
	rm -rf $(BUILD_DIR)
