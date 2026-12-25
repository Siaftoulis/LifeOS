
/// Sanitizes music thumbnail URLs and scales them appropriately for [maxSize].
///
/// When [maxSize] is 0 (default), selects studio high definition (1000–1200px).
/// For smaller list icons or Data Saver mode, pass the target decode pixel size
/// to cut image bandwidth dramatically.
String sanitizeMusicThumbnailUrl(String url, {int maxSize = 0}) {
  var trimmed = url.trim();
  if (trimmed.isEmpty) return '';
  if (trimmed.startsWith('http://')) {
    trimmed = trimmed.replaceFirst('http://', 'https://');
  }

  final int itunesSize;
  final int ytmSize;
  final int deezerSize;
  if (maxSize > 0 && maxSize <= 180) {
    itunesSize = 300;
    ytmSize = 240;
    deezerSize = 250;
  } else if (maxSize > 0 && maxSize <= 420) {
    itunesSize = 600;
    ytmSize = 544;
    deezerSize = 500;
  } else {
    itunesSize = 1200;
    ytmSize = 1200;
    deezerSize = 1000;
  }

  // 1. iTunes artwork scaling
  if (trimmed.contains('mzstatic.com')) {
    trimmed = trimmed.replaceAll(
        RegExp(r'\d+x\d+bb\.jpg'), '${itunesSize}x${itunesSize}bb.jpg');
    trimmed = trimmed.replaceAll(
        RegExp(r'\d+x\d+bb\.png'), '${itunesSize}x${itunesSize}bb.png');
  }

  // 2. YouTube Music artwork scaling
  if (trimmed.contains('googleusercontent.com')) {
    trimmed = trimmed.replaceAll(
        RegExp(r'=w\d+-h\d+[^?]*'), '=w$ytmSize-h$ytmSize-l90-rj');
    trimmed =
        trimmed.replaceAll(RegExp(r'=s\d+[^?]*'), '=s$ytmSize-rj');
  }

  // 3. Deezer cover art scaling
  if (trimmed.contains('dzcdn.net')) {
    trimmed = trimmed.replaceAllMapped(
      RegExp(r'/\d+x\d+((?:-\d+)*\.jpg)'),
      (m) => '/${deezerSize}x$deezerSize${m[1]}',
    );
  }

  return trimmed;
}

/// True for 4:3 YouTube video thumbnails (`hqdefault` / `sddefault` / `default`)
/// that bake horizontal black letterbox bars around 16:9 content.
bool isLetterboxedYouTubeThumb(String url) {
  final lower = url.toLowerCase();
  if (!lower.contains('ytimg.com')) return false;
  return lower.contains('/hqdefault.') ||
      lower.contains('/sddefault.') ||
      lower.contains('/default.');
}

/// Formats duration in seconds into `m:ss` or `h:mm:ss`.
///
/// If [allowEmpty] is true and [seconds] <= 0, returns an empty string.
String formatTrackDuration(double seconds, {bool allowEmpty = false}) {
  if (seconds <= 0) {
    return allowEmpty ? '' : '0:00';
  }
  final s = seconds.round();
  final m = s ~/ 60;
  final remS = s % 60;
  if (m >= 60) {
    final h = m ~/ 60;
    final remM = m % 60;
    return '$h:${remM.toString().padLeft(2, '0')}:${remS.toString().padLeft(2, '0')}';
  }
  return '$m:${remS.toString().padLeft(2, '0')}';
}

/// Formats a [Duration] object into `m:ss` or `h:mm:ss`.
///
/// Negative durations return `'00:00'`.
String formatDurationSpan(Duration d) {
  if (d.isNegative) return '00:00';
  final minutes = d.inMinutes.remainder(60).toString().padLeft(2, '0');
  final seconds = d.inSeconds.remainder(60).toString().padLeft(2, '0');
  if (d.inHours > 0) {
    return '${d.inHours}:$minutes:$seconds';
  }
  return '$minutes:$seconds';
}
