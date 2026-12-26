export PATH := $(HOME)/.blood/bin:$(PATH)

APP := build/agterm-blood.app

# macOS ties privacy grants to the signature. An ad-hoc one changes with every build, so every build
# would ask for everything again; a certificate keeps the grants. Override with `make app SIGN_ID=...`.
SIGN_ID ?= $(shell security find-identity -v -p codesigning | awk '/Developer ID Application|Apple Development/ {print $$2; exit}')

.PHONY: check test lint build app sign run clean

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
	$(MAKE) sign

sign:
	codesign --force --sign "$(or $(SIGN_ID),-)" $(APP)

# Runs beside a real agterm without touching it: own state directory, own socket.
run: build
	./build/agterm-blood

clean: ; rm -rf build
