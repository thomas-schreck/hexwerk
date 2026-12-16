# hexwerk — Build ohne Xcode (nur Command Line Tools)
PREFIX ?= $(HOME)/.local
# Homebrew prefix (YARA-X, libmagic); Package.swift uses the same variable.
HOMEBREW_PREFIX ?= $(shell brew --prefix 2>/dev/null || echo /opt/homebrew)
export HOMEBREW_PREFIX
APP    := dist/hexwerk.app
# Sandboxed helper for the parsers (#102); the name is its bundle identifier.
XPC    := $(APP)/Contents/XPCServices/de.schreck-thomas.hexwerk.Parser.xpc
# Signing identity: ad-hoc (-) by default; releases pass the Developer ID
# (SIGN_ID="Developer ID Application: …"), which adds a secure timestamp and
# drops the ad-hoc-only exception in Resources/app.entitlements.
SIGN_ID ?= -
ifeq ($(SIGN_ID),-)
CODESIGN := codesign --force --sign - --options runtime
APP_ENTITLEMENTS := --entitlements Resources/app.entitlements
else
CODESIGN := codesign --force --sign "$(SIGN_ID)" --timestamp --options runtime
APP_ENTITLEMENTS :=
endif
# Notarization (`make dist`): a notarytool keychain profile (NOTARY_PROFILE),
# or the App Store Connect API key in NOTARY_KEY_PATH, NOTARY_KEY_ID and
# NOTARY_ISSUER_ID (release workflow). Without either, nothing is notarized.
NOTARY_PROFILE ?=
export NOTARY_PROFILE
NOTARIZE := $(if $(or $(NOTARY_PROFILE),$(NOTARY_KEY_PATH)),scripts/notarize.sh)
# How the parser service is signed: by `app` and, identically, `sandbox-probes`.
SIGN_PARSER := $(CODESIGN) --entitlements Resources/Parser.entitlements
# Sparkle (updates) from the resolved package; `make app` embeds it.
SPARKLE := .build/artifacts/sparkle/Sparkle/Sparkle.xcframework/macos-arm64_x86_64/Sparkle.framework
# Release version and build number; the release workflow passes them from the tag.
# Local builds take the version from the nearest git tag, e.g. 0.2.0+5.gabc1234
# five commits after v0.2.0 (scripts/version.sh); computed once per run.
VERSION ?= $(eval VERSION := $(shell scripts/version.sh))$(VERSION)
BUILD   ?= 1
COMMIT  ?= $(shell git rev-parse --short HEAD 2>/dev/null)
# The CLI has no bundle; this Info.plist is linked into its __TEXT,__info_plist
# section so `hexwerk --version` can read it (BuildInfo.swift).
CLI_PLIST := .build/cli-Info.plist

.PHONY: test build sign-cli cli cli-docs appinstall-app sandbox-probes dist sbom clean formats icon coverage bench format lint

test:
	swift test

# The second step relinks only the CLI, now with its Info.plist.
build: $(CLI_PLIST)
	swift build -c release
	swift build -c release --product hexwerk \
		-Xlinker -sectcreate -Xlinker __TEXT -Xlinker __info_plist -Xlinker $(CLI_PLIST)

# Rewritten on every run so version and commit are never stale.
.PHONY: $(CLI_PLIST)
$(CLI_PLIST):
	mkdir -p .build && rm -f $@
	/usr/libexec/PlistBuddy -c "Add :CFBundleIdentifier string de.schreck-thomas.hexwerk.cli" \
		-c "Add :CFBundleName string hexwerk" \
		-c "Add :CFBundleShortVersionString string $(VERSION)" \
		-c "Add :CFBundleVersion string $(BUILD)" \
		-c "Add :HexwerkCommit string $(COMMIT)" $@ >/dev/null

# Tests with line coverage per module (Markdown table).
coverage:
	swift test --enable-code-coverage
	@scripts/coverage.sh

# Benchmarks on a generated 256 MiB file (BENCH_ARGS e.g. --size-mib 64 --runs 1),
# compared against the checked-in baseline.
BENCH_ARGS ?=
bench:
	swift run -c release hexwerk-bench --baseline Benchmarks/baseline.json $(BENCH_ARGS)

# swift-format from the toolchain (Swift 6+); config in .swift-format.
SWIFT_FORMAT ?= swift format
FORMAT_PATHS := Package.swift Sources Tests Benchmarks
format:
	$(SWIFT_FORMAT) format --in-place --recursive --parallel $(FORMAT_PATHS)

lint:
	$(SWIFT_FORMAT) lint --strict --recursive --parallel $(FORMAT_PATHS)

# CLI signed with the Hardened Runtime; its sandboxed child process (the same
# binary, #129) runs YARA-X and JavaScriptCore and needs the two JIT entitlements.
sign-cli: build
	$(CODESIGN) --entitlements Resources/cli.entitlements .build/release/hexwerk

# Shell completions and man page for the CLI tarball, generated in English from
# the release binary. generate-manual is the tool behind argument-parser's
# GenerateManual plugin, built directly so the plugin cannot relink the CLI
# without its Info.plist. The man page names the build machine's format
# folder, so $HOME becomes ~ again. generate-manual silently drops non-ASCII
# characters (0x… became 0x), so English help texts must be ASCII.
CLI_DOCS := .build/cli-docs
MAN_DATE ?= $(shell git log -1 --format=%cd --date=format:%Y-%m-%d 2>/dev/null)
cli-docs: sign-cli
	swift build -c release --product generate-manual
	rm -rf $(CLI_DOCS) && mkdir -p $(CLI_DOCS)/completions $(CLI_DOCS)/man
	HEXWERK_LANG=en .build/release/hexwerk --generate-completion-script zsh > $(CLI_DOCS)/completions/_hexwerk
	HEXWERK_LANG=en .build/release/hexwerk --generate-completion-script bash > $(CLI_DOCS)/completions/hexwerk.bash
	HEXWERK_LANG=en .build/release/hexwerk --generate-completion-script fish > $(CLI_DOCS)/completions/hexwerk.fish
	@if HEXWERK_LANG=en .build/release/hexwerk --experimental-dump-help | LC_ALL=C grep -o '.\{0,40\}[^ -~]'; then \
		echo "CLI help text has non-ASCII characters; generate-manual would drop them" >&2; exit 1; fi
	HEXWERK_LANG=en .build/release/generate-manual .build/release/hexwerk \
		$(if $(MAN_DATE),--date $(MAN_DATE)) --output-directory $(CLI_DOCS)/man
	sed -i '' "s#$(HOME)/#~/#g" $(CLI_DOCS)/man/hexwerk.1

# CLI nach ~/.local/bin (Konvention aus ~/src/Makefile)
cli: sign-cli
	mkdir -p $(PREFIX)/bin
	install -m 755 .build/release/hexwerk $(PREFIX)/bin/hexwerk

# App-Bundle von Hand zusammensetzen und ad-hoc signieren (wie OscarWatch).
app: build
	rm -rf $(APP)
	mkdir -p $(APP)/Contents/MacOS $(APP)/Contents/Resources
	# Leere .lproj-Ordner: daran wählt AppKit die Sprache seiner eigenen Texte.
	mkdir -p $(APP)/Contents/Resources/en.lproj $(APP)/Contents/Resources/de.lproj
	printf '"Any File" = "Beliebige Datei";\n"Binary File" = "Binärdatei";\n' > $(APP)/Contents/Resources/de.lproj/InfoPlist.strings
	printf '"Open in hexwerk" = "In hexwerk öffnen";\n' > $(APP)/Contents/Resources/de.lproj/ServicesMenu.strings
	cp Resources/Info.plist $(APP)/Contents/Info.plist
	/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $(VERSION)" \
		-c "Set :CFBundleVersion $(BUILD)" -c "Add :HexwerkCommit string $(COMMIT)" $(APP)/Contents/Info.plist
	cp .build/release/HexwerkApp $(APP)/Contents/MacOS/HexwerkApp
	cp $(HOMEBREW_PREFIX)/share/misc/magic.mgc $(APP)/Contents/Resources/magic.mgc
	cp THIRD_PARTY_NOTICES.md LICENSE $(APP)/Contents/Resources/
	cp Resources/AppIcon.icns $(APP)/Contents/Resources/AppIcon.icns
	# XPC service: signed first and with its own sandbox entitlements, then
	# the app around it.
	mkdir -p $(XPC)/Contents/MacOS
	cp Resources/Parser-Info.plist $(XPC)/Contents/Info.plist
	/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $(VERSION)" \
		-c "Set :CFBundleVersion $(BUILD)" $(XPC)/Contents/Info.plist
	cp .build/release/HexwerkParser $(XPC)/Contents/MacOS/HexwerkParser
	$(SIGN_PARSER) $(XPC)
	# Sparkle, re-signed inside out like the app (its helpers first; the
	# downloader keeps its network entitlement).
	mkdir -p $(APP)/Contents/Frameworks
	ditto $(SPARKLE) $(APP)/Contents/Frameworks/Sparkle.framework
	$(CODESIGN) $(APP)/Contents/Frameworks/Sparkle.framework/Versions/B/XPCServices/Installer.xpc
	$(CODESIGN) --preserve-metadata=entitlements \
		$(APP)/Contents/Frameworks/Sparkle.framework/Versions/B/XPCServices/Downloader.xpc
	$(CODESIGN) $(APP)/Contents/Frameworks/Sparkle.framework/Versions/B/Autoupdate
	$(CODESIGN) $(APP)/Contents/Frameworks/Sparkle.framework/Versions/B/Updater.app
	$(CODESIGN) $(APP)/Contents/Frameworks/Sparkle.framework
	# The app itself runs no JIT any more (parsers, YARA and scripts live in
	# the XPC service). Ad-hoc builds need one exception to load Sparkle
	# (Resources/app.entitlements); Developer ID builds need none.
	$(CODESIGN) $(APP_ENTITLEMENTS) $(APP)
	@echo "→ $(APP)"

# Test-only bundle for XPCSandboxTests (#134): the parser service built
# from HexwerkParserProbes (the same service code with the sandbox probes
# exported), signed exactly like the one in hexwerk.app, inside a small host
# executable (only a bundle's own executable can reach its XPC services).
# Lives below .build, never in dist/ or the app.
PROBES     := .build/sandbox-probes/hexwerk-probes.app
PROBES_XPC := $(PROBES)/Contents/XPCServices/de.schreck-thomas.hexwerk.Parser.probes.xpc
sandbox-probes: build
	rm -rf $(PROBES)
	mkdir -p $(PROBES)/Contents/MacOS $(PROBES_XPC)/Contents/MacOS
	/usr/libexec/PlistBuddy -c "Add :CFBundleIdentifier string de.schreck-thomas.hexwerk.probes" \
		-c "Add :CFBundleExecutable string HexwerkProbeHost" -c "Add :CFBundlePackageType string APPL" \
		$(PROBES)/Contents/Info.plist >/dev/null
	cp .build/release/HexwerkProbeHost $(PROBES)/Contents/MacOS/HexwerkProbeHost
	cp Resources/Parser-Info.plist $(PROBES_XPC)/Contents/Info.plist
	/usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier de.schreck-thomas.hexwerk.Parser.probes" \
		-c "Set :CFBundleExecutable HexwerkParserProbes" $(PROBES_XPC)/Contents/Info.plist
	cp .build/release/HexwerkParserProbes $(PROBES_XPC)/Contents/MacOS/HexwerkParserProbes
	$(SIGN_PARSER) $(PROBES_XPC)
	$(CODESIGN) $(PROBES)
	@echo "→ $(PROBES)"

# Ersetzt /Applications/hexwerk.app (alte Version in den Papierkorb).
install-app: app
	@if [ -d /Applications/hexwerk.app ]; then \
		osascript -e 'tell application "Finder" to delete POSIX file "/Applications/hexwerk.app"' >/dev/null; fi
	cp -R $(APP) /Applications/hexwerk.app
	# Refresh "Open With" and the Services menu now instead of at next login.
	/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f /Applications/hexwerk.app
	/System/Library/CoreServices/pbs -update
	@echo "→ /Applications/hexwerk.app"

# Release artifacts: app as DMG and ZIP, CLI as tarball (with completions and
# man page), SHA256SUMS.
dist: app sign-cli cli-docs
	@if [ -n "$(NOTARIZE)" ] && [ "$(SIGN_ID)" = - ]; then echo "notarization needs SIGN_ID (Developer ID)" >&2; exit 1; fi
	rm -rf .build/dist && mkdir -p .build/dist/dmg .build/dist/cli/hexwerk-cli-$(VERSION)
	rm -f dist/hexwerk-*.dmg dist/hexwerk-*.zip dist/hexwerk-cli-*.tar.gz dist/SHA256SUMS
	# Notarized before packing, so ZIP and DMG carry the stapled app.
	$(if $(NOTARIZE),$(NOTARIZE) $(APP))
	$(if $(NOTARIZE),$(NOTARIZE) .build/release/hexwerk)
	ditto -c -k --keepParent $(APP) dist/hexwerk-$(VERSION).zip
	cp -R $(APP) .build/dist/dmg/ && ln -s /Applications .build/dist/dmg/Applications
	hdiutil create -quiet -volname "hexwerk $(VERSION)" -srcfolder .build/dist/dmg -ov -format UDZO dist/hexwerk-$(VERSION).dmg
	$(if $(NOTARIZE),codesign --force --sign "$(SIGN_ID)" --timestamp dist/hexwerk-$(VERSION).dmg)
	$(if $(NOTARIZE),$(NOTARIZE) dist/hexwerk-$(VERSION).dmg)
	cp .build/release/hexwerk $(HOMEBREW_PREFIX)/share/misc/magic.mgc LICENSE THIRD_PARTY_NOTICES.md \
		.build/dist/cli/hexwerk-cli-$(VERSION)/
	cp -R $(CLI_DOCS)/completions $(CLI_DOCS)/man .build/dist/cli/hexwerk-cli-$(VERSION)/
	tar -C .build/dist/cli -czf dist/hexwerk-cli-$(VERSION)-arm64.tar.gz hexwerk-cli-$(VERSION)
	cd dist && shasum -a 256 hexwerk-$(VERSION).dmg hexwerk-$(VERSION).zip hexwerk-cli-$(VERSION)-arm64.tar.gz > SHA256SUMS
	@cat dist/SHA256SUMS

# SPDX SBOM of a release (dist/hexwerk-$(VERSION).spdx.json). Clones YARA-X at
# the version of THIRD_PARTY_NOTICES.md unless YARA_X_SRC names a checkout.
YARA_X_SRC ?=
sbom:
	scripts/sbom.py "$(VERSION)" $(if $(YARA_X_SRC),--yara-x "$(YARA_X_SRC)") -o dist/hexwerk-$(VERSION).spdx.json

clean:
	swift package clean
	rm -rf dist

# Kaitai-Formatsammlung nach ~/.config/hexwerk/formats
FORMATS := $(or $(XDG_CONFIG_HOME),$(HOME)/.config)/hexwerk/formats
formats:
	@if [ -d "$(FORMATS)/.git" ]; then git -C "$(FORMATS)" pull -q --ff-only; \
	else mkdir -p "$(dir $(FORMATS))" && git clone -q --depth 1 https://github.com/kaitai-io/kaitai_struct_formats.git "$(FORMATS)"; fi
	@echo "→ $(FORMATS)"

# App icon from Resources/icon/logo.swift (only needed after changing it).
icon:
	rm -rf .build/icon && mkdir -p .build/icon/AppIcon.iconset
	swiftc -O Resources/icon/logo.swift -o .build/icon/logo
	for s in 16 32 128 256 512; do \
		.build/icon/logo A $$s .build/icon/AppIcon.iconset/icon_$${s}x$${s}.png; \
		.build/icon/logo A $$((s*2)) .build/icon/AppIcon.iconset/icon_$${s}x$${s}@2x.png; \
	done
	iconutil -c icns .build/icon/AppIcon.iconset -o Resources/AppIcon.icns
