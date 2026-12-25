class YoutubeVideo {
  const YoutubeVideo({
    required this.id,
    required this.title,
    this.size = '',
    this.uploader = '',
    this.channelId = '',
    this.thumbnail = '',
    this.duration = 0,
    this.views = '',
    this.published = '',
    this.live = false,
  });

  factory YoutubeVideo.fromJson(Map<String, dynamic> json) => YoutubeVideo(
        id: json['id']?.toString() ?? '',
        title: json['title']?.toString() ?? 'Untitled Video',
        size: json['size']?.toString() ?? '',
        uploader: json['uploader']?.toString() ?? '',
        channelId: json['channel_id']?.toString() ?? '',
        thumbnail: json['thumbnail']?.toString() ?? '',
        duration: (json['duration'] as num?)?.toInt() ?? 0,
        views: json['views']?.toString() ?? '',
        published: json['published']?.toString() ?? '',
        live: json['live'] == true,
      );

  final String id;
  final String title;
  final String size;
  final String uploader;
  final String channelId;
  final String thumbnail;
  final int duration;
  final String views;
  final String published;
  final bool live;
}

class YoutubeChannel {
  const YoutubeChannel({
    required this.channelId,
    required this.title,
    this.thumbnail = '',
    this.subscribers = '',
  });

  factory YoutubeChannel.fromJson(Map<String, dynamic> json) => YoutubeChannel(
        channelId: json['channel_id']?.toString() ?? '',
        title: json['title']?.toString() ?? '',
        thumbnail: json['thumbnail']?.toString() ?? '',
        subscribers: json['subscribers']?.toString() ?? '',
      );

  final String channelId;
  final String title;
  final String thumbnail;
  final String subscribers;
}

class YoutubeAccountStatus {
  const YoutubeAccountStatus({
    this.connected = false,
    this.authValid = false,
    this.accountLabel = '',
  });

  factory YoutubeAccountStatus.fromJson(Map<String, dynamic> json) =>
      YoutubeAccountStatus(
        connected: json['connected'] == true,
        authValid: json['auth_valid'] == true,
        accountLabel: json['account_label']?.toString() ?? '',
      );

  final bool connected;
  final bool authValid;
  final String accountLabel;
}

class YoutubeFeedResult {
  const YoutubeFeedResult({
    this.items = const [],
    this.authenticated = false,
    this.authRequired = false,
    this.error,
  });

  final List<YoutubeVideo> items;
  final bool authenticated;
  final bool authRequired;
  final String? error;
}

class YoutubeStreamMeta {
  const YoutubeStreamMeta({
    required this.id,
    required this.live,
    this.title = '',
    this.hls = '',
    this.mp4 = '',
    this.streamUrl = '',
    this.error = '',
  });

  factory YoutubeStreamMeta.fromJson(Map<String, dynamic> json) => YoutubeStreamMeta(
        id: json['id']?.toString() ?? '',
        title: json['title']?.toString() ?? '',
        live: json['live'] == true,
        hls: json['hls']?.toString() ?? '',
        mp4: json['mp4']?.toString() ?? '',
        streamUrl: json['stream_url']?.toString() ?? '',
        error: json['error']?.toString() ?? '',
      );

  final String id;
  final String title;
  final bool live;
  final String hls;
  final String mp4;
  final String streamUrl;
  final String error;
}

class YoutubeSession {
  const YoutubeSession({
    required this.active,
    this.startedAt = 0,
    this.elapsedMinutes = 0,
    this.estCost = 0,
  });

  factory YoutubeSession.fromJson(Map<String, dynamic> json) => YoutubeSession(
        active: json['active'] == true,
        startedAt: (json['started_at'] as num?)?.toInt() ?? 0,
        elapsedMinutes: (json['elapsed_minutes'] as num?)?.toInt() ?? 0,
        estCost: (json['est_cost'] as num?)?.toInt() ?? 0,
      );

  final bool active;
  final int startedAt;
  final int elapsedMinutes;
  final int estCost;

  DateTime? get started => startedAt > 0
      ? DateTime.fromMillisecondsSinceEpoch(startedAt * 1000)
      : null;
}

class SessionEnded {
  const SessionEnded({
    required this.status,
    this.elapsedMinutes = 0,
    this.pointsDeducted = 0,
    this.newBalance = 0,
  });

  factory SessionEnded.fromJson(Map<String, dynamic> json) => SessionEnded(
        status: json['status']?.toString() ?? '',
        elapsedMinutes: (json['elapsed_minutes'] as num?)?.toInt() ?? 0,
        pointsDeducted: (json['points_deducted'] as num?)?.toInt() ?? 0,
        newBalance: (json['new_balance'] as num?)?.toInt() ?? 0,
      );

  final String status;
  final int elapsedMinutes;
  final int pointsDeducted;
  final int newBalance;
}
