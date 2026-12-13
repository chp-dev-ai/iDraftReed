CONFIGURATION ?= release
APP := .build/iDraftReed.app
INSTALL_DIR ?= /Applications
INSTALLED_APP := $(INSTALL_DIR)/iDraftReed.app

.PHONY: app package run check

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

check: package
	plutil -lint "$(APP)/Contents/Info.plist" "$(APP)"/Contents/Resources/*.lproj/Localizable.strings
	test -x "$(APP)/Contents/MacOS/iDraftReed"
	cmp Resources/AppIcon.icns "$(APP)/Contents/Resources/AppIcon.icns"
	for dir in en.lproj zh-Hans.lproj Mermaid Emoji Math; do \
		diff -qr "Resources/$$dir" "$(APP)/Contents/Resources/$$dir" || exit 1; \
	done
	codesign --verify --deep --strict "$(APP)"
	Scripts/verify-markdown
	Scripts/verify-mermaid
