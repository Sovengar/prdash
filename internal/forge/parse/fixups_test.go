package parse

import (
	"testing"

	"prdash/internal/forge/model"
)

// The aliased commit list is the only place the fixup count can come from.
func TestGHNodeCountsFixupCommits(t *testing.T) {
	raw := `{"data":{"search":{"pageInfo":{"hasNextPage":false,"endCursor":null},
		"nodes":[{"number":7,"title":"T","url":"u","state":"OPEN","isDraft":false,
		"headRefName":"f","baseRefName":"main","author":{"login":"me"},
		"repository":{"nameWithOwner":"acme/widget","name":"widget","owner":{"login":"acme"}},
		"fixupCommits":{"nodes":[
			{"commit":{"messageHeadline":"A"}},
			{"commit":{"messageHeadline":"fixup! A"}},
			{"commit":{"messageHeadline":"squash! A"}},
			{"commit":{"messageHeadline":"amend! A"}},
			{"commit":{"messageHeadline":"fixup without bang"}}
		]}}]}}}`
	items, _, err := ParseGHGraphQLSearch(raw)
	if err != nil {
		t.Fatalf("ParseGHGraphQLSearch: %v", err)
	}
	if !items[0].FixupsKnown {
		t.Error("FixupsKnown = false, want true: the query carried the list")
	}
	if items[0].Fixups != 3 {
		t.Errorf("Fixups = %d, want 3", items[0].Fixups)
	}
}

func TestGLMRCountsFixupCommits(t *testing.T) {
	raw := `{"data":{"currentUser":{"authoredMergeRequests":{"pageInfo":{"hasNextPage":false},
		"nodes":[{"iid":7,"title":"T","webUrl":"u","state":"opened",
		"sourceBranch":"f","targetBranch":"main","author":{"username":"me"},
		"project":{"fullPath":"g/p","name":"p"},
		"commits":{"nodes":[{"title":"A"},{"title":"fixup! A"}]}}]}}}}`
	items, _, err := ParseGLGraphQL(raw)
	if err != nil {
		t.Fatalf("ParseGLGraphQL: %v", err)
	}
	if !items[0].FixupsKnown || items[0].Fixups != 1 {
		t.Errorf("Fixups = known:%v count:%d, want known true count 1",
			items[0].FixupsKnown, items[0].Fixups)
	}
}

// Without the field the count must stay unknown, not read as "no fixups".
func TestGLMRWithoutCommitsStaysUnknown(t *testing.T) {
	mr := makeMR("g/p", "p")
	it := itemFromGLMR(mr, model.SectionReview, model.ReviewRequested)
	if it.FixupsKnown {
		t.Error("FixupsKnown = true, want false: the answer had no commit list")
	}
}
