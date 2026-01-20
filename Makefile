SHELL := /bin/sh

SCHEME ?= Valdis
PROJECT ?= Valdis.xcodeproj
DESTINATION ?= platform=macOS,arch=arm64
TESTS ?=

APP_NAME ?= Valdis

ARCHIVE_MACOS ?= build/Valdis-macos.xcarchive
ARCHIVE_IOS ?= build/Valdis-ios.xcarchive
DMG_MACOS ?= build/Valdis-macos.dmg
EXPORT_IOS ?= build/Valdis-ios-export
EXPORT_MACOS ?= build/Valdis-macos-export
EXPORT_OPTIONS_IOS ?= ExportOptions-iOS.plist
EXPORT_OPTIONS_MACOS ?= ExportOptions-macOS.plist

ARCHS ?= arm64
ONLY_ACTIVE_ARCH ?= YES
EXCLUDED_ARCHS ?= x86_64

empty :=
space := $(empty) $(empty)
comma := ,

ifneq ($(filter test stest,$(MAKECMDGOALS)),)
ARGS := $(filter-out test stest,$(MAKECMDGOALS))
ifneq ($(strip $(ARGS)),)
TESTS ?= $(subst $(space),$(comma),$(ARGS))
endif
.PHONY: $(ARGS)
$(ARGS):
	@:
endif

define normalize_test
$(if $(findstring /,$(1)),$(1),ValdisTests/$(1))
endef

TEST_FLAGS := $(foreach t,$(subst ,, ,$(TESTS)),-only-testing:$(call normalize_test,$(t)))

.PHONY: archive-macos
archive-macos:
	rm -rf $(ARCHIVE_MACOS)
	xcodebuild archive \
		-project $(PROJECT) \
		-scheme $(SCHEME) \
		-destination '$(DESTINATION)' \
		ARCHS=$(ARCHS) ONLY_ACTIVE_ARCH=$(ONLY_ACTIVE_ARCH) EXCLUDED_ARCHS=$(EXCLUDED_ARCHS) \
		-archivePath $(ARCHIVE_MACOS)

.PHONY: archive-ios
archive-ios:
	rm -rf $(ARCHIVE_IOS)
	xcodebuild archive \
		-project $(PROJECT) \
		-scheme $(SCHEME) \
		-destination 'generic/platform=iOS' \
		-archivePath $(ARCHIVE_IOS)

.PHONY: export-ios
export-ios:
	test -d $(ARCHIVE_IOS)
	rm -rf $(EXPORT_IOS)
	xcodebuild -exportArchive \
		-archivePath $(ARCHIVE_IOS) \
		-exportPath $(EXPORT_IOS) \
		-exportOptionsPlist $(EXPORT_OPTIONS_IOS)

.PHONY: export-macos
export-macos:
	test -d $(ARCHIVE_MACOS)
	rm -rf $(EXPORT_MACOS)
	xcodebuild -exportArchive \
		-archivePath $(ARCHIVE_MACOS) \
		-exportPath $(EXPORT_MACOS) \
		-exportOptionsPlist $(EXPORT_OPTIONS_MACOS)

.PHONY: dmg-macos
dmg-macos:
	test -d $(ARCHIVE_MACOS)
	rm -rf build/dmg-macos
	rm -f $(DMG_MACOS)
	mkdir -p build/dmg-macos
	cp -R $(ARCHIVE_MACOS)/Products/Applications/$(APP_NAME).app build/dmg-macos/
	ln -s /Applications build/dmg-macos/Applications
	hdiutil create \
		-volname $(APP_NAME) \
		-srcfolder build/dmg-macos \
		-ov \
		-format UDZO \
		$(DMG_MACOS)

.PHONY: test
test:
	xcodebuild test \
		-project $(PROJECT) \
		-scheme $(SCHEME) \
		-destination '$(DESTINATION)' \
		ARCHS=$(ARCHS) ONLY_ACTIVE_ARCH=$(ONLY_ACTIVE_ARCH) EXCLUDED_ARCHS=$(EXCLUDED_ARCHS) \
		$(TEST_FLAGS)

.PHONY: build
build:
	xcodebuild build \
		-project $(PROJECT) \
		-scheme $(SCHEME) \
		-destination '$(DESTINATION)' \
		ARCHS=$(ARCHS) ONLY_ACTIVE_ARCH=$(ONLY_ACTIVE_ARCH) EXCLUDED_ARCHS=$(EXCLUDED_ARCHS)

.PHONY: stest
stest:
	swift test --disable-swift-testing $(if $(TESTS),--filter $(subst $(comma),|,$(TESTS)),)
