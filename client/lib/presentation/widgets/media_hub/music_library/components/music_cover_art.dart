import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:on_audio_query/on_audio_query.dart';
import '../../../../../core/music_playback/direct_youtube_stream_resolver.dart';
import '../../../../../core/music_playback/playback_controller.dart';
import '../../../../../core/services/local_audio_metadata_service.dart';
import '../../../../../theme/app_skin_manager.dart';
import '../music_formatters.dart';

/// Unified audiophile cover art widget that seamlessly supports:
/// 1. Remote HTTP/HTTPS image URLs
/// 2. Local device image files (`.jpg`, `.png`, etc.)
/// 3. Local audio files (`.mp3`, `.m4a`, etc.) with embedded ID3 APIC extraction
/// 4. Android device audio (`phone_<id>`) via [QueryArtworkWidget]
/// 5. `file://` URIs and `data:image/...;base64,...` data URIs
/// 6. Audiophile gradient fallback matched to the active skin
class MusicCoverArt extends StatelessWidget {
  final String? url;
  final String? trackId;
  final String? filePath;
  final double size;
  final double borderRadius;
  final BoxFit fit;
  final Widget? fallback;
  final bool showShadow;
  final int? decodeSize;

  const MusicCoverArt({
    super.key,
    required this.url,
    this.trackId,
    this.filePath,
    this.size = 48,
    this.borderRadius = 8,
    this.fit = BoxFit.cover,
    this.fallback,
    this.showShadow = true,
    this.decodeSize,
  });

  static const int _maxExtractedCoverEntries = 120;
  static final LinkedHashMap<String, Uint8List?> _extractedCoverCache =
      LinkedHashMap<String, Uint8List?>();

  static void _cacheExtractedCover(String key, Uint8List? bytes) {
    _extractedCoverCache.remove(key);
    while (_extractedCoverCache.length >= _maxExtractedCoverEntries) {
      _extractedCoverCache.remove(_extractedCoverCache.keys.first);
    }
    _extractedCoverCache[key] = bytes;
  }

  static Uint8List? _touchExtractedCover(String key) {
    final val = _extractedCoverCache.remove(key);
    _extractedCoverCache[key] = val;
    return val;
  }

  static bool _isAudioExtension(String path) {
    final lower = path.toLowerCase();
    return lower.endsWith('.mp3') ||
        lower.endsWith('.m4a') ||
        lower.endsWith('.flac') ||
        lower.endsWith('.wav') ||
        lower.endsWith('.ogg') ||
        lower.endsWith('.opus') ||
        lower.endsWith('.aac') ||
        lower.endsWith('.wma');
  }

  @override
  Widget build(BuildContext context) {
    final skin = context.skin;
    final rawUrl = (url ?? '').trim();
    final effectiveTrackId = (trackId ?? '').trim();
    final effectiveFilePath = (filePath ?? '').trim();
    final dpr = MediaQuery.maybeDevicePixelRatioOf(context) ?? 2.0;
    final dataSaver = PlaybackController.instance.dataSaver;
    final maxDecode = dataSaver ? 360 : (size > 120 ? 720 : 256);
    final targetDecodePx = (decodeSize ?? (size * dpr).round()).clamp(16, maxDecode);

    final imageWidget = _buildImage(
      rawUrl,
      effectiveTrackId,
      effectiveFilePath,
      skin,
      targetDecodePx,
    );

    final useShadow = showShadow && size > 64;
    if (!useShadow && borderRadius <= 0) {
      return SizedBox(width: size, height: size, child: imageWidget);
    }

    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(borderRadius),
        boxShadow: useShadow
            ? [
                BoxShadow(
                  color: Colors.black.withValues(alpha: skin.isOled ? 0.6 : 0.25),
                  blurRadius: size > 80 ? 16 : 6,
                  offset: Offset(0, size > 80 ? 6 : 2),
                ),
              ]
            : null,
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(borderRadius),
        child: imageWidget,
      ),
    );
  }

  Widget _buildImage(
    String pathOrUrl,
    String trackId,
    String filePath,
    AppSkin skin,
    int decodePx,
  ) {
    // 1. Android MediaStore Audio Artwork (for phone songs)
    if (!kIsWeb && Platform.isAndroid) {
      String? phoneIdStr;
      if (trackId.startsWith('phone_')) {
        phoneIdStr = trackId.substring(6);
      } else if (pathOrUrl.startsWith('phone_')) {
        phoneIdStr = pathOrUrl.substring(6);
      }
      if (phoneIdStr != null) {
        final songId = int.tryParse(phoneIdStr);
        if (songId != null) {
          return QueryArtworkWidget(
            key: ValueKey('phone_art_$songId'),
            id: songId,
            type: ArtworkType.AUDIO,
            artworkWidth: size,
            artworkHeight: size,
            artworkQuality: FilterQuality.medium,
            size: decodePx < 64 ? 64 : decodePx,
            artworkBorder: BorderRadius.circular(borderRadius),
            artworkFit: fit,
            nullArtworkWidget: _buildFallback(skin),
            errorBuilder: (_, __, ___) => _buildFallback(skin),
          );
        }
      }
    }

    // 2. Data URI (Base64)
    if (pathOrUrl.startsWith('data:image')) {
      try {
        final commaIdx = pathOrUrl.indexOf(',');
        if (commaIdx != -1) {
          final b64 = pathOrUrl.substring(commaIdx + 1);
          final bytes = base64Decode(b64);
          return Image.memory(
            bytes,
            key: ValueKey('b64_${trackId}_${bytes.length}'),
            width: size,
            height: size,
            cacheWidth: decodePx,
            fit: fit,
            filterQuality: FilterQuality.medium,
            gaplessPlayback: false,
            errorBuilder: (_, __, ___) => _buildFallback(skin),
          );
        }
      } catch (_) {
        return _buildFallback(skin);
      }
    }

    // 3. HTTP / HTTPS Network URL (with hqdefault.jpg fallback for YouTube IDs)
    final isYtId = DirectYouTubeStreamResolver.isYouTubeVideoId(trackId);
    final ytFallbackUrl =
        isYtId ? 'https://i.ytimg.com/vi/$trackId/hqdefault.jpg' : '';
    if (pathOrUrl.startsWith('http://') || pathOrUrl.startsWith('https://')) {
      final sanitized = sanitizeMusicThumbnailUrl(pathOrUrl, maxSize: decodePx);
      final canFallbackYt = isYtId &&
          !sanitized.toLowerCase().contains('/hqdefault.') &&
          !sanitized.toLowerCase().contains('/default.');
      final img = Image.network(
        sanitized,
        key: ValueKey('cov_${trackId}_$sanitized'),
        width: size,
        height: size,
        cacheWidth: decodePx,
        fit: fit,
        filterQuality: FilterQuality.medium,
        gaplessPlayback: false,
        errorBuilder: (_, __, ___) {
          if (canFallbackYt) {
            return ClipRect(
              child: Transform.scale(
                scale: 1.34,
                child: Image.network(
                  ytFallbackUrl,
                  key: ValueKey('cov_ytfb_$trackId'),
                  width: size,
                  height: size,
                  cacheWidth: decodePx,
                  fit: fit,
                  filterQuality: FilterQuality.medium,
                  gaplessPlayback: false,
                  errorBuilder: (_, __, ___) => _buildFallback(skin),
                ),
              ),
            );
          }
          return _buildFallback(skin);
        },
      );
      if (isLetterboxedYouTubeThumb(sanitized)) {
        return ClipRect(child: Transform.scale(scale: 1.34, child: img));
      }
      return img;
    }

    // 4. Local File System handling (Image file vs Embedded Audio metadata)
    if (!kIsWeb) {
      String candidatePath = pathOrUrl;
      if (candidatePath.startsWith('file://')) {
        try {
          candidatePath = Uri.parse(candidatePath).toFilePath();
        } catch (_) {}
      }
      if (candidatePath.isEmpty && filePath.isNotEmpty) {
        candidatePath = filePath.startsWith('file://')
            ? Uri.parse(filePath).toFilePath()
            : filePath;
      }

      if (candidatePath.isNotEmpty) {
        // 4a. If candidatePath is an audio file, extract embedded cover art
        if (_isAudioExtension(candidatePath)) {
          if (_extractedCoverCache.containsKey(candidatePath)) {
            final cachedBytes = _touchExtractedCover(candidatePath);
            if (cachedBytes != null && cachedBytes.isNotEmpty) {
              return Image.memory(
                cachedBytes,
                key: ValueKey('emb_${trackId}_$candidatePath'),
                width: size,
                height: size,
                cacheWidth: decodePx,
                fit: fit,
                filterQuality: FilterQuality.medium,
                gaplessPlayback: false,
                errorBuilder: (_, __, ___) => _buildFallback(skin),
              );
            }
            return _buildFallback(skin);
          }

          return FutureBuilder<Uint8List?>(
            key: ValueKey('embf_${trackId}_$candidatePath'),
            future: _loadEmbeddedCover(candidatePath),
            builder: (context, snapshot) {
              if (snapshot.connectionState == ConnectionState.done &&
                  snapshot.data != null &&
                  snapshot.data!.isNotEmpty) {
                return Image.memory(
                  snapshot.data!,
                  key: ValueKey('embi_${trackId}_$candidatePath'),
                  width: size,
                  height: size,
                  cacheWidth: decodePx,
                  fit: fit,
                  filterQuality: FilterQuality.medium,
                  gaplessPlayback: false,
                  errorBuilder: (_, __, ___) => _buildFallback(skin),
                );
              }
              return _buildFallback(skin);
            },
          );
        }

        // 4b. If candidatePath is an image file on disk (decoded asynchronously;
        // missing/unreadable files fall through cleanly to errorBuilder without
        // blocking the UI thread on existsSync()).
        try {
          final file = File(candidatePath);
          return Image.file(
            file,
            key: ValueKey('file_${trackId}_$candidatePath'),
            width: size,
            height: size,
            cacheWidth: decodePx,
            fit: fit,
            filterQuality: FilterQuality.medium,
            gaplessPlayback: false,
            errorBuilder: (_, __, ___) => _buildFallback(skin),
          );
        } catch (_) {}
      }
    }

    if (ytFallbackUrl.isNotEmpty) {
      return ClipRect(
        child: Transform.scale(
          scale: 1.34,
          child: Image.network(
            ytFallbackUrl,
            key: ValueKey('cov_ytempty_$trackId'),
            width: size,
            height: size,
            cacheWidth: decodePx,
            fit: fit,
            filterQuality: FilterQuality.medium,
            gaplessPlayback: false,
            errorBuilder: (_, __, ___) => _buildFallback(skin),
          ),
        ),
      );
    }

    return _buildFallback(skin);
  }

  Future<Uint8List?> _loadEmbeddedCover(String audioPath) async {
    try {
      final file = File(audioPath);
      if (!await file.exists()) {
        _cacheExtractedCover(audioPath, null);
        return null;
      }
      final meta = await LocalAudioMetadataService.instance.readMetadata(file);
      final bytes = meta.coverBytes;
      _cacheExtractedCover(audioPath, bytes);
      return bytes;
    } catch (_) {
      _cacheExtractedCover(audioPath, null);
      return null;
    }
  }

  Widget _buildFallback(AppSkin skin) {
    if (fallback != null) return fallback!;

    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            skin.bg2,
            skin.bg1,
          ],
        ),
      ),
      child: Center(
        child: Icon(
          Icons.music_note_rounded,
          color: skin.blue.withValues(alpha: 0.85),
          size: (size * 0.45).clamp(16.0, 48.0),
        ),
      ),
    );
  }
}
