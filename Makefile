# prdash — development, install and test tasks.
# Requires Go 1.26+ and, for real data, authenticated `gh`/`glab`.

BINARY  := prdash
PKG     := ./cmd/prdash
BINDIR  ?= $(HOME)/.local/bin
CONFDIR ?= $(HOME)/.config/prdash
# Same version dbx/gitdash/tsk/vroom use; it runs via `go run`, with no global
# binary. With no .golangci.yml, golangci-lint applies its default set.
GOLANGCI_LINT_VERSION := v2.13.2
# Pinned like the linter: an unpinned scanner would change its verdict under us.
GOVULNCHECK_VERSION := v1.10.0
MUTATE_BASE ?= main

# Mutation gate scope, read by scripts/mutate.sh (a second hardcoded copy is one more
# thing that can drift from what `make mutate` actually runs). The alternation MUST stay
# quoted where it expands: unquoted, sh reads each '|' as a pipe.
MUTATE_EXCLUDE ?= (\.worktrees/|internal/testutil/)

.DEFAULT_GOAL := help

.PHONY: help build install uninstall run print test fmt fmt-check vet go-guard lint vuln check tidy clean config config-path mutate mutate-diff coverage coverage-check coverage-gate smoke pre-push hooks init watch-ci

# Toolchain: every Go invocation below runs through the project one, resolved by
# "mise which go", which honours this directory's .mise.toml even when mise's shims
# are not first in PATH (this machine puts the static installs/ dirs in front of
# them). GOROOT is cleared because a stale one can disagree with the binary.
# Override with: make GO=/path/to/go
GO_BIN ?= $(shell mise which go 2>/dev/null || command -v go)
GO     ?= env -u GOROOT $(GO_BIN)

help: ## Shows the available tasks
	@grep -E '^[a-zA-Z_-]+:.*?## .*$$' $(MAKEFILE_LIST) \
		| awk 'BEGIN{FS=":.*?## "}{printf "  \033[36m%-12s\033[0m %s\n", $$1, $$2}'

build: ## Builds the binary in ./bin/prdash
	@mkdir -p bin
	@$(GO) build -o bin/$(BINARY) $(PKG)

install: build ## Installs the binary in $(BINDIR)/prdash
	@mkdir -p "$(BINDIR)"
	install -m 0755 bin/$(BINARY) "$(BINDIR)/$(BINARY)"
	@echo "installed: $(BINDIR)/$(BINARY)"

uninstall: ## Removes the installed binary
	rm -f "$(BINDIR)/$(BINARY)"

run: ## Opens the TUI
	$(GO) run $(PKG)

print: ## Runs --print mode (no TUI, to check the pipeline)
	$(GO) run $(PKG) --print

test: ## Full runner: build + vet + gofmt + test with -race and an atomic coverage profile
	@$(GO) build ./...
	@$(GO) vet ./...
	@fmt_out=$$(gofmt -l $$(git ls-files '*.go')); if [ -n "$$fmt_out" ]; then \
		echo "gofmt pending in:"; echo "$$fmt_out"; exit 1; \
	fi
	$(GO) test -race -count=1 -covermode=atomic -coverprofile=$(COVER_PROFILE) ./...

fmt: ## Formats the code
	gofmt -w .

# Formatting only: no network, no typecheck, no module download -- about a second,
# which is why it runs FIRST in `check`, `pre-push` and the CI `Lint` job (as its own
# step). It is deliberately NOT a prerequisite of `lint`: a linter, toolchain or
# network break must not be able to hide a formatting break.
# Scope: tracked AND untracked Go files, minus what .gitignore excludes (.worktrees/
# included), so a file that is not staged yet is still judged. Never `gofmt -l .`, which
# does not read .gitignore and would descend into .worktrees/.
fmt-check: ## Checks gofmt formatting (tracked + untracked Go files, nothing written)
	@out="$$(gofmt -l $$(git ls-files -co --exclude-standard '*.go'))"; \
	if [ -n "$$out" ]; then echo "gofmt pending in:"; echo "$$out"; exit 1; fi

vet: ## Analyses the code
	@$(GO) vet ./...

# Fails early when the minor version of the Go on PATH is not the one go.mod pins.
# The trap it closes: golangci-lint v2.13.2 cannot read a newer toolchain's export
# data, and the message it prints ("could not import time ... export data version 5")
# reads like a code defect. The wanted version is derived from go.mod, never from a
# second constant, and .mise.toml is what makes the local toolchain follow it.
go-guard: ## Fails early when the Go on PATH is not the minor version go.mod pins
	@pinned="$$(grep -m1 '^go ' go.mod | cut -d' ' -f2)"; \
	want="$$(printf '%s' "$$pinned" | cut -d. -f1,2)"; \
	have="$$($(GO) env GOVERSION 2>/dev/null | sed 's/^go//' | cut -d. -f1,2)"; \
	if [ "$$have" != "$$want" ]; then \
		echo "go-guard: Go $$have resolved by mise, go.mod pins go $$pinned (see .mise.toml)"; \
		echo "          golangci-lint cannot read a newer toolchain: check .mise.toml"; \
		echo "          or run 'mise exec go@$$pinned -- make ...'"; \
		exit 1; \
	fi

lint: go-guard vet ## go vet + golangci-lint (pinned version, always via go run)
	@$(GO) run github.com/golangci/golangci-lint/v2/cmd/golangci-lint@$(GOLANGCI_LINT_VERSION) run

# Dependency vulnerability scan, pinned like the linter. It needs the network (the
# vulnerability database), which is why CI runs it as its own, NON-required `Vuln`
# job: an internet outage must not red the required context.
vuln: ## Scans dependencies for known vulnerabilities (network: the vuln database)
	@$(GO) run golang.org/x/vuln/cmd/govulncheck@$(GOVULNCHECK_VERSION) ./...

# The commit stage, spelled ONCE. `check` and `pre-push` must run the same steps in
# the same order -- a second hand-written copy is one more thing that drifts, and a
# step present in one but missing from the other is exactly how a local green stops
# predicting a green CI. Order: formatting first (seconds, no network), then the
# compile/vet gate, the linter, the vulnerability scan, the suite, the acceptance
# smoke on the built artifact, and the diff-coverage gate last.
GATE := fmt-check build vet lint vuln test smoke coverage-gate

# Local gate equivalent to the CI commit stage. `install` (which copies to
# ~/.local/bin) is left out on purpose; `make install` is a separate step.
check: $(GATE)
	@echo "check OK"

# Acceptance stage on the built artifact. Never compiles anything itself.
smoke: build ## Runs the acceptance smoke on the built binary
	@scripts/smoke.sh bin/$(BINARY)

# The local mirror of the CI commit stage, meant to run BEFORE `git push`.
#
# Same stages, same order, same tools as .github/workflows/ci.yml -- literally the
# same list as `check` ($(GATE)): formatting, build + vet, lint, vuln, the whole
# suite ONCE with the race detector and an atomic coverage profile (so there is no
# second test run for coverage), the acceptance smoke, then the diff-coverage gate.
# If this is green locally, the push should be green; a red one is cheaper here
# than in CI and never reaches `main`.
#
# `vuln` is part of it even though it needs the network: the CI `Vuln` job is not a
# required check, so this is where the scan is actually enforced before a push.
#
# Deliberately NOT included: mutation (25m in CI; run it manually with
# `make mutate-diff` when the change touches logic worth attacking).
pre-push: $(GATE)
	@echo "✓ pre-push green: commit stage + acceptance + coverage"

# One idempotent entry point for a fresh clone: hook wiring plus a toolchain check.
init: ## Sets up a fresh clone (hooks + toolchain + tools)
	@scripts/init.sh

# Enables the versioned hooks (.githooks/). `but commit` does not fire pre-commit
# and `jj git push` fires nothing, so CI stays the final authority either way.
hooks: ## Enables the versioned git hooks (core.hooksPath=.githooks)
	@git config core.hooksPath .githooks
	@echo "hooks: core.hooksPath=$(shell git config --get core.hooksPath)"

# Blocks until the CI verdict of this branch's review is known: 0 green, 1 red,
# 2 could not watch. Meant to run as a background job, never with a sleep loop.
watch-ci: ## Waits for the remote CI verdict of the branch or PR (`make watch-ci ARGS=123`)
	@scripts/watch-ci.sh $(ARGS)

tidy: ## Syncs go.mod/go.sum
	$(GO) mod tidy

mutate:
	@scripts/mutate.sh --run

mutate-diff:
	@scripts/mutate.sh --diff

COVER_PROFILE ?= coverage.out

coverage: ## Coverage profile of the whole suite
	@$(GO) test -count=1 -covermode=atomic -coverprofile=$(COVER_PROFILE) ./... > /dev/null
	@echo "profile: $(COVER_PROFILE)"

# The gate alone, reading the profile `test` already wrote: this is the last step of
# `check`/`pre-push`, and it must not run the suite a second time to get a profile.
coverage-gate: ## Enforces the DIFF at 100% from the profile on disk
	@scripts/diff-coverage.sh "$(COVER_PROFILE)" "$(MUTATE_BASE)"

coverage-check: coverage coverage-gate ## Coverage profile + the DIFF gate, standalone

clean: ## Removes the build artifacts
	rm -rf bin

config-path: ## Prints the expected XDG config path
	@echo "$(CONFDIR)/config.toml"

config: ## Creates config.toml if missing (requires GITLAB_HOST=self-managed-host)
	@mkdir -p "$(CONFDIR)"
	@if [ -f "$(CONFDIR)/config.toml" ]; then \
		echo "already there: $(CONFDIR)/config.toml"; exit 0; \
	fi; \
	if [ -z "$(GITLAB_HOST)" ]; then \
		echo "GITLAB_HOST missing — example: make config GITLAB_HOST=gitlab.mycompany.com"; exit 1; \
	fi; \
	{ \
		echo '# prdash — XDG config (defaults if the file is missing).'; \
		echo 'roots = ["~/dev"]'; \
		echo 'refresh_interval = "60s"'; \
		echo; \
		echo '[forge.github]'; \
		echo 'enabled = true'; \
		echo 'host = "github.com"'; \
		echo; \
		echo '[forge.gitlab]'; \
		echo 'enabled = true'; \
		echo "host = \"$(GITLAB_HOST)\""; \
		echo '# REST base of the instance (glab resolves host and base on its own);'; \
		echo '# root by default. If the instance lives in a subfolder, use'; \
		echo '# api_base = "/git/api/v4/" or clone_base = "git" (relative URL'; \
		echo '# at the root of the clone/web; clone_base = "/" forces the root).'; \
		echo 'api_base = "/api/v4/"'; \
		echo; \
		echo '[forge.bitbucket]'; \
		echo 'enabled = false'; \
		echo; \
		echo '# Commands of the review panes. If you define a key, its value is'; \
		echo '# the COMPLETE, verbatim argv of the pane: the URL and the'; \
		echo '# target are not appended to it. Without a key the default is used'; \
		echo '# (tuicr, hunk, opencode).'; \
		echo '# The diff base must be a LOCAL ref (the clone is bare: main, not origin/main).'; \
		echo '[commands]'; \
		echo '# hunk = "hunk diff main...HEAD --watch"'; \
		echo '# tuicr = "tuicr pr"'; \
		echo '# agent = "opencode"'; \
	} > "$(CONFDIR)/config.toml"; \
	echo "created: $(CONFDIR)/config.toml"