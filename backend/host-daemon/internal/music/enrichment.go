package music

import (
	"context"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"strconv"
	"strings"
	"sync"
	"time"
	"unicode"
)

// EnrichedMetadata holds canonical track tags and high-res cover art.
type EnrichedMetadata struct {
	Title       string `json:"title"`
	Artist      string `json:"artist"`
	Album       string `json:"album"`
	AlbumArtist string `json:"album_artist"`
	TrackNumber int    `json:"track_number"`
	Year        int    `json:"year"`
	Genre       string `json:"genre"`
	ISRC        string `json:"isrc"`
	CoverArtURL string `json:"cover_art_url"`

	// deezerMatched and itunesMatched say whether a database answer passed
	// the title/artist check. A repair scan uses them to keep confirmed
	// values only, without asking the databases a second time.
	deezerMatched bool
	itunesMatched bool
}

var enrichmentHTTPClient = &http.Client{
	Timeout: 5 * time.Second,
}

// Metadata match limits. A public database answer is used only when its title
// and artist are close to what the user asked for; otherwise the original
// YouTube values stay and the wrong album, year or cover never reaches a track.
const (
	enrichCandidateLimit  = 5
	enrichMinTitleScore   = 0.8
	enrichMinArtistScore  = 0.5
	matchStopWordMaxChars = 2
)

// CleanTitle removes video artifacts like "(Official Video)", "[4K]", "ft. X", etc.
func CleanTitle(raw string) (cleaned string, extraArtist string) {
	s := raw
	// Common video tags to strip
	tags := []string{
		"(official video)", "[official video]", "(official audio)", "[official audio]",
		"(official music video)", "[official music video]", "(music video)", "[music video]",
		"(lyrics)", "[lyrics]", "(lyric video)", "[lyric video]", "(audio)", "[audio]",
		"(hd)", "[hd]", "(4k)", "[4k]", "(visualizer)", "[visualizer]", "(clip officiel)",
	}
	sLower := strings.ToLower(s)
	for _, tag := range tags {
		if idx := strings.Index(sLower, tag); idx >= 0 {
			s = s[:idx] + s[idx+len(tag):]
			sLower = strings.ToLower(s)
		}
	}

	// Extract features if present
	featMarkers := []string{" feat. ", " ft. ", " feat ", " ft "}
	for _, m := range featMarkers {
		if idx := strings.Index(strings.ToLower(s), m); idx >= 0 {
			extraArtist = strings.Trim(s[idx+len(m):], "()[] ")
			s = s[:idx]
			break
		}
	}

	return strings.TrimSpace(s), strings.TrimSpace(extraArtist)
}

// splitArtistFromTitle moves an "Artist - Title" prefix out of the title and
// removes it when the artist is already known, so the same name is not shown
// twice and the public databases can be searched with the real title.
func splitArtistFromTitle(title, artist string) (string, string) {
	title = strings.TrimSpace(title)
	artist = strings.TrimSpace(artist)
	if title == "" {
		return title, artist
	}
	if artist != "" {
		if strings.HasPrefix(strings.ToLower(title), strings.ToLower(artist)+" - ") {
			return strings.TrimSpace(title[len(artist)+3:]), artist
		}
		return title, artist
	}
	idx := strings.Index(title, " - ")
	if idx <= 0 {
		return title, artist
	}
	left := strings.TrimSpace(title[:idx])
	right := strings.TrimSpace(title[idx+3:])
	if left == "" || right == "" || len(title) > 160 {
		return title, artist
	}
	return right, left
}

// matchWords turns a name into comparable words: lower case, letters and
// digits only, short filler words dropped.
func matchWords(s string) map[string]bool {
	words := make(map[string]bool)
	var b strings.Builder
	flush := func() {
		w := b.String()
		b.Reset()
		if len([]rune(w)) <= matchStopWordMaxChars {
			return
		}
		switch w {
		case "the", "and", "feat", "with", "official", "video", "audio", "lyrics":
			return
		}
		words[w] = true
	}
	for _, r := range strings.ToLower(s) {
		if unicode.IsLetter(r) || unicode.IsDigit(r) {
			b.WriteRune(r)
			continue
		}
		flush()
	}
	flush()
	return words
}

func sharedWords(want, got map[string]bool) int {
	if len(want) > len(got) {
		want, got = got, want
	}
	count := 0
	for w := range want {
		if got[w] {
			count++
		}
	}
	return count
}

// nameScore compares two names. 1.0 means one name contains the other, so
// "Daft Punk - Get Lucky" matches "Get Lucky".
func nameScore(want, got string) float64 {
	wantWords := matchWords(want)
	gotWords := matchWords(got)
	if len(wantWords) == 0 || len(gotWords) == 0 {
		return 0
	}
	smallest := len(wantWords)
	if len(gotWords) < smallest {
		smallest = len(gotWords)
	}
	shared := sharedWords(wantWords, gotWords)
	if shared == 0 {
		return 0
	}
	if shared == len(gotWords) || shared == len(wantWords) {
		return 1
	}
	return float64(shared) / float64(smallest)
}

// metadataMatches reports whether a database answer is about the same song.
// A song with a one-word title also needs a matching artist.
func metadataMatches(wantTitle, wantArtist, gotTitle, gotArtist string) bool {
	if nameScore(wantTitle, gotTitle) < enrichMinTitleScore {
		return false
	}
	wantArtist = strings.TrimSpace(wantArtist)
	if wantArtist == "" {
		return true
	}
	gotArtist = strings.TrimSpace(gotArtist)
	if gotArtist == "" {
		return false
	}
	return nameScore(wantArtist, gotArtist) >= enrichMinArtistScore
}

func isCompilationAlbum(album string) bool {
	lower := strings.ToLower(strings.TrimSpace(album))
	if lower == "" {
		return false
	}
	markers := []string{
		"best of", "greatest hits", "anthology", "compilation",
		"the essential", "gold hits", "super hits", "mega hits",
	}
	for _, m := range markers {
		if strings.Contains(lower, m) {
			return true
		}
	}
	return false
}

// candidateAlbumMatches reports whether a database release matches the expected
// album when one is already known from YouTube Music.
func candidateAlbumMatches(wantAlbum, gotAlbum string) bool {
	want := strings.TrimSpace(wantAlbum)
	if want == "" {
		return true
	}
	got := strings.TrimSpace(gotAlbum)
	if got == "" {
		return false
	}
	return nameScore(want, got) >= 0.75
}

// EnrichMetadata queries public Deezer and iTunes endpoints concurrently to acquire
// canonical metadata, official album title, genre, year, ISRC, and high-res album art.
func EnrichMetadata(ctx context.Context, title, artist string) EnrichedMetadata {
	return EnrichMetadataWithHint(ctx, title, artist, "")
}

// EnrichMetadataWithHint enriches metadata while honoring an authoritative
// albumHint (for example from YouTube Music). Album and CoverArtURL are kept
// paired from the same matched release so a compilation cover cannot overwrite
// the track's real album art.
func EnrichMetadataWithHint(ctx context.Context, title, artist, albumHint string) EnrichedMetadata {
	cleanTitle, extraArtist := CleanTitle(title)
	if strings.TrimSpace(artist) == "" && extraArtist != "" {
		artist = extraArtist
	}
	wantTitle, wantArtist := splitArtistFromTitle(cleanTitle, artist)
	wantAlbum := strings.TrimSpace(albumHint)

	// Default metadata from inputs. Year stays 0 when unknown instead of
	// showing the current year on an old song.
	meta := EnrichedMetadata{
		Title:       wantTitle,
		Artist:      wantArtist,
		Album:       wantAlbum,
		AlbumArtist: wantArtist,
	}

	query := strings.TrimSpace(wantArtist + " " + wantTitle)
	if query == "" {
		return meta
	}

	var wg sync.WaitGroup
	var mu sync.Mutex
	var deezerMeta, itunesMeta EnrichedMetadata
	var hasDeezer, hasItunes bool

	// 1. Query Deezer API (excellent for ISRC and album data)
	wg.Add(1)
	go func() {
		defer wg.Done()
		dMeta, err := queryDeezerWithAlbum(ctx, query, wantTitle, wantArtist, wantAlbum)
		if err != nil {
			return
		}
		mu.Lock()
		deezerMeta = dMeta
		hasDeezer = true
		mu.Unlock()
	}()

	// 2. Query iTunes API (excellent for Genre, Year, and high-res art)
	wg.Add(1)
	go func() {
		defer wg.Done()
		itMeta, err := queryiTunesWithAlbum(ctx, query, wantTitle, wantArtist, wantAlbum)
		if err != nil {
			return
		}
		mu.Lock()
		itunesMeta = itMeta
		hasItunes = true
		mu.Unlock()
	}()

	wg.Wait()

	meta.deezerMatched = hasDeezer
	meta.itunesMatched = hasItunes

	// Decide which source is allowed to supply Album + CoverArtURL so both
	// fields always originate from the exact same release.
	pickDeezer := hasDeezer &&
		(wantAlbum == "" || candidateAlbumMatches(wantAlbum, deezerMeta.Album)) &&
		!(wantAlbum != "" && !isCompilationAlbum(wantAlbum) && isCompilationAlbum(deezerMeta.Album))
	pickItunes := hasItunes &&
		(wantAlbum == "" || candidateAlbumMatches(wantAlbum, itunesMeta.Album)) &&
		!(wantAlbum != "" && !isCompilationAlbum(wantAlbum) && isCompilationAlbum(itunesMeta.Album))

	if hasDeezer {
		if deezerMeta.Title != "" {
			meta.Title = deezerMeta.Title
		}
		if deezerMeta.Artist != "" {
			meta.Artist = deezerMeta.Artist
			meta.AlbumArtist = deezerMeta.Artist
		}
		if deezerMeta.ISRC != "" {
			meta.ISRC = deezerMeta.ISRC
		}
	}
	if hasItunes {
		if itunesMeta.Genre != "" {
			meta.Genre = itunesMeta.Genre
		}
		if itunesMeta.Year > 0 {
			meta.Year = itunesMeta.Year
		}
		if itunesMeta.TrackNumber > 0 {
			meta.TrackNumber = itunesMeta.TrackNumber
		}
	}

	// Prefer the release matching albumHint; avoid letting a compilation or
	// secondary provider replace the paired cover/album.
	switch {
	case pickDeezer && deezerMeta.Album != "" && deezerMeta.CoverArtURL != "" &&
		!(pickItunes && isCompilationAlbum(deezerMeta.Album) && !isCompilationAlbum(itunesMeta.Album)):
		if meta.Album == "" {
			meta.Album = deezerMeta.Album
		}
		meta.CoverArtURL = deezerMeta.CoverArtURL
	case pickItunes && itunesMeta.CoverArtURL != "":
		if meta.Album == "" && itunesMeta.Album != "" {
			meta.Album = itunesMeta.Album
		}
		meta.CoverArtURL = itunesMeta.CoverArtURL
	case pickDeezer && deezerMeta.CoverArtURL != "":
		if meta.Album == "" && deezerMeta.Album != "" {
			meta.Album = deezerMeta.Album
		}
		meta.CoverArtURL = deezerMeta.CoverArtURL
	}

	return meta
}

func queryDeezer(ctx context.Context, query, wantTitle, wantArtist string) (EnrichedMetadata, error) {
	return queryDeezerWithAlbum(ctx, query, wantTitle, wantArtist, "")
}

func scoreMetadataCandidate(wantTitle, wantArtist, wantAlbum, gotTitle, gotArtist, gotAlbum string) (float64, bool) {
	if !metadataMatches(wantTitle, wantArtist, gotTitle, gotArtist) {
		return 0, false
	}
	score := nameScore(wantTitle, gotTitle) + nameScore(wantArtist, gotArtist)
	wantIsComp := isCompilationAlbum(wantAlbum)
	if wantAlbum != "" {
		if candidateAlbumMatches(wantAlbum, gotAlbum) {
			score += 2.0
		} else if isCompilationAlbum(gotAlbum) && !wantIsComp {
			score -= 2.0
		}
	} else if isCompilationAlbum(gotAlbum) {
		score -= 0.75
	}
	return score, true
}

func queryDeezerWithAlbum(ctx context.Context, query, wantTitle, wantArtist, wantAlbum string) (EnrichedMetadata, error) {
	reqURL := fmt.Sprintf("https://api.deezer.com/search?limit=%d&q=%s", enrichCandidateLimit, url.QueryEscape(query))
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, reqURL, nil)
	if err != nil {
		return EnrichedMetadata{}, err
	}

	resp, err := enrichmentHTTPClient.Do(req)
	if err != nil {
		return EnrichedMetadata{}, err
	}
	defer resp.Body.Close()

	if resp.StatusCode != http.StatusOK {
		return EnrichedMetadata{}, fmt.Errorf("deezer status %d", resp.StatusCode)
	}

	data, err := io.ReadAll(resp.Body)
	if err != nil {
		return EnrichedMetadata{}, err
	}

	var res struct {
		Data []struct {
			Title  string `json:"title"`
			ISRC   string `json:"isrc"`
			Artist struct {
				Name string `json:"name"`
			} `json:"artist"`
			Album struct {
				Title   string `json:"title"`
				CoverXL string `json:"cover_xl"`
			} `json:"album"`
		} `json:"data"`
	}

	if err := json.Unmarshal(data, &res); err != nil || len(res.Data) == 0 {
		return EnrichedMetadata{}, fmt.Errorf("no deezer results")
	}

	var best EnrichedMetadata
	bestScore := -1.0
	found := false

	for _, top := range res.Data {
		score, ok := scoreMetadataCandidate(wantTitle, wantArtist, wantAlbum, top.Title, top.Artist.Name, top.Album.Title)
		if !ok {
			continue
		}
		if !found || score > bestScore {
			found = true
			bestScore = score
			best = EnrichedMetadata{
				Title:       top.Title,
				Artist:      top.Artist.Name,
				Album:       top.Album.Title,
				ISRC:        top.ISRC,
				CoverArtURL: top.Album.CoverXL,
			}
		}
	}
	if found {
		return best, nil
	}
	return EnrichedMetadata{}, fmt.Errorf("no deezer result matched %q by %q", wantTitle, wantArtist)
}

func queryiTunes(ctx context.Context, query, wantTitle, wantArtist string) (EnrichedMetadata, error) {
	return queryiTunesWithAlbum(ctx, query, wantTitle, wantArtist, "")
}

func queryiTunesWithAlbum(ctx context.Context, query, wantTitle, wantArtist, wantAlbum string) (EnrichedMetadata, error) {
	reqURL := fmt.Sprintf("https://itunes.apple.com/search?term=%s&entity=song&limit=%d", url.QueryEscape(query), enrichCandidateLimit)
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, reqURL, nil)
	if err != nil {
		return EnrichedMetadata{}, err
	}

	resp, err := enrichmentHTTPClient.Do(req)
	if err != nil {
		return EnrichedMetadata{}, err
	}
	defer resp.Body.Close()

	if resp.StatusCode != http.StatusOK {
		return EnrichedMetadata{}, fmt.Errorf("itunes status %d", resp.StatusCode)
	}

	data, err := io.ReadAll(resp.Body)
	if err != nil {
		return EnrichedMetadata{}, err
	}

	var res struct {
		Results []struct {
			TrackName      string `json:"trackName"`
			ArtistName     string `json:"artistName"`
			CollectionName string `json:"collectionName"`
			ArtworkUrl100  string `json:"artworkUrl100"`
			PrimaryGenre   string `json:"primaryGenreName"`
			ReleaseDate    string `json:"releaseDate"`
			TrackNumber    int    `json:"trackNumber"`
		} `json:"results"`
	}

	if err := json.Unmarshal(data, &res); err != nil || len(res.Results) == 0 {
		return EnrichedMetadata{}, fmt.Errorf("no itunes results")
	}

	var best EnrichedMetadata
	bestScore := -1.0
	found := false

	for _, top := range res.Results {
		score, ok := scoreMetadataCandidate(wantTitle, wantArtist, wantAlbum, top.TrackName, top.ArtistName, top.CollectionName)
		if !ok {
			continue
		}
		if !found || score > bestScore {
			found = true
			bestScore = score
			// Scale to studio high-res 1200x1200 (client downsizes further for lists / Data Saver)
			hiResArt := strings.ReplaceAll(top.ArtworkUrl100, "100x100bb.jpg", "1200x1200bb.jpg")
			year := 0
			if len(top.ReleaseDate) >= 4 {
				year, _ = strconv.Atoi(top.ReleaseDate[:4])
			}
			best = EnrichedMetadata{
				Title:       top.TrackName,
				Artist:      top.ArtistName,
				Album:       top.CollectionName,
				Genre:       top.PrimaryGenre,
				Year:        year,
				TrackNumber: top.TrackNumber,
				CoverArtURL: hiResArt,
			}
		}
	}
	if found {
		return best, nil
	}
	return EnrichedMetadata{}, fmt.Errorf("no itunes result matched %q by %q", wantTitle, wantArtist)
}
