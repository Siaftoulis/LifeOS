package music

import "testing"

// A confirmed answer may replace the stored tags.
func TestPlanRepairUsesMatchedAnswer(t *testing.T) {
	cur := metadataRow{
		ID: "dQw4w9WgXcQ", Title: "Rick Astley - Never Gonna Give You Up (Official Video)",
		Artist: "Rick Astley - Topic", Album: "", Thumbnail: "https://i.ytimg.com/vi/dQw4w9WgXcQ/hqdefault.jpg",
	}
	meta := EnrichedMetadata{
		Title: "Never Gonna Give You Up", Artist: "Rick Astley",
		Album: "Whenever You Need Somebody", Genre: "Pop", Year: 1987,
		CoverArtURL: "https://e-cdns-images.dzcdn.net/images/cover/abc/1000x1000-000000-80-0-0.jpg",
		deezerMatched: true, itunesMatched: true,
	}

	plan := planMetadataRepair(cur, meta)
	if !plan.Matched {
		t.Fatal("expected a matched plan")
	}
	if plan.Row.Title != "Never Gonna Give You Up" {
		t.Fatalf("title = %q", plan.Row.Title)
	}
	if plan.Row.Artist != "Rick Astley" || plan.Row.AlbumArtist != "Rick Astley" {
		t.Fatalf("artist = %q, album_artist = %q", plan.Row.Artist, plan.Row.AlbumArtist)
	}
	if plan.Row.Album != "Whenever You Need Somebody" || plan.Row.Year != 1987 {
		t.Fatalf("album = %q, year = %d", plan.Row.Album, plan.Row.Year)
	}
	if plan.Row.Thumbnail != meta.CoverArtURL {
		t.Fatalf("thumbnail = %q, want matched cover", plan.Row.Thumbnail)
	}
}

// A wrong database hit must not touch the stored tags.
func TestPlanRepairKeepsValuesWithoutMatch(t *testing.T) {
	cur := metadataRow{
		ID: "dQw4w9WgXcQ", Title: "Africa", Artist: "Toto", Album: "Toto IV", Year: 1982,
		Thumbnail: "https://i.ytimg.com/vi/dQw4w9WgXcQ/hqdefault.jpg",
	}
	meta := EnrichedMetadata{
		Title: "Africa (Live)", Artist: "Some Cover Band", Year: 2019,
		deezerMatched: true, itunesMatched: true,
	}

	plan := planMetadataRepair(cur, meta)
	if plan.Matched {
		t.Fatal("a live version by another artist must not match")
	}
	if plan.Row.Title != "Africa" || plan.Row.Artist != "Toto" || plan.Row.Year != 1982 {
		t.Fatalf("stored values changed: %+v", plan.Row)
	}
	if plan.Row.Thumbnail != cur.Thumbnail {
		t.Fatalf("own YouTube cover must stay, got %q", plan.Row.Thumbnail)
	}
}

// An unconfirmed third-party cover is replaced by the track's own picture.
func TestPlanRepairResetsUnconfirmedCover(t *testing.T) {
	cur := metadataRow{
		ID: "dQw4w9WgXcQ", Title: "Never Gonna Give You Up", Artist: "Rick Astley",
		Thumbnail: "https://e-cdns-images.dzcdn.net/images/cover/abc/1000x1000-000000-80-0-0.jpg",
	}

	plan := planMetadataRepair(cur, EnrichedMetadata{})
	if plan.Matched {
		t.Fatal("expected no match")
	}
	want := "https://i.ytimg.com/vi/dQw4w9WgXcQ/hqdefault.jpg"
	if plan.Row.Thumbnail != want {
		t.Fatalf("thumbnail = %q, want %q", plan.Row.Thumbnail, want)
	}
	if plan.Row.Title != cur.Title || plan.Row.Artist != cur.Artist {
		t.Fatalf("names changed: %+v", plan.Row)
	}
}

// A correct row stays as it is.
func TestPlanRepairNoChange(t *testing.T) {
	cur := metadataRow{
		ID: "dQw4w9WgXcQ", Title: "Never Gonna Give You Up", Artist: "Rick Astley",
		Album: "Whenever You Need Somebody", AlbumArtist: "Rick Astley", Year: 1987,
		Thumbnail: "https://i.ytimg.com/vi/dQw4w9WgXcQ/hqdefault.jpg",
	}
	plan := planMetadataRepair(cur, EnrichedMetadata{})
	if !sameRow(cur, plan.Row) {
		t.Fatalf("row changed without need: %+v", plan.Row)
	}
	if len(plan.Reasons) != 0 {
		t.Fatalf("reasons = %v, want none", plan.Reasons)
	}
}

// Video tags go away even when the databases give no answer.
func TestPlanRepairCleansTags(t *testing.T) {
	cur := metadataRow{
		ID: "dQw4w9WgXcQ", Title: "Never Gonna Give You Up (Official Video)", Artist: "Rick AstleyVEVO",
		Thumbnail: "https://i.ytimg.com/vi/dQw4w9WgXcQ/hqdefault.jpg",
	}
	plan := planMetadataRepair(cur, EnrichedMetadata{})
	if plan.Row.Title != "Never Gonna Give You Up" {
		t.Fatalf("title = %q", plan.Row.Title)
	}
	if plan.Row.Artist != "Rick Astley" {
		t.Fatalf("artist = %q", plan.Row.Artist)
	}
}

func TestIsThirdPartyCover(t *testing.T) {
	cases := map[string]bool{
		"https://e-cdns-images.dzcdn.net/images/cover/x/1000x1000.jpg": true,
		"https://is1-ssl.mzstatic.com/image/thumb/x/1400x1400bb.jpg":   true,
		"https://i.ytimg.com/vi/dQw4w9WgXcQ/hqdefault.jpg":            false,
		"": false,
	}
	for in, want := range cases {
		if got := isThirdPartyCover(in); got != want {
			t.Fatalf("isThirdPartyCover(%q) = %v, want %v", in, got, want)
		}
	}
}
