import 'package:flutter/material.dart';
import '../media_hub/music_library/components/poweramp_motion.dart';
import '../media_hub/music_library/components/ytm_sync_sheet.dart';

/// Unified LifeOS Google Account screen shared by both **YouTube** and
/// **YouTube Music**.
///
/// Opens from LifeOS Settings, Music Settings, or the YouTube tab and stores
/// session cookies encrypted strictly on the host daemon (`AES-256-GCM`).
class GoogleAccountSheet {
  const GoogleAccountSheet._();

  static Future<void> show(BuildContext context) {
    return Navigator.of(context).push<void>(
      MusicMotionRoutes.slideFromRightRoute(
        const Material(
          color: Colors.transparent,
          child: YtmSyncSheet(),
        ),
      ),
    );
  }
}
