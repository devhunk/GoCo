.DEFAULT_GOAL := help
.PHONY: help project test test-streaming ipa testflight ios-test ios-uitest verify-identity

help:
	@printf '%s\n' 'project         Regenerate the GoCo Xcode project' \
	    'test            Run shared unit tests' \
	    'test-streaming  Run host streaming playback and cache tests' \
	    'ipa             Build the unsigned iPhone and Apple Watch package' \
	    'testflight      Archive, export and optionally upload a signed build' \
	    'ios-test        Run shared iOS tests in the simulator' \
	    'ios-uitest      Run the GoCo UI smoke test in the simulator' \
	    'verify-identity Inspect a GoCo application bundle (APP=<path>)'

project:
	@cd ios && xcodegen generate

test:
	@swift test

test-streaming:
	@Scripts/test-streaming-playback.sh

ipa:
	@Scripts/build-ipa.sh $(CONFIG)

testflight:
	@Scripts/build-testflight.sh

IOS_DESTINATION ?= platform=iOS Simulator,name=iPhone 17 Pro
IOS_DERIVED_DATA ?= build/DerivedData

ios-test:
	@xcodebuild test -workspace ios/GoCo.xcworkspace -scheme GoCoCoreTests \
		-destination '$(IOS_DESTINATION)' -derivedDataPath '$(IOS_DERIVED_DATA)'

ios-uitest:
	@xcodebuild test -workspace ios/GoCo.xcworkspace -scheme GoCo \
		-destination '$(IOS_DESTINATION)' -derivedDataPath '$(IOS_DERIVED_DATA)'

verify-identity:
	@Scripts/verify-product-identity.sh "$(APP)" $(PROFILE)
