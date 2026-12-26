BINARY := vdisplay
BUILD_DIR := build
PREFIX ?= /usr/local
BINDIR := $(PREFIX)/bin

SWIFTC := swiftc
SWIFT_FLAGS := -O -import-objc-header Sources/CGVirtualDisplayPrivate.h \
	-framework CoreGraphics -framework Foundation -framework IOKit

.PHONY: all build install uninstall clean

all: build

build:
	@mkdir -p $(BUILD_DIR)
	$(SWIFTC) $(SWIFT_FLAGS) Sources/main.swift -o $(BUILD_DIR)/$(BINARY)

install: build
	@mkdir -p $(BINDIR)
	install -m 755 $(BUILD_DIR)/$(BINARY) $(BINDIR)/$(BINARY)

uninstall:
	rm -f $(BINDIR)/$(BINARY)

clean:
	rm -rf $(BUILD_DIR)
