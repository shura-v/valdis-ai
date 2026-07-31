SHELL := /bin/sh

SCHEME ?= Valdis
PROJECT ?= Valdis.xcodeproj
DESTINATION ?= platform=macOS,arch=arm64
TESTS ?=

APP_NAME ?= Valdis
SKILLS_SOURCE_DIR ?= $(CURDIR)/docs/skills
CODEX_SKILLS_DIR ?= $(HOME)/.codex/skills

ARCHIVE_MACOS ?= build/Valdis-macos.xcarchive
EXPORT_MACOS ?= build/Valdis-macos-export
DMG_MACOS ?= build/Valdis-macos.dmg
MOUNT_DIR ?= build/dmg-macos-mount
NOTARY_PROFILE ?= valdis-notary
EXPORT_OPTIONS_MACOS ?= ExportOptions-macOS-DeveloperID.plist

ARCHIVE_IOS ?= build/Valdis-ios.xcarchive
EXPORT_IOS ?= build/Valdis-ios-export
IPA_IOS ?= $(EXPORT_IOS)/$(APP_NAME).ipa
EXPORT_OPTIONS_IOS ?= ExportOptions-iOS-AppStoreConnect.plist
ASC_API_KEY_ID ?=
ASC_API_ISSUER_ID ?=

ARCHS ?= arm64
ONLY_ACTIVE_ARCH ?= YES
EXCLUDED_ARCHS ?= x86_64
ENABLE_CLOUD_BOOTSTRAP ?= 1

XCODE_CLOUD_BOOTSTRAP_FLAG = $(if $(filter 1 YES yes true TRUE,$(ENABLE_CLOUD_BOOTSTRAP)),ENABLE_CLOUD_BOOTSTRAP_FLAG=ENABLE_CLOUD_BOOTSTRAP)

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

TEST_LIST := $(filter-out ,$(subst $(comma),$(space),$(TESTS)))
TEST_FLAGS := $(foreach t,$(TEST_LIST),-only-testing:$(call normalize_test,$(t)))

### Тесты

.PHONY: test
test:
	xcodebuild test \
		-project $(PROJECT) \
		-scheme $(SCHEME) \
		-destination '$(DESTINATION)' \
		ARCHS=$(ARCHS) ONLY_ACTIVE_ARCH=$(ONLY_ACTIVE_ARCH) EXCLUDED_ARCHS=$(EXCLUDED_ARCHS) \
		$(TEST_FLAGS)

.PHONY: stest
stest:
	swift test --disable-swift-testing $(if $(TESTS),--filter $(subst $(comma),|,$(TESTS)),)

### Сборка macOS (без archive/export)

.PHONY: debug
debug:
	xcodebuild build \
		-project $(PROJECT) \
		-scheme $(SCHEME) \
		-configuration Release \
		-destination '$(DESTINATION)' \
		ARCHS=$(ARCHS) ONLY_ACTIVE_ARCH=$(ONLY_ACTIVE_ARCH) EXCLUDED_ARCHS=$(EXCLUDED_ARCHS) \
		$(XCODE_CLOUD_BOOTSTRAP_FLAG)
	mkdir -p build/debug
	cp -R ~/Library/Developer/Xcode/DerivedData/Build/Products/Debug/Valdis.app build/debug/

### Сборка macOS Developer ID
### Важно: Developer ID подпись и secure timestamp появляются при exportArchive,
### а не в .xcarchive/Products. Поэтому DMG собираем из export.

.PHONY: archive-macos
archive-macos:
	rm -rf $(ARCHIVE_MACOS)
	xcodebuild archive \
		-project $(PROJECT) \
		-scheme $(SCHEME) \
		-destination '$(DESTINATION)' \
		ARCHS=$(ARCHS) ONLY_ACTIVE_ARCH=$(ONLY_ACTIVE_ARCH) EXCLUDED_ARCHS=$(EXCLUDED_ARCHS) \
		$(XCODE_CLOUD_BOOTSTRAP_FLAG) \
		-archivePath $(ARCHIVE_MACOS)

.PHONY: export-macos
export-macos:
	test -d $(ARCHIVE_MACOS)
	rm -rf $(EXPORT_MACOS)
	# ExportOptions задает method=developer-id и teamID, чтобы получить валидную Developer ID подпись.
	xcodebuild -exportArchive \
		-archivePath $(ARCHIVE_MACOS) \
		-exportPath $(EXPORT_MACOS) \
		-exportOptionsPlist $(EXPORT_OPTIONS_MACOS)

.PHONY: dmg-macos
dmg-macos:
	test -d $(EXPORT_MACOS)
	rm -rf build/dmg-macos
	rm -f $(DMG_MACOS)
	mkdir -p build/dmg-macos
	# Берем .app из export, иначе подпись может быть Apple Development и notarytool упадет.
	cp -R $(EXPORT_MACOS)/$(APP_NAME).app build/dmg-macos/
	ln -s /Applications build/dmg-macos/Applications
	hdiutil create \
		-volname $(APP_NAME) \
		-srcfolder build/dmg-macos \
		-ov \
		-format UDZO \
		$(DMG_MACOS)

.PHONY: notarize-dmg-macos
notarize-dmg-macos:
	test -f $(DMG_MACOS)
	xcrun notarytool submit $(DMG_MACOS) --keychain-profile $(NOTARY_PROFILE) --wait --timeout 2h
	xcrun stapler staple $(DMG_MACOS)
	xcrun stapler validate $(DMG_MACOS)

.PHONY: verify-signature
verify-signature:
	@test -d $(EXPORT_MACOS)
	@test -f $(DMG_MACOS)
	# Проверка подписи .app из export (Developer ID + строгая валидация).
	@codesign --verify --deep --strict --verbose=4 $(EXPORT_MACOS)/$(APP_NAME).app
	# Проверка .app политикой Gatekeeper (ожидаем "Notarized Developer ID").
	@spctl -a -vv --type exec $(EXPORT_MACOS)/$(APP_NAME).app
	# Проверка, что DMG корректно "стейплен".
	@xcrun stapler validate $(DMG_MACOS) >/dev/null
	@echo "stapler validate: OK"
	# Проверка Gatekeeper по .app внутри DMG (то, что реально увидит юзер).
	@set -e; \
	rm -rf $(MOUNT_DIR); \
	mkdir -p $(MOUNT_DIR); \
	hdiutil attach -quiet -nobrowse -mountpoint $(MOUNT_DIR) $(DMG_MACOS) >/dev/null; \
	spctl -a -vv --type exec $(MOUNT_DIR)/$(APP_NAME).app; \
	hdiutil detach -quiet $(MOUNT_DIR) >/dev/null

.PHONY: release
release:
	$(MAKE) archive-macos ENABLE_CLOUD_BOOTSTRAP=1
	$(MAKE) export-macos
	$(MAKE) dmg-macos
	$(MAKE) notarize-dmg-macos
	$(MAKE) verify-signature

### Публикация iOS в App Store Connect

.PHONY: archive-ios
archive-ios: ENABLE_CLOUD_BOOTSTRAP = 0
archive-ios:
	rm -rf $(ARCHIVE_IOS)
	xcodebuild archive \
		-project $(PROJECT) \
		-scheme $(SCHEME) \
		-configuration Release \
		-destination 'generic/platform=iOS' \
		$(XCODE_CLOUD_BOOTSTRAP_FLAG) \
		-archivePath $(ARCHIVE_IOS)

.PHONY: export-ios
export-ios:
	test -d $(ARCHIVE_IOS)
	rm -rf $(EXPORT_IOS)
	# Xcode's openrsync needs the system rsync on both sides of its copy process.
	PATH=/usr/bin:/bin:/usr/sbin:/sbin /usr/bin/xcrun xcodebuild -exportArchive \
		-archivePath $(ARCHIVE_IOS) \
		-exportPath $(EXPORT_IOS) \
		-exportOptionsPlist $(EXPORT_OPTIONS_IOS)
	test -f $(IPA_IOS)

.PHONY: upload-ios
upload-ios:
	test -f $(IPA_IOS)
	test -n "$(ASC_API_KEY_ID)" || { echo "ASC_API_KEY_ID is required"; exit 1; }
	test -n "$(ASC_API_ISSUER_ID)" || { echo "ASC_API_ISSUER_ID is required"; exit 1; }
	xcrun altool --upload-package $(IPA_IOS) \
		--api-key $(ASC_API_KEY_ID) \
		--api-issuer $(ASC_API_ISSUER_ID) \
		--show-progress

.PHONY: release-ios
release-ios:
	$(MAKE) archive-ios
	$(MAKE) export-ios
	$(MAKE) upload-ios

retry-notarize-verify:
	$(MAKE) notarize-dmg-macos
	$(MAKE) verify-signature

.PHONY: link-skills
link-skills:
	@test -d "$(SKILLS_SOURCE_DIR)" || { echo "Skills source directory not found: $(SKILLS_SOURCE_DIR)"; exit 1; }
	mkdir -p "$(CODEX_SKILLS_DIR)"
	@set -e; \
	found=0; \
	for skill_dir in "$(SKILLS_SOURCE_DIR)"/*; do \
		[ -d "$$skill_dir" ] || continue; \
		[ -f "$$skill_dir/SKILL.md" ] || continue; \
		found=1; \
		skill_name=$$(basename "$$skill_dir"); \
		ln -sfn "$$skill_dir" "$(CODEX_SKILLS_DIR)/$$skill_name"; \
		echo "Linked $$skill_name -> $(CODEX_SKILLS_DIR)/$$skill_name"; \
	done; \
	if [ $$found -eq 0 ]; then \
		echo "No skills with SKILL.md found in $(SKILLS_SOURCE_DIR)"; \
	fi
