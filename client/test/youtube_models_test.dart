import 'package:flutter_test/flutter_test.dart';
import 'package:lifeos_client/core/repositories/models/youtube_models.dart';

void main() {
  group('Unified Google Account & YouTube models', () {
    test('parses YoutubeVideo feed fields cleanly', () {
      final v = YoutubeVideo.fromJson({
        'id': 'dQw4w9WgXcQ',
        'title': 'Sample Video',
        'uploader': 'Channel Name',
        'channel_id': 'UCabc123',
        'thumbnail': 'https://i.ytimg.com/vi/dQw4w9WgXcQ/hqdefault.jpg',
        'duration': 754,
        'views': '1.2M views',
        'published': '2 days ago',
        'live': false,
      });
      expect(v.id, 'dQw4w9WgXcQ');
      expect(v.channelId, 'UCabc123');
      expect(v.views, '1.2M views');
      expect(v.published, '2 days ago');
      expect(v.duration, 754);
    });

    test('parses YoutubeChannel and YoutubeAccountStatus cleanly', () {
      final ch = YoutubeChannel.fromJson({
        'channel_id': 'UCxyz',
        'title': 'Greek Tech',
        'thumbnail': 'https://yt3.ggpht.com/avatar',
        'subscribers': '50K subscribers',
      });
      expect(ch.channelId, 'UCxyz');
      expect(ch.title, 'Greek Tech');

      final st = YoutubeAccountStatus.fromJson({
        'connected': true,
        'auth_valid': true,
        'account_label': 'Panos (@panos)',
      });
      expect(st.connected, isTrue);
      expect(st.authValid, isTrue);
      expect(st.accountLabel, 'Panos (@panos)');

      final meta = YoutubeStreamMeta.fromJson({
        'id': 'dQw4w9WgXcQ',
        'live': false,
        'mp4': 'https://rr1.googlevideo.com/videoplayback',
        'stream_url': '/api/v1/youtube/stream?id=dQw4w9WgXcQ&exp=1999999999&sig=abc',
      });
      expect(meta.streamUrl, contains('/api/v1/youtube/stream?id=dQw4w9WgXcQ'));
      expect(meta.error, isEmpty);

      final errMeta = YoutubeStreamMeta.fromJson({
        'id': 'dQw4w9WgXcQ',
        'live': false,
        'error': 'Stream resolution failed: unavailable',
      });
      expect(errMeta.error, 'Stream resolution failed: unavailable');
    });
  });
}
