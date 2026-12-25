# Without Xcode, Swift Testing lives inside the Command Line Tools and needs explicit paths.
DEVELOPER_DIR := $(shell xcode-select -p)
ifeq ($(DEVELOPER_DIR),/Library/Developer/CommandLineTools)
CLT := /Library/Developer/CommandLineTools/Library/Developer
TEST_FLAGS := -Xswiftc -F -Xswiftc $(CLT)/Frameworks \
	-Xlinker -F -Xlinker $(CLT)/Frameworks \
	-Xlinker -rpath -Xlinker $(CLT)/Frameworks \
	-Xlinker -rpath -Xlinker $(CLT)/usr/lib
endif

.PHONY: build test lint format app run launch-check smoke snapshots bench clean

build:
	swift build

# Load tests measure time against the targets, so they run after the rest, alone and one at a time.
# With ARGS (a filter) only what ARGS asks for runs.
# Expected texts in the tests are Portuguese, whatever the language of this Mac.
test: export POS_LANGUAGE = pt-BR
test:
	swift test $(TEST_FLAGS) $(if $(ARGS),$(ARGS),--skip LoadTests)
	$(if $(ARGS),,swift test $(TEST_FLAGS) --filter LoadTests --no-parallel)

lint:
	swift format lint --strict -r Sources Tests Package.swift

format:
	swift format -i -r Sources Tests Package.swift

app:
	./scripts/bundle/bundle.sh

# Opens the app on the "dev" data profile. Real data is only opened by launching the bundle directly.
run: app
	open build/Shizumi.app --args -profile dev

# Opens the app in front and hidden on a throwaway profile; fails on no window, runaway CPU or memory.
# Never types or clicks, so it needs no free keyboard.
launch-check: app
	./scripts/checks/launch-check.sh

# Click-through of the real app on a throwaway "smoke" profile, wiped before the run.
# Needs an unlocked screen: the accessibility API sees no windows while the display is locked.
SMOKE_DATA := $(HOME)/Library/Containers/app.shizumi.mac/Data/Library/Application Support/Shizumi-smoke
# View state of the smoke profile (filters, layout). Left behind, it makes the next run start filtered.
SMOKE_PREFS = $(HOME)/Library/Containers/app.shizumi.mac/Data/Library/Preferences/app.shizumi.mac.smoke
# accessibility fails the run when a control has no accessible name; a script that crashes fails it too.
# The scripts find the app by bundle id, so another open copy (a real profile) would be driven instead.
SMOKE_PROC = MacOS/Shizumi -profile smoke
# Window restoration is per bundle, not per profile: without the flag a run reopens the last run's windows.
# One script alone: make smoke SCRIPTS=finance
SCRIPTS ?= main work schedule projects finance github assistant clients wiring settings accessibility
smoke: app
	@if [ "$$(pgrep -f 'MacOS/Shizumi' | wc -l)" -gt "$$(pgrep -f '$(SMOKE_PROC)' | wc -l)" ]; then \
		echo "Quit the open Shizumi before the smoke test: the scripts would drive that copy."; exit 1; fi
	@status=0; for script in $(SCRIPTS); do \
		pkill -f '$(SMOKE_PROC)'; for i in $$(seq 20); do pgrep -f '$(SMOKE_PROC)' >/dev/null || break; sleep 0.5; done; \
		rm -rf "$(SMOKE_DATA)"; defaults delete "$(SMOKE_PREFS)" >/dev/null 2>&1; \
		open -n build/Shizumi.app --args -profile smoke -assistantScript demo -ApplePersistenceIgnoreState YES; sleep 4; \
		echo "== $$script"; osascript -l JavaScript scripts/smoke/$$script.js || status=1; \
	done; pkill -f '$(SMOKE_PROC)'; exit $$status

# Launch time, idle memory and idle CPU of the release app on the reference data set. Opens windows.
bench:
	./scripts/checks/bench-launch.sh

# Renders every screen to build/snapshots/en and build/snapshots/pt-BR without opening a window.
# Each language runs in its own process: the interface language and the date formats are fixed at launch.
# One screen only: make snapshots ONLY=home
snapshots:
	swift build --product ShizumiSnapshots
	POS_LANGUAGE=en swift run ShizumiSnapshots build/snapshots/en $(ONLY) -AppleLanguages '(en)' -AppleLocale en_US
	POS_LANGUAGE=pt-BR swift run ShizumiSnapshots build/snapshots/pt-BR $(ONLY) -AppleLanguages '(pt-BR)' -AppleLocale pt_BR

clean:
	rm -rf .build build
