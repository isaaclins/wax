# Spotiglass — build and run from the repo root.
# Usage: make | make build    — Debug build
#        make run             — build (if needed) and launch the app
#        make release         — unsigned Release bundle (matches CI layout)
#        make test            — unit tests on macOS

.PHONY: all signing-check build run release test test-speed test-make-targets coverage coverage-check format lint scan clean sign-out list help audit-eq-permission audit-error-handling audit-ledgers build-driver

PROJECT       := Spotiglass.xcodeproj
SCHEME        := Spotiglass
DESTINATION   := platform=macOS
DERIVED_DATA  := build/DerivedData
SPEED_DERIVED_DATA := build/DerivedData-speed
PERIPHERY_DERIVED_DATA := build/DerivedData-periphery
DEBUG_APP     := $(DERIVED_DATA)/Build/Products/Debug/Wax.app
RELEASE_APP   := $(DERIVED_DATA)/Build/Products/Release/Wax.app

# Keep standalone driver bundles versioned with the project so install policy
# can tell a new payload from a driver left by an older app release.
DRIVER_MARKETING_VERSION ?= $(shell awk -F'= ' '/MARKETING_VERSION =/ { gsub(";", "", $$2); print $$2; exit }' $(PROJECT)/project.pbxproj 2>/dev/null || echo 0.1.0)
DRIVER_BUILD_VERSION ?= $(shell awk -F'= ' '/CURRENT_PROJECT_VERSION =/ { gsub(";", "", $$2); print $$2; exit }' $(PROJECT)/project.pbxproj 2>/dev/null || echo 1)

# Must match KeychainRefreshTokenStore.service in Spotiglass/Persistence/AuthPersistence.swift
KEYCHAIN_SERVICE := com.isaaclins.spotiglass.spotify-auth

# Signing identity for local builds (#358, #1272).
#
# Ad hoc signing pins the designated requirement to the binary's cdhash, which
# changes on every build, so to macOS every build is a different app and nothing
# it was allowed sticks: the keychain re-prompts for the stored Spotify login, and
# a checkout on an external drive asks for "files on a removable volume" again on
# every launch, while a test run nobody answers just waits. A certificate-backed
# identity pins the requirement to the certificate instead, which is stable
# across rebuilds. scripts/signing.sh finds it (LOCAL_SIGN_IDENTITY, else
# Developer ID Application, else Apple Development, else the self-signed identity
# from scripts/create-local-signing-identity.sh) and the keychain that holds it.
# The same script signs screenshot mode's copy, so every build that launches the
# app carries the same identity. If none is present the build stays ad hoc
# exactly as before, so nothing is required of contributors who have not run the
# script. Developer ID and Apple Development leaves both carry the team in
# subject.OU, which is what the equalizer helper's requirement pins; the
# self-signed identity is matched by common name instead.
#
# The equalizer works in any local build: since #1223 it is a process tap and
# needs no helper. The app still embeds the old equalizer helper, only to remove
# the driver an older version installed, once. That removal is the exception to
# "any stable identity will do". The helper is a LaunchDaemon, and macOS records
# a launch constraint for one that demands the Developer ID validation category.
# An Apple Development build is a different category, so launchd kills the
# helper on sight:
#
#   xpcproxy exited due to OS_REASON_CODESIGNING | Launch Constraint Violation
#   (Constraint not matched) ... [vc: 3]
#
# and an unnotarized Developer ID build never gets that far, because register()
# returns EPERM. So only a signed *and* notarized build from
# scripts/sparkle-release.sh can remove the old driver. SMAppService.h states
# the rule: apps containing LaunchDaemons must be notarized.
ifeq ($(origin LOCAL_SIGN_IDENTITY),undefined)
LOCAL_SIGN_IDENTITY := $(shell scripts/signing.sh identity)
endif
ifeq ($(origin LOCAL_SIGN_KEYCHAIN),undefined)
LOCAL_SIGN_KEYCHAIN := $(shell LOCAL_SIGN_IDENTITY='$(LOCAL_SIGN_IDENTITY)' scripts/signing.sh keychain)
endif
export LOCAL_SIGN_IDENTITY LOCAL_SIGN_KEYCHAIN

# UNSIGNED=1 → CODE_SIGNING_ALLOWED=NO, only on a Mac without a signing identity
# (see docs/building-and-testing.md). With one, an unsigned build would be ad hoc
# again and ask for every permission anew (#1272), so the identity is used and
# make says so; LOCAL_SIGN_IDENTITY=- is the way to build ad hoc on purpose.
CODE_SIGN_FLAGS :=
ifneq ($(strip $(LOCAL_SIGN_IDENTITY)),)
ifeq ($(UNSIGNED),1)
ifneq ($(LOCAL_SIGN_IDENTITY),-)
$(info UNSIGNED=1 ignored: signing with $(LOCAL_SIGN_IDENTITY), so macOS keeps what it was allowed (#1272). LOCAL_SIGN_IDENTITY=- builds ad hoc.)
endif
endif
CODE_SIGN_FLAGS += CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY="$(LOCAL_SIGN_IDENTITY)"
ifneq ($(strip $(LOCAL_SIGN_KEYCHAIN)),)
# Xcode splits OTHER_CODE_SIGN_FLAGS at spaces; the inner quotes keep a keychain
# path with a space in it one argument.
CODE_SIGN_FLAGS += OTHER_CODE_SIGN_FLAGS='--keychain="$(LOCAL_SIGN_KEYCHAIN)"'
endif
else ifeq ($(UNSIGNED),1)
CODE_SIGN_FLAGS += CODE_SIGNING_ALLOWED=NO
endif

# Extra xcodebuild settings, e.g. XCODE_EXTRA='CODE_SIGN_IDENTITY=-'
XCODE_EXTRA ?=

all: build

list:
	xcodebuild -list -project $(PROJECT)

# Stops before the build when the identity can't sign (a locked keychain), with
# what to do, instead of an xcodebuild error deep in the log.
signing-check:
	@scripts/signing.sh check

build: signing-check
	xcodebuild \
		-project $(PROJECT) \
		-scheme $(SCHEME) \
		-configuration Debug \
		-destination '$(DESTINATION)' \
		-derivedDataPath $(DERIVED_DATA) \
		$(CODE_SIGN_FLAGS) \
		$(XCODE_EXTRA) \
		build

# Opens the Debug app from the same derived data path as `make build`.
run: build
	open "$(DEBUG_APP)"

release:
	xcodebuild \
		-project $(PROJECT) \
		-scheme $(SCHEME) \
		-configuration Release \
		-destination 'generic/platform=macOS' \
		-derivedDataPath $(DERIVED_DATA) \
		CODE_SIGNING_ALLOWED=NO \
		$(XCODE_EXTRA) \
		clean build

# Greps the codebase for banned mic / audio-recording APIs. Always runs
# before `make test`, and is safe to invoke standalone.
audit-eq-permission:
	./scripts/eq-mic-permission-audit.sh

# Fails on new silent failures: an unexplained try?, a catch that drops the
# error, print logging, blocking waits, localizedDescription on screen, ignored
# Core Audio statuses (#607). Always runs before `make test`.
audit-error-handling:
	./scripts/audit-error-handling.sh

# The exemption ledgers (coverage allowlist, dead-code baseline, run-time
# string keys) may only shrink: no stale or duplicate entries, and CI also
# fails a pull request that adds to the first two (#351).
audit-ledgers:
	python3 scripts/check_ledgers.py

# Builds SpotiglassEQDriver.driver as a universal Mach-O bundle (no Xcode
# target needed). Output: build/SpotiglassEQDriver.driver. No release ships it
# since #1223; the build stays for the driver tests.
#
# Pass SPOTIGLASS_EQ_DEBUG=1 to compile in verbose driver diagnostic logging
# (per-cycle DoIO / StartIO / OutputCallback events to /tmp). Off by default.
build-driver:
	DRIVER_MARKETING_VERSION="$(DRIVER_MARKETING_VERSION)" \
	DRIVER_BUILD_VERSION="$(DRIVER_BUILD_VERSION)" \
	DRIVER_CODESIGN_IDENTITY="$(LOCAL_SIGN_IDENTITY)" \
	DRIVER_CODESIGN_KEYCHAIN="$(or $(LOCAL_SIGN_KEYCHAIN),$(HOME)/Library/Keychains/login.keychain-db)" \
	SPOTIGLASS_EQ_DEBUG=$(SPOTIGLASS_EQ_DEBUG) ./SpotiglassEQDriver/build-driver.sh

test: signing-check audit-eq-permission audit-error-handling audit-ledgers test-make-targets
	# Per-test timeouts match CI. A wedged test once burned 40 minutes here
	# and reported nothing about which test it was; with timeouts on, the run
	# fails fast and names it. The slowest legitimate test takes about a
	# second, so 120s is a ceiling no honest test can reach.
	# The output goes through fail-on-late-test-requests.sh: a request to Spotify
	# or LRCLIB that comes back after the last test can only fail the run there (#912).
	set -o pipefail; xcodebuild \
		-project $(PROJECT) \
		-scheme $(SCHEME) \
		-destination '$(DESTINATION)' \
		-derivedDataPath $(DERIVED_DATA) \
		-parallel-testing-enabled NO \
		-test-timeouts-enabled YES \
		-maximum-test-execution-time-allowance 120 \
		$(CODE_SIGN_FLAGS) \
		$(XCODE_EXTRA) \
		test 2>&1 | ./scripts/fail-on-late-test-requests.sh

# Times the long-list tests (#655) in an optimized build, where they mean what someone using
# the app sees, and fails on any frame or click over 50 ms. `make test` runs the same tests in
# Debug and checks only what made the list slow, not the times. CI holds the same interactions
# through the latency probe's `list.*` steps (#749, docs/latency.md).
#
# `make test-speed SPEED_ACTION=build-for-testing` only builds the Release test bundle. CI does
# that on every push to main: a Release test bundle can fail to link while `make test` (Debug)
# is fine, and nothing else builds one (#782).
SPEED_ACTION ?= test
SPEED_ONLY_TESTING := $(if $(filter test,$(SPEED_ACTION)),-only-testing:SpotiglassTests/LongListScrollCostTests)
test-speed: signing-check
	xcodebuild \
		-project $(PROJECT) \
		-scheme $(SCHEME) \
		-configuration Release \
		-destination '$(DESTINATION)' \
		-derivedDataPath $(SPEED_DERIVED_DATA) \
		-parallel-testing-enabled NO \
		ENABLE_TESTABILITY=YES \
		SWIFT_ACTIVE_COMPILATION_CONDITIONS=DEBUG \
		$(CODE_SIGN_FLAGS) \
		$(XCODE_EXTRA) \
		$(SPEED_ONLY_TESTING) \
		$(SPEED_ACTION)

coverage:
	./scripts/coverage.sh

coverage-check: coverage
	./scripts/check-coverage-per-file.sh

# CI runs the same script on every pull request (#365).
format:
	@./scripts/swift-format.sh format

lint:
	@./scripts/swift-format.sh lint

# Same per-checkout build as CI's dead-code check (#899), every finding listed.
scan:
	PERIPHERY_DERIVED_DATA="$(PERIPHERY_DERIVED_DATA)" ./scripts/check-periphery.sh --all; \
		periphery_exit=$$?; \
		tokei .; \
		tokei_exit=$$?; \
		if [ $$periphery_exit -ne 0 ]; then exit $$periphery_exit; fi; \
		exit $$tokei_exit
# Build output only. The stored Spotify login is not build output, so
# cleaning must never sign anyone out (#383); that is `make sign-out`.
clean:
	rm -rf "$(DERIVED_DATA)" "$(SPEED_DERIVED_DATA)" "$(PERIPHERY_DERIVED_DATA)"

# Deletes every stored Spotify refresh token, so the next launch starts signed out.
# Stops at errSecItemNotFound (44); any other error fails loudly instead of
# leaving the login in place while reporting success.
sign-out:
	@echo "Removing Keychain generic-password items with service $(KEYCHAIN_SERVICE)…"
	@svc="$(KEYCHAIN_SERVICE)"; \
	while :; do \
		security delete-generic-password -s "$$svc" >/dev/null 2>&1; status=$$?; \
		[ $$status -eq 0 ] || break; \
	done; \
	if [ $$status -ne 44 ]; then \
		echo "make sign-out: the Keychain refused to delete the login (security exit $$status), so you may still be signed in." >&2; \
		exit $$status; \
	fi

# Checks that `make clean` leaves the Keychain alone and `make sign-out` clears it,
# and that two checkouts can run the dead-code scan at once (#899).
test-make-targets:
	./scripts/test-make-clean.sh
	./scripts/test-check-periphery.sh

help:
	@echo "Targets:"
	@echo "  make / make build  — Debug build → $(DEBUG_APP)"
	@echo "  make run           — build and open Debug app"
	@echo "  make release       — unsigned Release → $(RELEASE_APP)"
	@echo "  make test          — unit tests"
	@echo "  make test-speed    — long-list frame and click times in an optimized build (50 ms budget)"
	@echo "  make coverage      — unit tests with code coverage report"
	@echo "  make coverage-check — coverage + per-file gate (see scripts/coverage-allowlist.json)"
	@echo "  make format        — in-place swift-format (requires brew install swift-format)"
	@echo "  make lint          — swift-format lint --strict"
	@echo "  make scan          — periphery (dead code) + tokei (LOC); both run even if one fails"
	@echo "  make list          — list schemes"
	@echo "  make clean         — remove $(DERIVED_DATA) (keeps the stored Spotify login)"
	@echo "  make sign-out      — delete the stored Spotify login (Keychain service $(KEYCHAIN_SERVICE))"
	@echo "  make build-driver  — build SpotiglassEQDriver.driver (only for its tests; no release ships it)"
	@echo "Vars: LOCAL_SIGN_IDENTITY (signing identity; - for ad hoc), UNSIGNED=1 (CODE_SIGNING_ALLOWED=NO, only without an identity); XCODE_EXTRA for extra settings"
