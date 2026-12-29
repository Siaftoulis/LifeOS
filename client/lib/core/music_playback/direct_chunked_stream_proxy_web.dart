import 'direct_youtube_stream_resolver.dart';

/// Web stub (browsers handle streaming directly without loopback proxy).
class DirectChunkedStreamProxy {
  DirectChunkedStreamProxy._();
  static final DirectChunkedStreamProxy instance = DirectChunkedStreamProxy._();

  Future<String?> register(
    DirectAudioStream stream, {
    String? videoId,
    Future<DirectAudioStream?> Function()? onRefresh,
  }) async =>
      null;

  Future<String?> registerDashMpd(
    DirectAudioStream stream, {
    String? videoId,
  }) async =>
      null;

  Future<String?> registerVideoDashMpdXml({
    required String xml,
    required DateTime expiresAt,
  }) async =>
      null;
}
