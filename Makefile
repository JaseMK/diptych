.PHONY: build test app release dist run install icon clean

build:
	swift build

# Command Line Tools (no Xcode) keep the Swift Testing macro plugin in a subfolder the compiler does not
# search, which fails the tests with "plugin for module 'TestingMacros' not found". Point it there.
TESTING_PLUGINS := $(wildcard $(shell xcode-select -p 2>/dev/null)/usr/lib/swift/host/plugins/testing)
SWIFT_TEST_FLAGS := $(if $(TESTING_PLUGINS),-Xswiftc -plugin-path -Xswiftc $(TESTING_PLUGINS))

# Swift tests first, then JS tests if any exist. Never run build and test in parallel (make -j).
test:
	swift test $(SWIFT_TEST_FLAGS)
	@if ls Tests/js/*.test.js >/dev/null 2>&1; then node --test Tests/js; else echo "(no JS tests)"; fi

app:
	scripts/build-app.sh debug

release:
	scripts/build-app.sh release

dist:
	scripts/package.sh

run: app
	open -a "$(CURDIR)/build/Diptych.app" Fixtures/showcase.md

install:
	scripts/install.sh --system

icon:
	swift scripts/make-icon.swift

clean:
	swift package clean
	rm -rf build
