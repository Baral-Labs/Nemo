.PHONY: project build release test test-core test-native run clean

DERIVED := .build/DerivedData

project:
	xcodegen generate --quiet

build: project
	xcodebuild -project Nemo.xcodeproj -scheme Nemo -configuration Debug -destination 'platform=macOS,arch=$(shell uname -m)' \
		-derivedDataPath $(DERIVED) -quiet build

release: project
	xcodebuild -project Nemo.xcodeproj -scheme Nemo -configuration Release -destination generic/platform=macOS \
		-derivedDataPath $(DERIVED) -quiet build
	@echo "Built $(CURDIR)/$(DERIVED)/Build/Products/Release/Nemo.app"

test-core:
	swift test --package-path Packages/NemoCore

test-native: build
	NEMO_IDLE_TEST=1 $(DERIVED)/Build/Products/Debug/Nemo.app/Contents/MacOS/Nemo
	@test "$$(/usr/libexec/PlistBuddy -c 'Print :NSAppTransportSecurity:NSAllowsArbitraryLoads' $(DERIVED)/Build/Products/Debug/Nemo.app/Contents/Info.plist)" = "true"
	@if /usr/libexec/PlistBuddy -c 'Print :NSAppTransportSecurity:NSAllowsLocalNetworking' $(DERIVED)/Build/Products/Debug/Nemo.app/Contents/Info.plist >/dev/null 2>&1; then \
		echo "NSAllowsLocalNetworking overrides NSAllowsArbitraryLoads on supported macOS versions"; exit 1; fi
	swiftc -swift-version 6 -parse-as-library -target "$$(uname -m)-apple-macos14.0" \
		-I $(DERIVED)/Build/Products/Debug -I Packages/NemoCore/Sources/CSQLite \
		Apps/macOS/Nemo/AI/Chat/ChatInput.swift Apps/macOS/Nemo/Services/Preferences.swift \
		Apps/macOS/Nemo/Services/BrowserTabsService.swift Apps/macOS/Nemo/Services/AppleScriptRunner.swift \
		Tests/Native/ChatInputTests.swift \
		$(DERIVED)/Build/Products/Debug/NemoCore.o -lsqlite3 -o .build/native-input-tests
	@trap 'rm -f .build/native-input-tests' EXIT; .build/native-input-tests
	swiftc -swift-version 6 -parse-as-library -target "$$(uname -m)-apple-macos14.0" \
		-I $(DERIVED)/Build/Products/Debug -I Packages/NemoCore/Sources/CSQLite \
		Apps/macOS/Nemo/Services/HermesServerSettings.swift Apps/macOS/Nemo/AI/Hermes/HermesSessionController.swift \
		Apps/macOS/Nemo/AI/Hermes/HermesChatModels.swift \
		Packages/NemoCore/Tests/NemoHermesTests/HermesTestSupport.swift Tests/Native/HermesIntegrationTests.swift \
		$(DERIVED)/Build/Products/Debug/NemoHermes.o $(DERIVED)/Build/Products/Debug/NemoAI.o $(DERIVED)/Build/Products/Debug/NemoCore.o -lsqlite3 -o .build/native-hermes-tests
	@trap 'rm -f .build/native-hermes-tests' EXIT; .build/native-hermes-tests

test: test-core test-native

run: build
	open $(DERIVED)/Build/Products/Debug/Nemo.app

clean:
	rm -rf .build Nemo.xcodeproj Packages/*/.build
