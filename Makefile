APP_NAME      := PRPatrol
CONFIG        ?= release
BUILD_DIR     := build
APP           := $(BUILD_DIR)/$(APP_NAME).app
INSTALL_DIR   ?= $(HOME)/Applications
SIGN_IDENTITY ?= PRPatrol Dev

.PHONY: build test run install verify-agents clean

build:
	swift build -c $(CONFIG)
	@set -e; \
	bin="$$(swift build -c $(CONFIG) --show-bin-path)"; \
	rm -rf "$(APP)"; \
	mkdir -p "$(APP)/Contents/MacOS" "$(APP)/Contents/Resources"; \
	cp "$$bin/$(APP_NAME)" "$(APP)/Contents/MacOS/"; \
	cp Resources/Info.plist "$(APP)/Contents/"; \
	cp Resources/AppIcon.icns "$(APP)/Contents/Resources/"; \
	for bundle in "$$bin"/*.bundle; do \
		if [ -d "$$bundle" ]; then cp -R "$$bundle" "$(APP)/Contents/Resources/"; fi; \
	done; \
	if [ "$(SIGN_IDENTITY)" = "-" ]; then \
		identity="-"; \
	elif security find-identity -v -p codesigning | grep -qF '"$(SIGN_IDENTITY)"'; then \
		identity="$(SIGN_IDENTITY)"; \
		echo 'Signing with "$(SIGN_IDENTITY)". If macOS asks about the key, choose Always Allow.'; \
	else \
		identity="-"; echo 'No "$(SIGN_IDENTITY)" certificate found; signing ad-hoc.'; \
	fi; \
	codesign --force --sign "$$identity" "$(APP)"; \
	codesign --verify --strict "$(APP)"; \
	echo "Built $(APP)"

test:
	swift test

# `open` brings forward a PR Patrol that is already running, whichever copy and home it is, rather than this build.
run: build
	@running="$$(pgrep -fl '/$(APP_NAME).app/Contents/MacOS/$(APP_NAME)' || true)"; \
	if [ -n "$$running" ]; then \
		echo "PR Patrol is already running, so this build wouldn't open. Quit it first:"; \
		echo "$$running"; \
		exit 1; \
	fi
	open "$(APP)"

install: build
	mkdir -p "$(INSTALL_DIR)"
	rm -rf "$(INSTALL_DIR)/$(APP_NAME).app"
	cp -R "$(APP)" "$(INSTALL_DIR)/"

# Runs two short real sessions per installed agent. ARGS="--no-sessions" or e.g. ARGS=claude to limit.
verify-agents:
	swift run -c $(CONFIG) VerifyAgents $(ARGS)

clean:
	rm -rf "$(BUILD_DIR)" .build
