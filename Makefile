SHELL := /bin/sh

SCHEME ?= Valdis
PROJECT ?= Valdis.xcodeproj
DESTINATION ?= platform=macOS
TESTS ?=

APP_NAME ?= Valdis

ARCHIVE_MACOS ?= build/Valdis-macos.xcarchive
ARCHIVE_IOS ?= build/Valdis-ios.xcarchive
DMG_MACOS ?= build/Valdis-macos.dmg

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
		-destination 'platform=macOS' \
		-archivePath $(ARCHIVE_MACOS)

.PHONY: archive-ios
archive-ios:
	rm -rf $(ARCHIVE_IOS)
	xcodebuild archive \
		-project $(PROJECT) \
		-scheme $(SCHEME) \
		-destination 'generic/platform=iOS' \
		-archivePath $(ARCHIVE_IOS)

.PHONY: dmg-macos
dmg-macos: archive-macos
	rm -rf build/dmg-macos
	rm -f $(DMG_MACOS)
	mkdir -p build/dmg-macos
	cp -R $(ARCHIVE_MACOS)/Products/Applications/$(APP_NAME).app build/dmg-macos/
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
		$(TEST_FLAGS)

.PHONY: stest
stest:
	swift test --disable-swift-testing $(if $(TESTS),--filter $(subst $(comma),|,$(TESTS)),)
