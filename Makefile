# Shortcuts from the root. The Mac app's own targets are in app/Makefile.
APP_TARGETS := build test lint format app run launch-check smoke snapshots bench clean

.PHONY: $(APP_TARGETS) check hooks

$(APP_TARGETS):
	@$(MAKE) -C app $@

# Files and texts that must not be in a public repository (docs/guidelines/repository.md).
check:
	python3 scripts/check-repository.py
	python3 scripts/check-repository-test.py

# Runs the check before every commit. Once per clone.
hooks:
	git config core.hooksPath scripts/hooks
