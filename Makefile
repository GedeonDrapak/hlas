APP = .xcbuild/Build/Products/Release/Hlas.app
WHISPER_DIR ?= ../whisper.cpp
DEPLOYMENT_TARGET ?= 15.0

.PHONY: vendor app install test release clean

vendor:
	bash tools/build-whisper.sh "$(WHISPER_DIR)" "$(DEPLOYMENT_TARGET)"

# Xcode-managed build: Apple Development signing (team 74N9VPV9D6) gives a
# stable identity, so Accessibility/Microphone grants survive rebuilds.
app:
	xcodegen generate
	xcodebuild -project Hlas.xcodeproj -scheme Hlas -configuration Release \
		-derivedDataPath .xcbuild -allowProvisioningUpdates build | grep -E "error|SUCCEEDED|FAILED"

install: app
	bash tools/check-upgrade.sh "$(APP)"
	pkill -x Hlas || true
	@i=0; while pgrep -x Hlas >/dev/null && [ $$i -lt 30 ]; do sleep 0.1; i=$$((i + 1)); done
	rm -rf /Applications/Hlas.app
	cp -R $(APP) /Applications/
	open -n /Applications/Hlas.app
	@echo "Installed + launched /Applications/Hlas.app"

test:
	swift test

# Builds a signed, notarized Apple Silicon DMG. Set NOTARY_PROFILE once with
# `xcrun notarytool store-credentials` before using this target.
release:
	tools/release.sh

clean:
	rm -rf .xcbuild Hlas.xcodeproj .build Hlas.app
