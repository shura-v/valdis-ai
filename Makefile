SHELL := /bin/sh

SCHEME ?= Valdis
PROJECT ?= Valdis.xcodeproj
DESTINATION ?= platform=macOS
TESTS ?=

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
