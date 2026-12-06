package state

import (
	"strings"
	"testing"
)

// A squash folds fixup commits; rebase and merge-commit would carry them as commits.
func TestFixupBlockGatesEveryModeButSquash(t *testing.T) {
	it := base()
	it.Fixups = 2

	if block := FixupBlock(it, true); block.Hard || block.Reason != "" {
		t.Errorf("squash blocked: %+v, want no block", block)
	}
	block := FixupBlock(it, false)
	if !block.Hard {
		t.Errorf("rebase/merge-commit not blocked: %+v", block)
	}
	if !strings.Contains(block.Reason, "fixup") || !strings.Contains(block.Reason, "autosquash") {
		t.Errorf("Reason = %q, want it to name fixups and autosquash", block.Reason)
	}
}

func TestFixupBlockIgnoresACleanHead(t *testing.T) {
	if block := FixupBlock(base(), false); block.Hard {
		t.Errorf("no fixups blocked anyway: %+v", block)
	}
}
