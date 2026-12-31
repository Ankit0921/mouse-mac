APP = build/Glint.app

.PHONY: build app install test clean

build:
	swift build -c release

# A menu bar app is just the binary plus an Info.plist. Signed ad hoc: no developer account needed.
app: build
	rm -rf $(APP)
	mkdir -p $(APP)/Contents/MacOS
	cp .build/release/Glint $(APP)/Contents/MacOS/Glint
	cp config/Info.plist $(APP)/Contents/Info.plist
	codesign --force --sign - $(APP)

install: app
	-pkill -x Glint
	rm -rf /Applications/Glint.app
	cp -R $(APP) /Applications/Glint.app
	open /Applications/Glint.app

test:
	swift test

clean:
	rm -rf .build build
