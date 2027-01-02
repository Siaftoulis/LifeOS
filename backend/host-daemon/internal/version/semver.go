package version

import (
	"fmt"
	"math/big"
	"regexp"
	"strings"
)

// SemVer represents a Semantic Versioning 2.0.0 version with arbitrary-precision
// numeric components (no upper bound on MAJOR, MINOR, or PATCH).
type SemVer struct {
	Major      *big.Int
	Minor      *big.Int
	Patch      *big.Int
	Prerelease []string
	Build      []string
	Raw        string
}

var (
	numericIdentRe = regexp.MustCompile(`^(?:0|[1-9][0-9]*)$`)
	alphaIdentRe   = regexp.MustCompile(`^[0-9A-Za-z-]+$`)
	buildIdentRe   = regexp.MustCompile(`^[0-9A-Za-z-]+$`)
)

// ParseSemVer parses and strictly validates a SemVer 2.0.0 string.
// Accepts an optional leading "v" (e.g., "v2.0.0").
// Rejects leading zeros (e.g., "01.0.0", "1.02.0", "1.0.003"), negative numbers,
// missing numeric components, empty identifiers, and invalid characters.
func ParseSemVer(input string) (SemVer, error) {
	raw := strings.TrimSpace(input)
	if raw == "" {
		return SemVer{}, fmt.Errorf("empty version string")
	}

	s := strings.TrimPrefix(raw, "v")
	if s == "" {
		return SemVer{}, fmt.Errorf("invalid version %q", input)
	}

	var buildParts []string
	if plusIdx := strings.IndexByte(s, '+'); plusIdx >= 0 {
		buildRaw := s[plusIdx+1:]
		s = s[:plusIdx]
		if buildRaw == "" {
			return SemVer{}, fmt.Errorf("empty build metadata in %q", input)
		}
		buildParts = strings.Split(buildRaw, ".")
		for _, ident := range buildParts {
			if ident == "" || !buildIdentRe.MatchString(ident) {
				return SemVer{}, fmt.Errorf("invalid build metadata identifier %q in %q", ident, input)
			}
		}
	}

	var preParts []string
	if dashIdx := strings.IndexByte(s, '-'); dashIdx >= 0 {
		preRaw := s[dashIdx+1:]
		s = s[:dashIdx]
		if preRaw == "" {
			return SemVer{}, fmt.Errorf("empty prerelease identifier in %q", input)
		}
		preParts = strings.Split(preRaw, ".")
		for _, ident := range preParts {
			if ident == "" || !alphaIdentRe.MatchString(ident) {
				return SemVer{}, fmt.Errorf("invalid prerelease identifier %q in %q", ident, input)
			}
			// Numeric prerelease identifiers must not have leading zeros.
			if isAllDigits(ident) && !numericIdentRe.MatchString(ident) {
				return SemVer{}, fmt.Errorf("leading zero in numeric prerelease identifier %q in %q", ident, input)
			}
		}
	}

	coreParts := strings.Split(s, ".")
	if len(coreParts) != 3 {
		return SemVer{}, fmt.Errorf("version %q must have exactly 3 numeric components (MAJOR.MINOR.PATCH)", input)
	}

	nums := make([]*big.Int, 3)
	for i, part := range coreParts {
		if !numericIdentRe.MatchString(part) {
			return SemVer{}, fmt.Errorf("invalid numeric component %q in version %q (leading zeros and non-digits forbidden)", part, input)
		}
		n, ok := new(big.Int).SetString(part, 10)
		if !ok {
			return SemVer{}, fmt.Errorf("failed to parse numeric component %q in %q", part, input)
		}
		nums[i] = n
	}

	return SemVer{
		Major:      nums[0],
		Minor:      nums[1],
		Patch:      nums[2],
		Prerelease: preParts,
		Build:      buildParts,
		Raw:        raw,
	}, nil
}

// MustParseSemVer parses a SemVer string or panics (intended for package constants/tests).
func MustParseSemVer(input string) SemVer {
	v, err := ParseSemVer(input)
	if err != nil {
		panic(err)
	}
	return v
}

// String returns the canonical MAJOR.MINOR.PATCH[-prerelease][+build] string without a leading "v".
func (v SemVer) String() string {
	if v.Major == nil || v.Minor == nil || v.Patch == nil {
		return ""
	}
	out := fmt.Sprintf("%s.%s.%s", v.Major.String(), v.Minor.String(), v.Patch.String())
	if len(v.Prerelease) > 0 {
		out += "-" + strings.Join(v.Prerelease, ".")
	}
	if len(v.Build) > 0 {
		out += "+" + strings.Join(v.Build, ".")
	}
	return out
}

// CoreString returns MAJOR.MINOR.PATCH without prerelease or build metadata.
func (v SemVer) CoreString() string {
	if v.Major == nil || v.Minor == nil || v.Patch == nil {
		return ""
	}
	return fmt.Sprintf("%s.%s.%s", v.Major.String(), v.Minor.String(), v.Patch.String())
}

// Tag returns the canonical git tag "vMAJOR.MINOR.PATCH[-prerelease]".
func (v SemVer) Tag() string {
	out := "v" + v.CoreString()
	if len(v.Prerelease) > 0 {
		out += "-" + strings.Join(v.Prerelease, ".")
	}
	return out
}

func isBatchLetter(pre []string) bool {
	return len(pre) == 1 && len(pre[0]) == 1 && pre[0][0] >= 'a' && pre[0][0] <= 'z'
}

func prereleaseRank(pre []string) int {
	if len(pre) == 0 {
		return 1 // stable base release (e.g. 2.3.2)
	}
	if isBatchLetter(pre) {
		return 2 // post-release alphabetical batch patch (e.g. 2.3.2-a < 2.3.2-b < 2.3.2-c)
	}
	return 0 // standard SemVer prerelease (e.g. 2.3.2-alpha.1, 2.3.2-rc.1)
}

// Compare compares v to other according to SemVer 2.0.0 precedence rules,
// extended for LifeOS single-letter batch updates (base < -a < -b < -c < next patch).
// Returns -1 if v < other, 0 if v == other, +1 if v > other.
// Build metadata is ignored for precedence.
func (v SemVer) Compare(other SemVer) int {
	if c := v.Major.Cmp(other.Major); c != 0 {
		return c
	}
	if c := v.Minor.Cmp(other.Minor); c != 0 {
		return c
	}
	if c := v.Patch.Cmp(other.Patch); c != 0 {
		return c
	}

	r1, r2 := prereleaseRank(v.Prerelease), prereleaseRank(other.Prerelease)
	if r1 != r2 {
		if r1 < r2 {
			return -1
		}
		return 1
	}
	if r1 == 1 {
		return 0
	}
	if r1 == 2 {
		if v.Prerelease[0] < other.Prerelease[0] {
			return -1
		}
		if v.Prerelease[0] > other.Prerelease[0] {
			return 1
		}
		return 0
	}

	minLen := len(v.Prerelease)
	if len(other.Prerelease) < minLen {
		minLen = len(other.Prerelease)
	}
	for i := 0; i < minLen; i++ {
		a, b := v.Prerelease[i], other.Prerelease[i]
		if a == b {
			continue
		}
		aNum, bNum := isAllDigits(a), isAllDigits(b)
		if aNum && bNum {
			ai, _ := new(big.Int).SetString(a, 10)
			bi, _ := new(big.Int).SetString(b, 10)
			if c := ai.Cmp(bi); c != 0 {
				return c
			}
			continue
		}
		if aNum != bNum {
			if aNum {
				return -1
			}
			return 1
		}
		if a < b {
			return -1
		}
		return 1
	}

	if len(v.Prerelease) < len(other.Prerelease) {
		return -1
	}
	if len(v.Prerelease) > len(other.Prerelease) {
		return 1
	}
	return 0
}

// CompareStrings parses both strings as SemVer 2.0.0 and compares them.
func CompareStrings(a, b string) (int, error) {
	va, err := ParseSemVer(a)
	if err != nil {
		return 0, err
	}
	vb, err := ParseSemVer(b)
	if err != nil {
		return 0, err
	}
	return va.Compare(vb), nil
}

// ValidateTransition checks whether a new release version is strictly higher than the previous version.
func ValidateTransition(previous, next, bumpType string) error {
	prev, err := ParseSemVer(previous)
	if err != nil {
		return fmt.Errorf("invalid previous version: %w", err)
	}
	nxt, err := ParseSemVer(next)
	if err != nil {
		return fmt.Errorf("invalid next version: %w", err)
	}
	if nxt.Compare(prev) <= 0 {
		return fmt.Errorf("next version %s must be strictly greater than previous version %s", nxt.String(), prev.String())
	}
	switch bumpType {
	case "major":
		expectedMajor := new(big.Int).Add(prev.Major, big.NewInt(1))
		if nxt.Major.Cmp(expectedMajor) != 0 || nxt.Minor.Sign() != 0 || nxt.Patch.Sign() != 0 {
			return fmt.Errorf("major bump from %s expected %s.0.0, got %s", prev.CoreString(), expectedMajor.String(), nxt.CoreString())
		}
	case "minor":
		expectedMinor := new(big.Int).Add(prev.Minor, big.NewInt(1))
		if nxt.Major.Cmp(prev.Major) != 0 || nxt.Minor.Cmp(expectedMinor) != 0 || nxt.Patch.Sign() != 0 {
			return fmt.Errorf("minor bump from %s expected %s.%s.0, got %s", prev.CoreString(), prev.Major.String(), expectedMinor.String(), nxt.CoreString())
		}
	case "patch":
		expectedPatch := new(big.Int).Add(prev.Patch, big.NewInt(1))
		if nxt.Major.Cmp(prev.Major) != 0 || nxt.Minor.Cmp(prev.Minor) != 0 || nxt.Patch.Cmp(expectedPatch) != 0 {
			return fmt.Errorf("patch bump from %s expected %s.%s.%s, got %s", prev.CoreString(), prev.Major.String(), prev.Minor.String(), expectedPatch.String(), nxt.CoreString())
		}
	}
	return nil
}

func isAllDigits(s string) bool {
	if s == "" {
		return false
	}
	for i := 0; i < len(s); i++ {
		if s[i] < '0' || s[i] > '9' {
			return false
		}
	}
	return true
}
