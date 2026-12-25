package music

import "testing"

// A public database answer may fill a track only when it is the same song.
// Otherwise a wrong hit renames the track and shows a foreign cover.
func TestMetadataMatches(t *testing.T) {
	cases := []struct {
		name                  string
		wantTitle, wantArtist string
		gotTitle, gotArtist   string
		want                  bool
	}{
		{name: "exact", wantTitle: "Get Lucky", wantArtist: "Daft Punk", gotTitle: "Get Lucky", gotArtist: "Daft Punk", want: true},
		{name: "artist with features", wantTitle: "Get Lucky", wantArtist: "Daft Punk", gotTitle: "Get Lucky", gotArtist: "Daft Punk feat. Pharrell Williams", want: true},
		{name: "title with artist prefix", wantTitle: "Daft Punk - Get Lucky", wantArtist: "Daft Punk", gotTitle: "Get Lucky", gotArtist: "Daft Punk", want: true},
		{name: "wrong artist", wantTitle: "Get Lucky", wantArtist: "Daft Punk", gotTitle: "Get Lucky", gotArtist: "Mark Ronson", want: false},
		{name: "wrong title", wantTitle: "Africa", wantArtist: "Toto", gotTitle: "Africain", gotArtist: "Toto", want: false},
		{name: "no artist to compare", wantTitle: "Africa", wantArtist: "", gotTitle: "Africa", gotArtist: "Toto", want: true},
		{name: "empty answer", wantTitle: "Africa", wantArtist: "Toto", gotTitle: "", gotArtist: "", want: false},
	}

	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			got := metadataMatches(tc.wantTitle, tc.wantArtist, tc.gotTitle, tc.gotArtist)
			if got != tc.want {
				t.Fatalf("metadataMatches(%q, %q, %q, %q) = %v, want %v",
					tc.wantTitle, tc.wantArtist, tc.gotTitle, tc.gotArtist, got, tc.want)
			}
		})
	}
}

func TestSplitArtistFromTitle(t *testing.T) {
	cases := []struct {
		title, artist         string
		wantTitle, wantArtist string
	}{
		{title: "Daft Punk - Get Lucky", artist: "", wantTitle: "Get Lucky", wantArtist: "Daft Punk"},
		{title: "Daft Punk - Get Lucky", artist: "Daft Punk", wantTitle: "Get Lucky", wantArtist: "Daft Punk"},
		{title: "Daft Punk - Get Lucky", artist: "Mark Ronson", wantTitle: "Daft Punk - Get Lucky", wantArtist: "Mark Ronson"},
		{title: "Get Lucky", artist: "Daft Punk", wantTitle: "Get Lucky", wantArtist: "Daft Punk"},
		{title: "Love - Hate - Live", artist: "", wantTitle: "Hate - Live", wantArtist: "Love"},
	}

	for _, tc := range cases {
		gotTitle, gotArtist := splitArtistFromTitle(tc.title, tc.artist)
		if gotTitle != tc.wantTitle || gotArtist != tc.wantArtist {
			t.Fatalf("splitArtistFromTitle(%q, %q) = (%q, %q), want (%q, %q)",
				tc.title, tc.artist, gotTitle, gotArtist, tc.wantTitle, tc.wantArtist)
		}
	}
}

func TestNormalizeSearchDisplay(t *testing.T) {
	cases := []struct {
		title, artist         string
		wantTitle, wantArtist string
	}{
		{title: "Daft Punk - Get Lucky (Official Video)", artist: "Daft Punk", wantTitle: "Get Lucky", wantArtist: "Daft Punk"},
		{title: "Get Lucky (Official Audio)", artist: "Daft Punk", wantTitle: "Get Lucky", wantArtist: "Daft Punk"},
		{title: "Toto - Africa", artist: "Toto - Topic", wantTitle: "Africa", wantArtist: "Toto"},
		{title: "Africa", artist: "Toto", wantTitle: "Africa", wantArtist: "Toto"},
	}
	for _, tc := range cases {
		gotTitle, gotArtist := normalizeSearchDisplay(tc.title, tc.artist)
		if gotTitle != tc.wantTitle || gotArtist != tc.wantArtist {
			t.Fatalf("normalizeSearchDisplay(%q, %q) = (%q, %q), want (%q, %q)",
				tc.title, tc.artist, gotTitle, gotArtist, tc.wantTitle, tc.wantArtist)
		}
	}
}

func TestCleanArtistToken(t *testing.T) {
	cases := map[string]string{
		"Daft Punk - Topic": "Daft Punk",
		"TotoVEVO":          "Toto",
		"Toto VEVO":         "Toto",
		"Real Artist":       "Real Artist",
	}
	for in, want := range cases {
		if got := cleanArtistToken(in); got != want {
			t.Fatalf("cleanArtistToken(%q) = %q, want %q", in, got, want)
		}
	}
}

func TestIsCompilationAlbum(t *testing.T) {
	cases := map[string]bool{
		"":                         false,
		"Logia Tis Nihtas":         false,
		"Tosa Hiliometra [Best Of]": true,
		"Greatest Hits Vol. 1":     true,
		"The Essential Collection": true,
		"Golden Anthology":         true,
		"Summer Compilation":       true,
	}
	for in, want := range cases {
		if got := isCompilationAlbum(in); got != want {
			t.Fatalf("isCompilationAlbum(%q) = %v, want %v", in, got, want)
		}
	}
}

func TestCandidateAlbumMatches(t *testing.T) {
	cases := []struct {
		wantAlbum string
		gotAlbum  string
		want      bool
	}{
		{wantAlbum: "", gotAlbum: "Anything", want: true},
		{wantAlbum: "Logia Tis Nihtas", gotAlbum: "", want: false},
		{wantAlbum: "Logia Tis Nihtas", gotAlbum: "Logia Tis Nihtas", want: true},
		{wantAlbum: "Logia Tis Nihtas", gotAlbum: "Logia Tis Nihtas (Deluxe)", want: true},
		{wantAlbum: "Logia Tis Nihtas", gotAlbum: "Tosa Hiliometra [Best Of]", want: false},
	}
	for _, tc := range cases {
		if got := candidateAlbumMatches(tc.wantAlbum, tc.gotAlbum); got != tc.want {
			t.Fatalf("candidateAlbumMatches(%q, %q) = %v, want %v", tc.wantAlbum, tc.gotAlbum, got, tc.want)
		}
	}
}
