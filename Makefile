export PATH := $(HOME)/.blood/bin:$(PATH)

APP := build/agterm-blood.app

.PHONY: check test lint build app run clean

check: ; blood check
test: ; blood test
lint: ; blood lint

# Shell holders run this very file: macOS kills them if it is overwritten in place, hence the `mv`.
#
# Fast development build. `make app` builds optimized, which takes minutes.
build:
	mkdir -p build
	blood build --dev bterm.main -o build/agterm-blood.new
	mv build/agterm-blood.new build/agterm-blood

app:
	mkdir -p $(APP)/Contents/MacOS
	blood build bterm.main -o build/agterm-blood.app.new
	mv build/agterm-blood.app.new $(APP)/Contents/MacOS/agterm-blood
	cp packaging/Info.plist $(APP)/Contents/Info.plist
	codesign --force --sign - $(APP)

# Runs beside a real agterm without touching it: own state directory, own socket.
run: build
	./build/agterm-blood

clean: ; rm -rf build
