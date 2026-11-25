.PHONY: build test app release dist run install icon clean

build:
	swift build

# Swift tests first, then JS tests if any exist. Never run build and test in parallel (make -j).
test:
	swift test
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
	scripts/install.sh

icon:
	swift scripts/make-icon.swift

clean:
	swift package clean
	rm -rf build
