.PHONY: install install-dev install-no-deps uninstall clean format test-format test-lint test-typecheck test-unit test-verbose test-coverage check help migrate reconcile deny-anthropic-models allow-anthropic-models

MAKEFLAGS += --no-print-directory
.DEFAULT_GOAL := check

VENV_DIR ?= .venv
# Normalize $(HOME) to forward slashes — on Windows it contains backslashes
# that the shell interprets as escape characters. See ~/source/standards/python/shared-venv.md.
HOME_DIR := $(subst \,/,$(HOME))
DATA_DIR := $(HOME_DIR)/.claude/my-claude-stuff-data
# HOOK_PY is the interpreter hooks run under; must match _adapt_python_command
# in scripts/reconcile.py, which rewrites `python3 ` to `py -3 ` on Windows.
ifeq ($(OS),Windows_NT)
    PYTHON ?= $(VENV_DIR)/Scripts/python.exe
    HOOK_PY ?= py -3
else
    PYTHON ?= $(VENV_DIR)/bin/python
    HOOK_PY ?= python3
endif

# Interpreter used to bootstrap the venv. CI overrides to `python` so the
# venv is pinned to the matrix Python installed by setup-python instead of
# the container's system python3 (see ~/source/standards/build/makefile.md).
PY_SYS ?= python3

$(info venv: $(VENV_DIR))

check: test-format test-lint test-typecheck test-unit test-coverage  ## Run full quality gate (default)

$(PYTHON):
	$(PY_SYS) -m venv $(VENV_DIR)

install: $(PYTHON)  ## Install package
	$(PYTHON) -m pip install .

install-dev: $(PYTHON)  ## Install in editable mode with dev deps
	$(PYTHON) -m pip install -e ".[dev]"

install-no-deps: $(PYTHON)  ## Install in editable mode without dependencies
	$(PYTHON) -m pip install -e . --no-deps

uninstall:  ## Uninstall package
	$(PYTHON) -m pip uninstall -y my-claude-stuff

clean:  ## Remove build artifacts
	rm -rf build/ dist/ *.egg-info
	find . -type d -name __pycache__ -exec rm -r {} + 2>/dev/null || true
	find . -type f -name "*.pyc" -delete 2>/dev/null || true

format: install-dev  ## Format code with black and JSON files
	$(PYTHON) -m black harness_guards scripts tests
	@for f in claude/settings.json.d/*.json; do \
		[ -f "$$f" ] || continue; \
		jq -S 'walk(if type == "array" then sort else . end)' "$$f" > "$$f.tmp" && mv "$$f.tmp" "$$f"; \
	done

test-format: install-dev  ## Check formatting without modifying files
	$(PYTHON) -m black --check harness_guards scripts tests

test-lint: install-dev  ## Lint with flake8
	$(PYTHON) -m flake8 --max-line-length=88 --extend-ignore=E203,W503 harness_guards scripts tests

test-typecheck: install-dev  ## Type check with mypy
	$(PYTHON) -m mypy harness_guards scripts

test-unit: install-dev  ## Run pytest
	$(PYTHON) -m pytest

test-verbose: install-dev  ## Run pytest with verbose output
	$(PYTHON) -m pytest -v

test-coverage: install-dev  ## Run pytest with coverage
	$(PYTHON) -m pytest --cov=harness_guards --cov=scripts --cov-report=term --cov-fail-under=80

migrate:  ## Merge legacy data dirs into my-claude-stuff-data/
	@mkdir -p $(DATA_DIR)
	@for dir in session-tracker prompt-log statusline-cache; do \
		if [ -d "$(HOME_DIR)/.claude/$$dir" ]; then \
			echo "Migrating $$dir -> $(DATA_DIR)/$$dir"; \
			mkdir -p "$(DATA_DIR)/$$dir"; \
			cp -rn "$(HOME_DIR)/.claude/$$dir/." "$(DATA_DIR)/$$dir/" || true; \
			missing=$$(cd "$(HOME_DIR)/.claude/$$dir" && find . -type f | \
				while IFS= read -r f; do [ -e "$(DATA_DIR)/$$dir/$$f" ] || echo "$$f"; done); \
			if [ -n "$$missing" ]; then \
				echo "migrate failed for $$dir: not copied, source kept:" >&2; \
				echo "$$missing" >&2; \
				exit 1; \
			fi; \
			rm -rf "$(HOME_DIR)/.claude/$$dir"; \
		fi; \
	done

reconcile: migrate  ## Install guards into hook interpreter, push claude/ config to ~/.claude/
	$(HOOK_PY) -m pip install --user .
	$(HOOK_PY) scripts/reconcile.py claude/ $(HOME_DIR)/.claude/

# Machine-global by design: these write root-owned files outside the home dir,
# so they are never part of reconcile. Validate before sudo and skip the write
# when the installed copy already matches.
deny-anthropic-models:  ## Block Anthropic model families system-wide (sudo)
	@jq -e '.deniedModels | length > 0' claude/managed-settings.json >/dev/null
	@cmp -s claude/managed-settings.json /etc/claude-code/managed-settings.json || \
		sudo install -Dm644 claude/managed-settings.json /etc/claude-code/managed-settings.json

allow-anthropic-models:  ## Remove the system-wide Anthropic model block (sudo)
	sudo rm -f /etc/claude-code/managed-settings.json

help:  ## Show this help message
	@grep -hE '^[a-zA-Z_-]+:.*?## .*$$' $(MAKEFILE_LIST) | sort | awk 'BEGIN {FS = ":.*?## "}; {printf "\033[36m%-15s\033[0m %s\n", $$1, $$2}'
