import 'package:flutter/foundation.dart';
import 'package:superwallkit_flutter/superwallkit_flutter.dart';

bool ready = false;

void configureSuperwall() {
  if (kIsWeb) return;
  try {
    final key = switch (defaultTargetPlatform) {
      TargetPlatform.iOS => const String.fromEnvironment('SUPERWALL_IOS_API_KEY'),
      TargetPlatform.android => const String.fromEnvironment('SUPERWALL_ANDROID_API_KEY'),
      _ => '',
    };
    if (key.isEmpty || !key.startsWith('pk_')) return;
    Superwall.configure(key, completion: () async {
      try {
        ready = await Superwall.shared.getConfigurationStatus() == ConfigurationStatus.configured;
      } catch (_) {}
    });
  } catch (_) {}
}
