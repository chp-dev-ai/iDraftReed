CONFIGURATION ?= release
APP := .build/iDraftReed.app
INSTALL_DIR ?= /Applications
INSTALLED_APP := $(INSTALL_DIR)/iDraftReed.app

.PHONY: app package run

app: package
	swift Scripts/install-app.swift "$(APP)" "$(INSTALLED_APP)"

package:
	swift build --configuration "$(CONFIGURATION)"
	mkdir -p "$(APP)/Contents/MacOS" "$(APP)/Contents/Resources"
	cp Resources/Info.plist "$(APP)/Contents/Info.plist"
	cp Resources/AppIcon.icns "$(APP)/Contents/Resources/AppIcon.icns"
	cp -R Resources/en.lproj Resources/zh-Hans.lproj Resources/Mermaid Resources/Emoji Resources/Math "$(APP)/Contents/Resources/"
	cp "$$(swift build --configuration "$(CONFIGURATION)" --show-bin-path)/iDraftReed" "$(APP)/Contents/MacOS/iDraftReed"
	codesign --force --sign - "$(APP)"

run: app
	open "$(INSTALLED_APP)"
