# Comusic — developer entry points.
#
# `make configure` selects which capabilities the iOS build ships with. CarPlay is
# opt-in because its entitlement needs per-app approval from Apple, so the default
# configuration — the one CI and every contributor gets — leaves it out entirely.
# See the CarPlay section of the README.
#
# `make project` regenerates ios/ComusicIOS.xcodeproj from ios/project.yml with
# XcodeGen; it is only needed after editing project.yml, never for CarPlay.

.DEFAULT_GOAL := help
.PHONY: help configure configure-carplay project build test test-streaming app ipa goco goco-debug verify-identity ios-test ios-uitest clean

help: ## Show this help
	@echo "Comusic make targets:"
	@grep -E '^[a-zA-Z_-]+:.*?## .*$$' $(MAKEFILE_LIST) \
		| awk 'BEGIN {FS = ":.*?## "}; {printf "  \033[36m%-20s\033[0m %s\n", $$1, $$2}'

configure: ## Configure the iOS build (default: CarPlay disabled)
	@Scripts/configure-ios.sh

configure-carplay: ## Configure the iOS build with the CarPlay capability enabled
	@Scripts/configure-ios.sh --carplay

project: ## Regenerate ios/ComusicIOS.xcodeproj from ios/project.yml (needs xcodegen)
	@cd ios && xcodegen generate

build: ## Build the macOS app with SwiftPM
	@swift build

test: ## Run the macOS SwiftPM test suite
	@swift test

test-streaming: ## Run the streaming/deck/cache playback tests (Scripts/test-streaming-playback.sh)
	@Scripts/test-streaming-playback.sh

app: ## Build and bundle the macOS .app (Scripts/build-app.sh)
	@Scripts/build-app.sh $(CONFIG)

ipa: ## Build and package the unsigned iOS .ipa (Scripts/build-ipa.sh)
	@Scripts/build-ipa.sh $(CONFIG)

goco: ## Build and package the unsigned GoCo .ipa
	@Scripts/build-ipa.sh GoCoRelease

goco-debug: ## Build and package the unsigned GoCo .ipa (Debug)
	@Scripts/build-ipa.sh GoCoDebug

IOS_DESTINATION ?= platform=iOS Simulator,name=iPhone 17 Pro
# Optional: point xcodebuild at a specific DerivedData (CI reuses the cached
# SourcePackages from build/DerivedData).
IOS_DERIVED_DATA ?=

ios-test: ## Run the iOS unit tests on a simulator (override with IOS_DESTINATION=...)
	@xcodebuild test \
		-workspace ios/ComusicIOS.xcworkspace \
		-scheme ComusicIOSCoreTests \
		-destination '$(IOS_DESTINATION)' $(if $(IOS_DERIVED_DATA),-derivedDataPath '$(IOS_DERIVED_DATA)',)

ios-uitest: ## Run the iOS UI tests on a simulator
	@xcodebuild test \
		-workspace ios/ComusicIOS.xcworkspace \
		-scheme ComusicIOS \
		-destination '$(IOS_DESTINATION)'

verify-identity: ## Verify a built product's identifiers (APP=<path> EXPECT=goco|comusic)
	@Scripts/verify-product-identity.sh "$(APP)" $(if $(EXPECT),--expect $(EXPECT),)

clean: ## Remove build artifacts and generated CarPlay overlays
	@swift package clean || true
	@rm -rf .build
	@Scripts/configure-ios.sh --no-carplay >/dev/null
