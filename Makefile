export PATH := $(HOME)/.blood/bin:$(PATH)

APP := build/AgtermBlood.app
BLOOD ?= blood

# macOS ties privacy grants to the signature. An ad-hoc one changes with every build, so every build
# would ask for everything again; a certificate keeps the grants. Override with `make app SIGN_ID=...`.
SIGN_ID ?= $(shell security find-identity -v -p codesigning | awk '/Developer ID Application|Apple Development/ {print $$2; exit}')

.PHONY: check test test-deep test-guard test-asan test-ubsan test-seeds test-tsan test-rest test-pages pages-tools lint build linux app replace icon sign run clean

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
# The wait of the main loop in native/events.m, on a Mac: no test of Blood runs on the main thread.
test-rest:
	mkdir -p build
	clang -std=c23 -fobjc-arc -O2 -Wall -Inative tools/try-rest.m native/events.m -framework AppKit -framework Network -o build/try-rest
	build/try-rest

# The scripts of the pages for reviews and files, in a headless WebKit. That and its Python packages stay in build/pages, where
# `pages-tools` puts them (from pypi.org and Playwright's servers, 500 MB on the disk); no other target needs or fetches them.
# The packages are checked by their hashes, the browser only by its version and the server's certificate.
PAGES := $(CURDIR)/build/pages
test-pages: ; @test -x "$(PAGES)/venv/bin/python" || { echo "test-pages needs a headless WebKit: make pages-tools"; exit 1; }
	BLOOD="$(BLOOD)" PLAYWRIGHT_BROWSERS_PATH="$(PAGES)/browsers" "$(PAGES)/venv/bin/python" -I tools/try-pages.py $(CASES)
pages-tools:
	python3 -m venv "$(PAGES)/venv"
	"$(PAGES)/venv/bin/pip" install --quiet --require-hashes --only-binary :all: -r tools/try-pages.txt
	PLAYWRIGHT_BROWSERS_PATH="$(PAGES)/browsers" "$(PAGES)/venv/bin/playwright" install webkit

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

# Live sessions run from $(APP), so the new app is built and signed here, and a build that fails changes nothing there. The dot
# keeps Spotlight from offering it as a second app.
NEXT := build/.next/AgtermBlood.app

# The first link is the command other Macs run over ssh, the second what the agent skill, the hooks and scripts written
# for agterm call.
app:
	mkdir -p $(NEXT)/Contents/MacOS $(NEXT)/Contents/Resources
	"$(BLOOD)" build bterm.main -o $(NEXT)/Contents/MacOS/AgtermBlood
	ln -sf AgtermBlood $(NEXT)/Contents/MacOS/agterm-blood
	$(CTL) build agbloodctl.main -o ../$(NEXT)/Contents/MacOS/agbloodctl
	ln -sf agbloodctl $(NEXT)/Contents/MacOS/agtermctl
	rm -rf $(NEXT)/Contents/Resources/agterm
	cp -R packaging/agterm $(NEXT)/Contents/Resources/agterm
	cp LICENSE-themes $(NEXT)/Contents/Resources/LICENSE-themes
	cp packaging/Info.plist $(NEXT)/Contents/Info.plist
	plutil -insert GitCommit -string "$$(git rev-parse --short HEAD 2>/dev/null || echo unknown)" $(NEXT)/Contents/Info.plist
	$(MAKE) icon
	$(MAKE) sign
	$(MAKE) replace TO=$(APP)

# Puts the app that `make app` built last over the one at TO, in the order of agterm's BundleRefresh. macOS checks the file of a
# running program when something in it asks for a permission. It refuses while there is no file at that path, and while the main
# program is newer than the files its signature covers. rsync writes each file beside the old one and renames it, and the main
# program goes last. Nothing is removed: codesign names a file that only the old app had, and that one goes by hand.
TO ?= $(APP)
MAIN := Contents/MacOS/AgtermBlood
replace:
	codesign --verify --strict $(NEXT)
	mkdir -p "$(TO)"
	rsync -a --checksum --exclude=/$(MAIN) $(NEXT)/ "$(TO)/"
	rsync -a --checksum $(NEXT)/$(MAIN) "$(TO)/$(MAIN)"
	codesign --verify --strict --verbose "$(TO)"

# A step of `app`, as `sign` is. packaging/AppIcon.icon is an Icon Composer document. actool (Xcode 26+) turns it into
# Assets.car, which macOS 26 draws with live glass and tints, and AppIcon.icns for older systems.
#
# The paths are absolute: actool hands the work to a daemon that keeps the directory of its first caller, so
# relative ones can land in another checkout, with no error.
icon:
	rm -f $(NEXT)/Contents/Resources/AppIcon.icns $(NEXT)/Contents/Resources/Assets.car
	xcrun actool "$(CURDIR)/packaging/AppIcon.icon" --compile "$(CURDIR)/$(NEXT)/Contents/Resources" --app-icon AppIcon \
		--platform macosx --target-device mac --minimum-deployment-target 14.0 \
		--output-partial-info-plist "$(CURDIR)/build/icon.plist" --errors --warnings
	test -s $(NEXT)/Contents/Resources/AppIcon.icns && test -s $(NEXT)/Contents/Resources/Assets.car

# The command first: the seal of the bundle covers it.
# The entitlements let macOS ask the user when a program in a terminal wants the camera and the like. They are for the app alone:
# `agbloodctl` starts nothing of the kind. codesign takes no comments in that file.
sign:
	codesign --force --sign "$(or $(SIGN_ID),-)" $(NEXT)/Contents/MacOS/agbloodctl
	codesign --force --entitlements packaging/AgtermBlood.entitlements --sign "$(or $(SIGN_ID),-)" $(NEXT)

# Runs beside a real agterm without touching it: own state directory, own socket.
run: build
	./build/agterm-blood

clean: ; rm -rf build
