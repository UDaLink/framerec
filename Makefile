SHELL := /bin/bash
PROJECT := FrameRec.xcodeproj
SCHEME := FrameRec
CONFIG ?= Debug
DERIVED := .build/xcode
PACKAGES := FrameRecCore FrameRecEngine FrameRecPlatformMac FrameRecUI
BUNDLE_ID := io.github.udalink.FrameRec

.PHONY: help bootstrap build run test test-packages lint format clean archive dmg bench

help:
	@printf "FrameRec\n\n"
	@printf "  make bootstrap   Generate FrameRec.xcodeproj from project.yml\n"
	@printf "  make build       Build the app (%s)\n" "$(CONFIG)"
	@printf "  make run         Build and launch\n"
	@printf "  make test        Unit tests (packages + app)\n"
	@printf "  make lint        Architectural guards (Core purity, generated files)\n"
	@printf "  make archive     Release archive\n"
	@printf "  make dmg         Unsigned DMG in dist/\n"
	@printf "  make clean       Remove build products and the generated project\n"

bootstrap:
	@command -v xcodegen >/dev/null || { echo "xcodegen missing: brew install xcodegen"; exit 1; }
	xcodegen generate

build: bootstrap
	xcodebuild -project $(PROJECT) -scheme $(SCHEME) -configuration $(CONFIG) \
		-derivedDataPath $(DERIVED) build

run: build
	open "$(DERIVED)/Build/Products/$(CONFIG)/FrameRec.app"

test: test-packages
	xcodebuild -project $(PROJECT) -scheme $(SCHEME) -configuration Debug \
		-derivedDataPath $(DERIVED) test

# Only Core and Engine have test targets; the platform and UI packages are
# exercised through the app's smoke tests, which host the real views.
TESTED := FrameRecCore FrameRecEngine
UNTESTED := FrameRecPlatformMac FrameRecUI

test-packages: bootstrap
	@set -e; for p in $(TESTED); do \
		echo "== test $$p"; swift test --package-path Packages/$$p; \
	done
	@set -e; for p in $(UNTESTED); do \
		echo "== build $$p"; swift build --package-path Packages/$$p; \
	done

lint:
	./Scripts/check-core-purity.sh
	@if git ls-files --error-unmatch $(PROJECT) >/dev/null 2>&1; then \
		echo "error: $(PROJECT) is tracked; it is generated from project.yml"; exit 1; \
	fi
	@echo "lint: ok"

archive:
	# Signing happens in Scripts/make-dmg.sh, which picks a Developer ID when one
	# exists and falls back to ad-hoc. Archiving unsigned keeps contributors
	# without an Apple account on the same path as CI.
	xcodebuild -project $(PROJECT) -scheme $(SCHEME) -configuration Release \
		-derivedDataPath $(DERIVED) -archivePath $(DERIVED)/FrameRec.xcarchive \
		CODE_SIGNING_ALLOWED=NO archive

dmg: archive
	./Scripts/make-dmg.sh

bench:
	swift run --package-path Benchmarks -c release FrameRecBench

clean:
	rm -rf $(DERIVED) $(PROJECT) dist
	@for p in $(PACKAGES); do rm -rf Packages/$$p/.build; done
