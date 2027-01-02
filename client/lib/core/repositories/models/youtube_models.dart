class YoutubeVideo {
  const YoutubeVideo({
    required this.id,
    required this.title,
    this.size = '',
    this.uploader = '',
    this.channelId = '',
    this.channelAvatar = '',
    this.thumbnail = '',
    this.duration = 0,
    this.views = '',
    this.published = '',
    this.live = false,
    this.isShort = false,
    this.isMix = false,
    this.isMembersOnly = false,
    this.isPaid = false,
    this.isPremium = false,
    this.isUpcoming = false,
    this.isWatched = false,
  });

  factory YoutubeVideo.fromJson(Map<String, dynamic> json) => YoutubeVideo(
        id: json['id']?.toString() ?? '',
        title: json['title']?.toString() ?? 'Untitled Video',
        size: json['size']?.toString() ?? '',
        uploader: json['uploader']?.toString() ?? '',
        channelId: json['channel_id']?.toString() ?? '',
        channelAvatar: json['channel_avatar']?.toString() ?? '',
        thumbnail: json['thumbnail']?.toString() ?? '',
        duration: (json['duration'] as num?)?.toInt() ?? 0,
        views: json['views']?.toString() ?? '',
        published: json['published']?.toString() ?? '',
        live: json['live'] == true,
        isShort: json['is_short'] == true,
        isMix: json['is_mix'] == true,
        isMembersOnly: json['is_members_only'] == true,
        isPaid: json['is_paid'] == true,
        isPremium: json['is_premium'] == true,
        isUpcoming: json['is_upcoming'] == true,
        isWatched: json['is_watched'] == true,
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'title': title,
        'size': size,
        'uploader': uploader,
        'channel_id': channelId,
        'channel_avatar': channelAvatar,
        'thumbnail': thumbnail,
        'duration': duration,
        'views': views,
        'published': published,
        'live': live,
        'is_short': isShort,
        'is_mix': isMix,
        'is_members_only': isMembersOnly,
        'is_paid': isPaid,
        'is_premium': isPremium,
        'is_upcoming': isUpcoming,
        'is_watched': isWatched,
      };

  final String id;
  final String title;
  final String size;
  final String uploader;
  final String channelId;
  final String channelAvatar;
  final String thumbnail;
  final int duration;
  final String views;
  final String published;
  final bool live;
  final bool isShort;
  final bool isMix;
  final bool isMembersOnly;
  final bool isPaid;
  final bool isPremium;
  final bool isUpcoming;
  final bool isWatched;
}

class DeArrowData {
  const DeArrowData({
    required this.id,
    this.title = '',
    this.thumbnail = '',
    this.unavailable = false,
  });

  factory DeArrowData.fromJson(Map<String, dynamic> json) => DeArrowData(
        id: json['id']?.toString() ?? '',
        title: json['title']?.toString() ?? '',
        thumbnail: json['thumbnail']?.toString() ?? '',
        unavailable: json['unavailable'] == true,
      );

  final String id;
  final String title;
  final String thumbnail;
  final bool unavailable;
}

class YoutubeFeedChip {
  const YoutubeFeedChip({
    required this.label,
    this.token = '',
  });

  factory YoutubeFeedChip.fromJson(Map<String, dynamic> json) => YoutubeFeedChip(
        label: json['label']?.toString() ?? '',
        token: json['token']?.toString() ?? '',
      );

  final String label;
  final String token;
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
    this.shorts = const [],
    this.authenticated = false,
    this.authRequired = false,
    this.fallback = false,
    this.error,
    this.continuation = '',
    this.chips = const [],
  });

  final List<YoutubeVideo> items;
  final List<YoutubeVideo> shorts;
  final bool authenticated;
  final bool authRequired;
  final bool fallback;
  final String? error;
  final String continuation;
  final List<YoutubeFeedChip> chips;
}

class YoutubeStreamQuality {
  const YoutubeStreamQuality({
    required this.label,
    this.height = 0,
    this.itag = 0,
    this.mimeType = '',
    this.url = '',
    this.streamUrl = '',
    this.isHls = false,
    this.audioOnly = false,
  });

  factory YoutubeStreamQuality.fromJson(Map<String, dynamic> json) =>
      YoutubeStreamQuality(
        label: json['label']?.toString() ?? '',
        height: (json['height'] as num?)?.toInt() ?? 0,
        itag: (json['itag'] as num?)?.toInt() ?? 0,
        mimeType: json['mime_type']?.toString() ?? '',
        url: json['url']?.toString() ?? '',
        streamUrl: json['stream_url']?.toString() ?? '',
        isHls: json['is_hls'] == true,
        audioOnly: json['audio_only'] == true,
      );

  final String label;
  final int height;
  final int itag;
  final String mimeType;
  final String url;
  final String streamUrl;
  final bool isHls;
  final bool audioOnly;
}

class YoutubeCaptionTrack {
  const YoutubeCaptionTrack({
    required this.langCode,
    required this.name,
    required this.baseUrl,
    this.auto = false,
  });

  factory YoutubeCaptionTrack.fromJson(Map<String, dynamic> json) =>
      YoutubeCaptionTrack(
        langCode: json['lang_code']?.toString() ?? '',
        name: json['name']?.toString() ?? '',
        baseUrl: json['base_url']?.toString() ?? '',
        auto: json['auto'] == true,
      );

  final String langCode;
  final String name;
  final String baseUrl;
  final bool auto;

  String get displayLabel => auto ? '$name (auto)' : name;
}

class YoutubeCaptionCue {
  const YoutubeCaptionCue({
    required this.startMs,
    required this.endMs,
    required this.text,
  });

  factory YoutubeCaptionCue.fromJson(Map<String, dynamic> json) =>
      YoutubeCaptionCue(
        startMs: (json['start_ms'] as num?)?.toInt() ?? 0,
        endMs: (json['end_ms'] as num?)?.toInt() ?? 0,
        text: json['text']?.toString() ?? '',
      );

  final int startMs;
  final int endMs;
  final String text;
}

class YoutubeStreamMeta {
  const YoutubeStreamMeta({
    required this.id,
    required this.live,
    this.title = '',
    this.hls = '',
    this.mp4 = '',
    this.streamUrl = '',
    this.audioUrl = '',
    this.qualities = const [],
    this.captions = const [],
    this.error = '',
  });

  factory YoutubeStreamMeta.fromJson(Map<String, dynamic> json) => YoutubeStreamMeta(
        id: json['id']?.toString() ?? '',
        title: json['title']?.toString() ?? '',
        live: json['live'] == true,
        hls: json['hls']?.toString() ?? '',
        mp4: json['mp4']?.toString() ?? '',
        streamUrl: json['stream_url']?.toString() ?? '',
        audioUrl: json['audio_url']?.toString() ?? '',
        qualities: json['qualities'] is List
            ? (json['qualities'] as List)
                .whereType<Map>()
                .map((m) => YoutubeStreamQuality.fromJson(Map<String, dynamic>.from(m)))
                .toList()
            : const [],
        captions: json['captions'] is List
            ? (json['captions'] as List)
                .whereType<Map>()
                .map((m) => YoutubeCaptionTrack.fromJson(Map<String, dynamic>.from(m)))
                .toList()
            : const [],
        error: json['error']?.toString() ?? '',
      );

  final String id;
  final String title;
  final bool live;
  final String hls;
  final String mp4;
  final String streamUrl;
  final String audioUrl;
  final List<YoutubeStreamQuality> qualities;
  final List<YoutubeCaptionTrack> captions;
  final String error;
}

class YoutubeChapter {
  const YoutubeChapter({
    required this.title,
    required this.startSec,
    this.thumbnail = '',
  });

  factory YoutubeChapter.fromJson(Map<String, dynamic> json) => YoutubeChapter(
        title: json['title']?.toString() ?? '',
        startSec: (json['start_sec'] as num?)?.toInt() ?? 0,
        thumbnail: json['thumbnail']?.toString() ?? '',
      );

  final String title;
  final int startSec;
  final String thumbnail;

  Duration get start => Duration(seconds: startSec);
}

class YoutubeWatchDetails {
  const YoutubeWatchDetails({
    required this.id,
    this.title = '',
    this.description = '',
    this.views = '',
    this.shortViews = '',
    this.published = '',
    this.likeCount = '',
    this.likeStatus = '',
    this.channelId = '',
    this.channelName = '',
    this.channelAvatar = '',
    this.channelSubscribers = '',
    this.isSubscribed = false,
    this.chapters = const [],
    this.related = const [],
    this.commentCount = '',
    this.commentsToken = '',
  });

  factory YoutubeWatchDetails.fromJson(Map<String, dynamic> json) =>
      YoutubeWatchDetails(
        id: json['id']?.toString() ?? '',
        title: json['title']?.toString() ?? '',
        description: json['description']?.toString() ?? '',
        views: json['views']?.toString() ?? '',
        shortViews: json['short_views']?.toString() ?? '',
        published: json['published']?.toString() ?? '',
        likeCount: json['like_count']?.toString() ?? '',
        likeStatus: json['like_status']?.toString() ?? '',
        channelId: json['channel_id']?.toString() ?? '',
        channelName: json['channel_name']?.toString() ?? '',
        channelAvatar: json['channel_avatar']?.toString() ?? '',
        channelSubscribers: json['channel_subscribers']?.toString() ?? '',
        isSubscribed: json['is_subscribed'] == true,
        chapters: json['chapters'] is List
            ? (json['chapters'] as List)
                .whereType<Map>()
                .map((m) => YoutubeChapter.fromJson(Map<String, dynamic>.from(m)))
                .toList()
            : const [],
        related: json['related'] is List
            ? (json['related'] as List)
                .whereType<Map>()
                .map((m) => YoutubeVideo.fromJson(Map<String, dynamic>.from(m)))
                .toList()
            : const [],
        commentCount: json['comment_count']?.toString() ?? '',
        commentsToken: json['comments_token']?.toString() ?? '',
      );

  final String id;
  final String title;
  final String description;
  final String views;
  final String shortViews;
  final String published;
  final String likeCount;
  final String likeStatus;
  final String channelId;
  final String channelName;
  final String channelAvatar;
  final String channelSubscribers;
  final bool isSubscribed;
  final List<YoutubeChapter> chapters;
  final List<YoutubeVideo> related;
  final String commentCount;
  final String commentsToken;
}

class YoutubeComment {
  const YoutubeComment({
    required this.id,
    required this.author,
    required this.text,
    this.authorAvatar = '',
    this.authorChannelId = '',
    this.published = '',
    this.likes = '',
    this.replyCount = '',
    this.isPinned = false,
    this.isHearted = false,
    this.isOwner = false,
  });

  factory YoutubeComment.fromJson(Map<String, dynamic> json) => YoutubeComment(
        id: json['id']?.toString() ?? '',
        author: json['author']?.toString() ?? '',
        authorAvatar: json['author_avatar']?.toString() ?? '',
        authorChannelId: json['author_channel_id']?.toString() ?? '',
        text: json['text']?.toString() ?? '',
        published: json['published']?.toString() ?? '',
        likes: json['likes']?.toString() ?? '',
        replyCount: json['reply_count']?.toString() ?? '',
        isPinned: json['is_pinned'] == true,
        isHearted: json['is_hearted'] == true,
        isOwner: json['is_owner'] == true,
      );

  final String id;
  final String author;
  final String authorAvatar;
  final String authorChannelId;
  final String text;
  final String published;
  final String likes;
  final String replyCount;
  final bool isPinned;
  final bool isHearted;
  final bool isOwner;
}

class YoutubeCommentsPage {
  const YoutubeCommentsPage({
    this.comments = const [],
    this.continuation = '',
  });

  final List<YoutubeComment> comments;
  final String continuation;
}

class YoutubeChannelPageData {
  const YoutubeChannelPageData({
    required this.channelId,
    this.title = '',
    this.handle = '',
    this.avatar = '',
    this.banner = '',
    this.subscribers = '',
    this.videoCount = '',
    this.description = '',
    this.isSubscribed = false,
    this.tab = 'videos',
    this.items = const [],
    this.continuation = '',
  });

  factory YoutubeChannelPageData.fromJson(Map<String, dynamic> json) =>
      YoutubeChannelPageData(
        channelId: json['channel_id']?.toString() ?? '',
        title: json['title']?.toString() ?? '',
        handle: json['handle']?.toString() ?? '',
        avatar: json['avatar']?.toString() ?? '',
        banner: json['banner']?.toString() ?? '',
        subscribers: json['subscribers']?.toString() ?? '',
        videoCount: json['video_count']?.toString() ?? '',
        description: json['description']?.toString() ?? '',
        isSubscribed: json['is_subscribed'] == true,
        tab: json['tab']?.toString() ?? 'videos',
        items: json['items'] is List
            ? (json['items'] as List)
                .whereType<Map>()
                .map((m) => YoutubeVideo.fromJson(Map<String, dynamic>.from(m)))
                .toList()
            : const [],
        continuation: json['continuation']?.toString() ?? '',
      );

  final String channelId;
  final String title;
  final String handle;
  final String avatar;
  final String banner;
  final String subscribers;
  final String videoCount;
  final String description;
  final bool isSubscribed;
  final String tab;
  final List<YoutubeVideo> items;
  final String continuation;
}

class SponsorBlockSegment {
  const SponsorBlockSegment({
    required this.uuid,
    required this.category,
    required this.start,
    required this.end,
    this.actionType = 'skip',
  });

  factory SponsorBlockSegment.fromJson(Map<String, dynamic> json) =>
      SponsorBlockSegment(
        uuid: json['uuid']?.toString() ?? '',
        category: json['category']?.toString() ?? 'sponsor',
        actionType: json['action_type']?.toString() ?? 'skip',
        start: (json['start'] as num?)?.toDouble() ?? 0.0,
        end: (json['end'] as num?)?.toDouble() ?? 0.0,
      );

  final String uuid;
  final String category;
  final String actionType;
  final double start;
  final double end;

  String get displayName {
    switch (category) {
      case 'sponsor':
        return 'Sponsor';
      case 'selfpromo':
        return 'Self-Promotion';
      case 'interaction':
        return 'Interaction Reminder';
      case 'intro':
        return 'Intermission / Intro';
      case 'outro':
        return 'Endcards / Credits';
      case 'preview':
        return 'Preview / Recap';
      case 'music_offtopic':
        return 'Non-Music Section';
      case 'filler':
        return 'Filler Tangent';
      default:
        return 'Segment';
    }
  }
}

class ReturnYouTubeDislikeData {
  const ReturnYouTubeDislikeData({
    required this.id,
    this.likes = 0,
    this.dislikes = 0,
    this.rating = 0.0,
    this.viewCount = 0,
    this.unavailable = false,
  });

  factory ReturnYouTubeDislikeData.fromJson(Map<String, dynamic> json) =>
      ReturnYouTubeDislikeData(
        id: json['id']?.toString() ?? '',
        likes: (json['likes'] as num?)?.toInt() ?? 0,
        dislikes: (json['dislikes'] as num?)?.toInt() ?? 0,
        rating: (json['rating'] as num?)?.toDouble() ?? 0.0,
        viewCount: (json['view_count'] as num?)?.toInt() ?? 0,
        unavailable: json['unavailable'] == true,
      );

  final String id;
  final int likes;
  final int dislikes;
  final double rating;
  final int viewCount;
  final bool unavailable;

  static String formatCompactCount(int value) {
    if (value < 0) return '0';
    if (value >= 1000000000) {
      return '${(value / 1000000000).toStringAsFixed(1)}B';
    }
    if (value >= 1000000) {
      final m = value / 1000000;
      return m >= 10 ? '${m.toStringAsFixed(0)}M' : '${m.toStringAsFixed(1)}M';
    }
    if (value >= 1000) {
      final k = value / 1000;
      return k >= 10 ? '${k.toStringAsFixed(0)}K' : '${k.toStringAsFixed(1)}K';
    }
    return value.toString();
  }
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
