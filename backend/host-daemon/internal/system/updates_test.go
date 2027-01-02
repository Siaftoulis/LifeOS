package system

import "testing"

func TestPickLatestFromGitHubListIncludesAlphasAndOrdersBatchLetters(t *testing.T) {
	items := []GitHubReleaseResponse{
		{TagName: "v2.3.2", Name: "LifeOS v2.3.2", PublishedAt: "2027-01-01T10:00:00Z"},
		{TagName: "v2.3.2-a", Name: "LifeOS v2.3.2-a", Prerelease: true, PublishedAt: "2027-01-01T11:00:00Z"},
		{TagName: "v2.3.2-c", Name: "LifeOS v2.3.2-c", Prerelease: true, PublishedAt: "2027-01-01T13:00:00Z"},
		{TagName: "v2.3.2-b", Name: "LifeOS v2.3.2-b", Prerelease: false, PublishedAt: "2027-01-01T12:00:00Z"},
		{TagName: "v2.3.2-d", Name: "Draft", Draft: true, PublishedAt: "2027-01-01T14:00:00Z"},
	}

	got := pickLatestFromGitHubList(items)
	if got == nil {
		t.Fatalf("expected a release, got nil")
	}
	if got.TagName != "v2.3.2-c" {
		t.Fatalf("expected v2.3.2-c to win over v2.3.2/a/b and ignore draft v2.3.2-d, got %s", got.TagName)
	}
	if got.Channel != "alpha" {
		t.Fatalf("expected prerelease v2.3.2-c channel=alpha, got %q", got.Channel)
	}

	patchRel := releaseFromGitHub(GitHubReleaseResponse{TagName: "v2.3.2-b", Name: "LifeOS v2.3.2-b"})
	if patchRel.Channel != "patch" {
		t.Fatalf("expected non-prerelease single-letter tag channel=patch, got %q", patchRel.Channel)
	}
}
