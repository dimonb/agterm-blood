export PATH := $(HOME)/.blood/bin:$(PATH)

APP := build/AgtermBlood.app
BLOOD ?= blood

# macOS ties privacy grants to the signature. An ad-hoc one changes with every build, so every build
# would ask for everything again; a certificate keeps the grants. Override with `make app SIGN_ID=...`.
SIGN_ID ?= $(shell security find-identity -v -p codesigning | awk '/Developer ID Application|Apple Development/ {print $$2; exit}')

.PHONY: check test test-deep test-guard test-asan test-ubsan test-seeds test-tsan lint build linux app icon sign run clean

# ctl/ is a package of its own: agbloodctl, the command line. A store that BLOOD_DB names, as in CI, belongs to one
# package: with it Blood would go back to the root package there and check that twice.
CTL := cd ctl && env -u BLOOD_DB "$(BLOOD)"
check: ; "$(BLOOD)" check && $(CTL) check
test: ; "$(BLOOD)" test && $(CTL) test
lint: ; @a=0; "$(BLOOD)" lint || a=1; ($(CTL) lint) || a=1; exit $$a

# The same tests with run-time checks on, two runs at a time, and the seeded ones over more seeds: `--seeds` skips
# all the others. ctl/ has no seeded tests and no C code.
test-deep: ; $(MAKE) -j2 test-guard test-asan test-ubsan test-seeds
test-guard: ; "$(BLOOD)" test --guard && $(CTL) test --guard
test-seeds: ; "$(BLOOD)" test --seeds 8:64
test-asan: ; "$(BLOOD)" test --asan && $(CTL) test --asan
test-ubsan: ; "$(BLOOD)" test --ubsan
# Not in test-deep: it reports races inside `ui_metal_render_frame`, a block handed over to Metal.
test-tsan: ; "$(BLOOD)" test --tsan

# Shell holders run this very file: macOS kills them if it is overwritten in place, hence the `mv`.
#
# Fast development build. `make app` builds optimized, which takes minutes.
build:
	mkdir -p build
	"$(BLOOD)" build --dev bterm.main -o build/agterm-blood.new
	mv build/agterm-blood.new build/agterm-blood
	$(CTL) build --dev agbloodctl.main -o ../build/agbloodctl.new
	mv build/agbloodctl.new build/agbloodctl
	ln -sf agbloodctl build/agtermctl

# Native Linux x86-64 build; keep baseline compatibility even without the wrapper.
linux:
	test "$$(uname -s):$$(uname -m)" = Linux:x86_64
	mkdir -p build
	BLOOD_CPU=generic "$(BLOOD)" build --dev bterm.main -o build/agterm-blood-linux-x86_64.new
	mv build/agterm-blood-linux-x86_64.new build/agterm-blood-linux-x86_64
	BLOOD_CPU=generic; export BLOOD_CPU; $(CTL) build --dev agbloodctl.main -o ../build/agbloodctl-linux-x86_64.new
	mv build/agbloodctl-linux-x86_64.new build/agbloodctl-linux-x86_64

# The first link is the command other Macs run over ssh, the second what the agent skill, the hooks and scripts written
# for agterm call.
app:
	mkdir -p $(APP)/Contents/MacOS
	"$(BLOOD)" build bterm.main -o build/AgtermBlood.new
	mv build/AgtermBlood.new $(APP)/Contents/MacOS/AgtermBlood
	ln -sf AgtermBlood $(APP)/Contents/MacOS/agterm-blood
	$(CTL) build agbloodctl.main -o ../build/agbloodctl.app.new
	mv build/agbloodctl.app.new $(APP)/Contents/MacOS/agbloodctl
	ln -sf agbloodctl $(APP)/Contents/MacOS/agtermctl
	mkdir -p $(APP)/Contents/Resources
	rm -rf $(APP)/Contents/Resources/agterm
	cp -R packaging/agterm $(APP)/Contents/Resources/agterm
	cp LICENSE-themes $(APP)/Contents/Resources/LICENSE-themes
	cp packaging/Info.plist build/Info.plist.new
	plutil -insert GitCommit -string "$$(git rev-parse --short HEAD 2>/dev/null || echo unknown)" build/Info.plist.new
	mv build/Info.plist.new $(APP)/Contents/Info.plist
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

# The command first: the seal of the bundle covers it.
# The entitlements let macOS ask the user when a program in a terminal wants the camera and the like. They are for the app alone:
# `agbloodctl` starts nothing of the kind. codesign takes no comments in that file.
sign:
	codesign --force --sign "$(or $(SIGN_ID),-)" $(APP)/Contents/MacOS/agbloodctl
	codesign --force --entitlements packaging/AgtermBlood.entitlements --sign "$(or $(SIGN_ID),-)" $(APP)

# Runs beside a real agterm without touching it: own state directory, own socket.
run: build
	./build/agterm-blood

clean: ; rm -rf build
