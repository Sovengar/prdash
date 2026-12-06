package tui

import (
	"strings"
	"testing"

	"prdash/internal/forge"
	"prdash/internal/forge/model"
)

func fixupItems() []model.Item {
	it := mkItem("github", "github.com", "acme/widget", "Add widget", 1, "")
	it.State = "open"
	it.Merge = model.MergeRulesAll()
	it.Fixups = 2
	it.FixupsKnown = true
	return []model.Item{it}
}

func TestMergeRebaseBlockedByFixupCommits(t *testing.T) {
	for _, key := range []string{"m", "r"} {
		t.Run(key, func(t *testing.T) {
			f := newMergeFixture(t, fixupItems()...)
			m := press(t, f.m, "m")
			m = press(t, m, key)

			if m.actionBusy {
				t.Error("the merge should not launch")
			}
			if !strings.Contains(toasts(m), "fixup") {
				t.Errorf("the notice does not explain the block: %q", toasts(m))
			}
		})
	}
}

func TestMergeSquashAllowedWithFixupCommits(t *testing.T) {
	f := newMergeFixture(t, fixupItems()...)
	m := press(t, f.m, "m")
	m = press(t, m, "s")

	out := waitOutcome(t, m)
	if !out.OK || out.Mode != forge.Squash {
		t.Fatalf("outcome = %+v, want a squash merge", out)
	}
	if got := f.adp.MergeModeCount(forge.Squash); got != 1 {
		t.Errorf("the forge received %d squash merges, want 1", got)
	}
}
