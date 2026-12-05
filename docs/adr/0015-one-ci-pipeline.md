# ADR 0015 — one CI pipeline, acceptance on the artifact, release by tag

- **Status**: Accepted
- **Date**: 2026-10-13
- **Decider**: user (buble)
- **Scope**: `.github/workflows/`, `scripts/`, `Makefile`, `.githooks/`
- **Related**: ADR 0005 (which mentions the old `mutation.yml`), rubric
  "CI/CD: pipeline, rubrica y checklist" (Parts I and II).

## Context

The pipeline had grown into the shape the rubric calls an antipattern: two
workflows, `ci.yml` (PRs and pushes to `main`) and `ci-fast.yml` (every other
branch, advisory). The twin existed to give a bare branch push some signal, and in
exchange the two check lists could drift, and a push that had a PR ran the same
stages twice.

Three more gaps against the rubric:

- The `Test` job tested the **sources**, not an artifact. Nothing was built
  first, nothing accepted the binary, and no binary was downloadable, so "green"
  proved the tree compiled and the unit tests passed — not that the product ran.
- The coverage gate enforced a **total floor** (`scripts/coverage-floor`, 100.00)
  on top of the diff. A total is a number a change cannot move usefully; a stale
  floor eventually fails a green tree.
- There was no CD half at all: no tag-triggered release, no checksums, no local
  mirror of the commit stage, no versioned hooks and no way to wait for the remote
  verdict without polling.

## Decision

1. **One workflow, wide triggers.** `ci.yml` runs on `push: branches: ['**']`,
   on `pull_request` (with `ready_for_review`) and on `workflow_dispatch`;
   `ci-fast.yml` is deleted. The only stage that is not on every push is
   `Mutation`, gated by `github.event_name == 'pull_request' && !draft`, because
   it is the only one too slow to run twice. The required contexts stay `Lint`,
   `Test` and `Mutation` — every one of them always reports.
2. **Build first, then test that file.** The `Test` job runs `make build`, the
   suite with an atomic profile, `scripts/smoke.sh bin/prdash` and the coverage
   gate, then uploads `bin/prdash` as the run's artifact. `Build` is a step, never
   a job: a required context that does not exist either blocks every PR or has to
   be kept in sync by hand.
3. **Acceptance is a script over the artifact.** `scripts/smoke.sh` takes the
   binary path, creates a throwaway XDG tree, points `[tools].gh`/`glab` at a stub
   that fails, and asserts the CLI contract **both ways**: the three inbox
   sections print and an unreachable forge warns while exiting 0; an unknown flag,
   an unknown `worktrees` subcommand, a foreign path and a terminal-less TUI exit
   non-zero. Seconds, no credentials, no network — which is what makes it cheap
   enough to run on every commit.
4. **No total floor.** `scripts/diff-coverage.sh` keeps the 100% diff gate
   against the merge-base and prints the total; `scripts/coverage-floor` is
   deleted. The ratchet's job is done by the diff.
5. **Release is a separate file with one trigger.** `release.yml` fires on
   `push: tags: ['v*']`, refuses a tag not reachable from the default branch and a
   release that already exists, cross-compiles linux/darwin × amd64/arm64 with
   `CGO_ENABLED=0`, and publishes `tar.gz` + `checksums.txt` with
   `--verify-tag`. `contents: write` exists only in that job.
6. **Local parity, opt-in hooks, and a watchdog.** `make pre-push` runs the
   commit stage in the CI order; `make check` is the short version. The versioned
   `.githooks/` are installed with `make hooks`, the pre-push one is opt-in per
   clone (`git config hooks.prepush true`), and CI remains the authority.
   `scripts/watch-ci.sh` polls the forge (not a run id) and exits 0/1/2.

## Consequences

- A branch push and its PR cancel each other through the shared `concurrency`
  group keyed on the branch; `main` is never cancelled.
- `CI fast` disappears as a context. Nothing referenced it as required, and the
  ruleset never asked for it.
- A red `Test` now means the binary or the CLI contract is broken, which is what
  "the commit stage is green" has to mean.
- The smoke is **not** a journey test: it does not talk to a forge. The failure
  paths of the adapters are covered by the unit suite, and the smoke covers the
  wiring, the exit codes and the degradation contract.
- *Debt, stated instead of hidden*: `release.yml` rebuilds from the tagged commit
  instead of promoting the artifact `Test` uploaded. Source and flags are
  identical and prdash has no cgo, so the rebuild is reproducible; closing the gap
  needs downloading the run's artifact.
- There is no capacity/performance stage (rubric C6) and no UAT checklist
  (D5). Both are documented gaps, not silent ones.

## Verification

- `make build` then `scripts/smoke.sh bin/prdash` → PASS in ~1s (six assertions,
  including the four negative ones).
- `bash -n` over `scripts/smoke.sh`, `scripts/watch-ci.sh`,
  `scripts/diff-coverage.sh` and both hooks.
- `grep -n "coverage-floor|ci-fast" ` over the tracked files returns nothing.
- `make test` stays green (build + vet + gofmt + `go test -race`).
