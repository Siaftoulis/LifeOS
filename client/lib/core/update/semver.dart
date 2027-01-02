/// Arbitrary-precision Semantic Versioning 2.0.0 parser, validator, and comparator.
///
/// Uses [BigInt] for MAJOR, MINOR, and PATCH so there is no artificial upper bound
/// on any numeric component (e.g. `1.0.999 < 1.0.1000`, `2.100.10000` all work).
class SemVer implements Comparable<SemVer> {
  final BigInt major;
  final BigInt minor;
  final BigInt patch;
  final List<String> prerelease;
  final List<String> build;
  final String raw;

  const SemVer({
    required this.major,
    required this.minor,
    required this.patch,
    this.prerelease = const [],
    this.build = const [],
    required this.raw,
  });

  static final RegExp _numericIdent = RegExp(r'^(?:0|[1-9][0-9]*)$');
  static final RegExp _alphaIdent = RegExp(r'^[0-9A-Za-z-]+$');
  static final RegExp _allDigits = RegExp(r'^[0-9]+$');

  /// Parses and strictly validates a SemVer 2.0.0 string.
  /// Accepts an optional leading `v` (e.g. `v2.0.0`).
  /// Rejects leading zeros (`01.0.0`, `1.02.0`, `1.0.003`), negatives, and missing components.
  factory SemVer.parse(String input) {
    final raw = input.trim();
    if (raw.isEmpty) {
      throw FormatException('Empty version string');
    }

    var s = raw.startsWith('v') ? raw.substring(1) : raw;
    if (s.isEmpty) {
      throw FormatException('Invalid version "$input"');
    }

    List<String> buildParts = const [];
    final plusIdx = s.indexOf('+');
    if (plusIdx >= 0) {
      final buildRaw = s.substring(plusIdx + 1);
      s = s.substring(0, plusIdx);
      if (buildRaw.isEmpty) {
        throw FormatException('Empty build metadata in "$input"');
      }
      buildParts = buildRaw.split('.');
      for (final ident in buildParts) {
        if (ident.isEmpty || !_alphaIdent.hasMatch(ident)) {
          throw FormatException('Invalid build metadata identifier "$ident" in "$input"');
        }
      }
    }

    List<String> preParts = const [];
    final dashIdx = s.indexOf('-');
    if (dashIdx >= 0) {
      final preRaw = s.substring(dashIdx + 1);
      s = s.substring(0, dashIdx);
      if (preRaw.isEmpty) {
        throw FormatException('Empty prerelease identifier in "$input"');
      }
      preParts = preRaw.split('.');
      for (final ident in preParts) {
        if (ident.isEmpty || !_alphaIdent.hasMatch(ident)) {
          throw FormatException('Invalid prerelease identifier "$ident" in "$input"');
        }
        if (_allDigits.hasMatch(ident) && !_numericIdent.hasMatch(ident)) {
          throw FormatException('Leading zero in numeric prerelease identifier "$ident" in "$input"');
        }
      }
    }

    final coreParts = s.split('.');
    if (coreParts.length != 3) {
      throw FormatException('Version "$input" must have exactly 3 numeric components (MAJOR.MINOR.PATCH)');
    }

    final nums = <BigInt>[];
    for (final part in coreParts) {
      if (!_numericIdent.hasMatch(part)) {
        throw FormatException('Invalid numeric component "$part" in "$input" (leading zeros forbidden)');
      }
      nums.add(BigInt.parse(part));
    }

    return SemVer(
      major: nums[0],
      minor: nums[1],
      patch: nums[2],
      prerelease: preParts,
      build: buildParts,
      raw: raw,
    );
  }

  /// Returns `null` instead of throwing when [input] is not valid SemVer 2.0.0.
  static SemVer? tryParse(String input) {
    try {
      return SemVer.parse(input);
    } catch (_) {
      return null;
    }
  }

  String get coreString => '$major.$minor.$patch';

  String get tag => prerelease.isEmpty ? 'v$coreString' : 'v$coreString-${prerelease.join('.')}';

  @override
  String toString() {
    final buf = StringBuffer(coreString);
    if (prerelease.isNotEmpty) {
      buf.write('-${prerelease.join('.')}');
    }
    if (build.isNotEmpty) {
      buf.write('+${build.join('.')}');
    }
    return buf.toString();
  }

  bool get isBatchPatch =>
      prerelease.length == 1 &&
      prerelease[0].length == 1 &&
      prerelease[0].codeUnitAt(0) >= 0x61 &&
      prerelease[0].codeUnitAt(0) <= 0x7A;

  int get _prereleaseRank {
    if (prerelease.isEmpty) return 1; // stable base release (e.g. 2.3.2)
    if (isBatchPatch) return 2; // ascending batch patch (2.3.2-a < 2.3.2-b < 2.3.2-c)
    return 0; // standard SemVer prerelease (e.g. 2.3.2-alpha.1, 2.3.2-rc.1)
  }

  @override
  int compareTo(SemVer other) {
    final maj = major.compareTo(other.major);
    if (maj != 0) return maj;
    final min = minor.compareTo(other.minor);
    if (min != 0) return min;
    final pat = patch.compareTo(other.patch);
    if (pat != 0) return pat;

    // Build metadata is ignored per SemVer 2.0.0 §10.
    // Single lowercase letter suffixes (-a..-z) represent ascending LifeOS
    // post-release batch updates: prerelease < base < -a < -b < -c < next patch.
    final r1 = _prereleaseRank;
    final r2 = other._prereleaseRank;
    if (r1 != r2) return r1.compareTo(r2);
    if (r1 == 1) return 0;
    if (r1 == 2) return prerelease[0].compareTo(other.prerelease[0]);

    final minLen = prerelease.length < other.prerelease.length
        ? prerelease.length
        : other.prerelease.length;
    for (var i = 0; i < minLen; i++) {
      final a = prerelease[i];
      final b = other.prerelease[i];
      if (a == b) continue;

      final aNum = _allDigits.hasMatch(a);
      final bNum = _allDigits.hasMatch(b);
      if (aNum && bNum) {
        final c = BigInt.parse(a).compareTo(BigInt.parse(b));
        if (c != 0) return c;
        continue;
      }
      if (aNum != bNum) {
        return aNum ? -1 : 1;
      }
      return a.compareTo(b);
    }

    return prerelease.length.compareTo(other.prerelease.length);
  }

  @override
  bool operator ==(Object other) => other is SemVer && compareTo(other) == 0;

  @override
  int get hashCode => Object.hash(major, minor, patch, Object.hashAll(prerelease));

  bool operator <(SemVer other) => compareTo(other) < 0;
  bool operator <=(SemVer other) => compareTo(other) <= 0;
  bool operator >(SemVer other) => compareTo(other) > 0;
  bool operator >=(SemVer other) => compareTo(other) >= 0;
}
