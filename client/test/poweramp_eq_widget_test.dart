import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:lifeos_client/presentation/widgets/media_hub/music_library/poweramp_equalizer_modal.dart';
import 'package:lifeos_client/theme/app_skin_manager.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() {
    SharedPreferences.setMockInitialValues({});
  });

  testWidgets('Equalizer renders cleanly at 360x620 without overflow across modes',
      (tester) async {
    tester.view.physicalSize = const Size(360, 620);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final skin = AppSkinManager.currentSkin;
    await tester.pumpWidget(
      MaterialApp(
        theme: skin.toThemeData(),
        home: const Scaffold(
          body: PowerampEqualizerModal(isEmbedded: true),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('LIFEOS EQUALIZER'), findsOneWidget);
    expect(find.text('Preamp'), findsOneWidget);
    expect(find.text('Bass'), findsOneWidget);
    expect(find.text('Treble'), findsOneWidget);
    expect(find.text('Drag to sculpt'), findsOneWidget);

    // Sculpt curve via horizontal drag
    final curveCenter = tester.getCenter(find.text('Drag to sculpt'));
    await tester.dragFrom(curveCenter - const Offset(100, -25), const Offset(120, -20));
    await tester.pumpAndSettle();

    // Open Preset picker sheet and verify built-in presets render cleanly
    await tester.tap(find.text('Custom').first);
    await tester.pumpAndSettle();
    expect(find.text('EQ Presets'), findsOneWidget);
    expect(find.text('Vocal & Clarity'), findsOneWidget);
    await tester.tap(find.text('Vocal & Clarity'));
    await tester.pumpAndSettle();

    // Toggle Tone & Limit pills
    await tester.tap(find.text('Limit'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Limit'));
    await tester.pumpAndSettle();

    // Switch to Tone & Reverb tab
    await tester.tap(find.text('Tone').first);
    await tester.pumpAndSettle();
    expect(find.text('Damp'), findsOneWidget);
    expect(find.text('Wet Mix'), findsOneWidget);

    // Switch to Spatial tab
    await tester.tap(find.text('Spatial'));
    await tester.pumpAndSettle();
    expect(find.text('SPATIAL 3D SOUNDSTAGE'), findsOneWidget);
    expect(find.text('Dynamic Limiter'), findsOneWidget);
    expect(find.text('Auto-Preamp Compensation'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Equalizer bottom sheet opens without unbounded height errors',
      (tester) async {
    tester.view.physicalSize = const Size(360, 780);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final skin = AppSkinManager.currentSkin;
    await tester.pumpWidget(
      MaterialApp(
        theme: skin.toThemeData(),
        home: Scaffold(
          body: Builder(
            builder: (context) => ElevatedButton(
              onPressed: () => PowerampEqualizerModal.show(context),
              child: const Text('Open EQ'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open EQ'));
    await tester.pumpAndSettle();
    expect(find.text('LIFEOS EQUALIZER'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
