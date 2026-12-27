export PATH := $(HOME)/.blood/bin:$(PATH)

APP := build/AgtermBlood.app
BLOOD ?= blood

# macOS ties privacy grants to the signature. An ad-hoc one changes with every build, so every build
# would ask for everything again; a certificate keeps the grants. Override with `make app SIGN_ID=...`.
SIGN_ID ?= $(shell security find-identity -v -p codesigning | awk '/Developer ID Application|Apple Development/ {print $$2; exit}')

.PHONY: check test test-deep test-guard test-asan test-ubsan test-seeds test-tsan lint build linux app icon sign run clean

check: ; "$(BLOOD)" check
test: ; "$(BLOOD)" test

# The same tests with run-time checks on, two runs at a time, and the seeded ones over more seeds: `--seeds` skips
# all the others.
test-deep: ; $(MAKE) -j2 test-guard test-asan test-ubsan test-seeds
test-guard: ; "$(BLOOD)" test --guard
test-seeds: ; "$(BLOOD)" test --seeds 8:64
test-asan: ; "$(BLOOD)" test --asan
test-ubsan: ; "$(BLOOD)" test --ubsan
# Not in test-deep: it reports races inside `ui_metal_render_frame`, a block handed over to Metal.
test-tsan: ; "$(BLOOD)" test --tsan
lint: ; "$(BLOOD)" lint

# Shell holders run this very file: macOS kills them if it is overwritten in place, hence the `mv`.
#
# Fast development build. `make app` builds optimized, which takes minutes.
build:
	mkdir -p build
	"$(BLOOD)" build --dev bterm.main -o build/agterm-blood.new
	mv build/agterm-blood.new build/agterm-blood

# Native Linux x86-64 build; keep baseline compatibility even without the wrapper.
linux:
	test "$$(uname -s):$$(uname -m)" = Linux:x86_64
	mkdir -p build
	BLOOD_CPU=generic "$(BLOOD)" build --dev bterm.main -o build/agterm-blood-linux-x86_64.new
	mv build/agterm-blood-linux-x86_64.new build/agterm-blood-linux-x86_64

# The link is the command other Macs run over ssh.
app:
	mkdir -p $(APP)/Contents/MacOS
	"$(BLOOD)" build bterm.main -o build/AgtermBlood.new
	mv build/AgtermBlood.new $(APP)/Contents/MacOS/AgtermBlood
	ln -sf AgtermBlood $(APP)/Contents/MacOS/agterm-blood
	cp packaging/Info.plist $(APP)/Contents/Info.plist
	$(MAKE) icon
	$(MAKE) sign

# packaging/AppIcon.icon is an Icon Composer document. actool (Xcode 26+) turns it into Assets.car, which
# macOS 26 draws with live glass and tints, and AppIcon.icns for older systems.
#
# The paths are absolute: actool hands the work to a daemon that keeps the directory of its first caller, so
# relative ones can land in another checkout, with no error.
icon:
	mkdir -p $(APP)/Contents/Resources
	rm -f $(APP)/Contents/Resources/AppIcon.icns $(APP)/Contents/Resources/Assets.car
	xcrun actool "$(CURDIR)/packaging/AppIcon.icon" --compile "$(CURDIR)/$(APP)/Contents/Resources" --app-icon AppIcon \
		--platform macosx --target-device mac --minimum-deployment-target 14.0 \
		--output-partial-info-plist "$(CURDIR)/build/icon.plist" --errors --warnings
	test -s $(APP)/Contents/Resources/AppIcon.icns && test -s $(APP)/Contents/Resources/Assets.car

sign:
	codesign --force --sign "$(or $(SIGN_ID),-)" $(APP)

# Runs beside a real agterm without touching it: own state directory, own socket.
run: build
	./build/agterm-blood

clean: ; rm -rf build
