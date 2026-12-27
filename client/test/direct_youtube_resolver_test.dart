import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:lifeos_client/core/music_playback/direct_chunked_stream_proxy.dart';
import 'package:lifeos_client/core/music_playback/direct_youtube_stream_resolver.dart';

void main() {
  group('DirectYouTubeStreamResolver', () {
    test('validates 11-character YouTube video IDs accurately', () {
      expect(DirectYouTubeStreamResolver.isYouTubeVideoId('1Ba3fOvlruU'), isTrue);
      expect(DirectYouTubeStreamResolver.isYouTubeVideoId('dQw4w9WgXcQ'), isTrue);
      expect(DirectYouTubeStreamResolver.isYouTubeVideoId('phone_42'), isFalse);
      expect(DirectYouTubeStreamResolver.isYouTubeVideoId('local_abc12'), isFalse);
      expect(DirectYouTubeStreamResolver.isYouTubeVideoId('short'), isFalse);
      expect(DirectYouTubeStreamResolver.isYouTubeVideoId('bad/id?1234'), isFalse);
    });

    test('prefers unciphered itag 251 Opus and captures DASH ranges, HLS, and audio params', () {
      final futureEpoch =
          (DateTime.now().add(const Duration(hours: 2)).millisecondsSinceEpoch ~/ 1000);
      final parsed = DirectYouTubeStreamResolver.parsePlayerAudioFormat(
        {
          'playabilityStatus': {'status': 'OK'},
          'streamingData': {
            'hlsManifestUrl': 'https://manifest.googlevideo.com/api/manifest/hls_variant/test.m3u8',
            'adaptiveFormats': [
              {
                'itag': 18,
                'mimeType': 'video/mp4; codecs="avc1.42001E, mp4a.40.2"',
                'bitrate': 500000,
                'url': 'https://example.invalid/video',
              },
              {
                'itag': 140,
                'mimeType': 'audio/mp4; codecs="mp4a.40.2"',
                'bitrate': 129000,
                'contentLength': '123456',
                'url': 'https://example.invalid/aac?expire=$futureEpoch',
              },
              {
                'itag': 251,
                'mimeType': 'audio/webm; codecs="opus"',
                'bitrate': 140000,
                'contentLength': '3433755',
                'initRange': {'start': '0', 'end': '271'},
                'indexRange': {'start': '272', 'end': '795'},
                'approxDurationMs': '217420',
                'audioChannels': 2,
                'audioSampleRate': '48000',
                'url': 'https://example.invalid/opus?expire=$futureEpoch',
              },
              {
                'itag': 251,
                'mimeType': 'audio/webm; codecs="opus"',
                'bitrate': 180000,
                'signatureCipher': 's=abc&url=https://example.invalid/cipher',
              },
            ],
          },
        },
        'ANDROID_VR',
        'TestUA/1.0',
      );

      expect(parsed, isNotNull);
      expect(parsed!.itag, 251);
      expect(parsed.streamType, 'OPUS');
      expect(parsed.contentLength, 3433755);
      expect(parsed.mimeType, 'audio/webm; codecs="opus"');
      expect(parsed.url, contains('/opus'));
      expect(parsed.headers, {'User-Agent': 'TestUA/1.0'});
      expect(parsed.isExpired, isFalse);
      expect(parsed.hasDashRanges, isTrue);
      expect(parsed.initRangeStart, 0);
      expect(parsed.initRangeEnd, 271);
      expect(parsed.indexRangeStart, 272);
      expect(parsed.indexRangeEnd, 795);
      expect(parsed.approxDurationMs, 217420);
      expect(parsed.audioChannels, 2);
      expect(parsed.audioSampleRate, 48000);
      expect(
        parsed.hlsManifestUrl,
        'https://manifest.googlevideo.com/api/manifest/hls_variant/test.m3u8',
      );

      final unplayable = DirectYouTubeStreamResolver.parsePlayerAudioFormat(
        {
          'playabilityStatus': {'status': 'LOGIN_REQUIRED'},
          'streamingData': {'adaptiveFormats': []},
        },
        'ANDROID_VR',
        'TestUA/1.0',
      );
      expect(unplayable, isNull);
    });

    test('prioritizes ANDROID_VR, probes via &range=0-1023, falls back cleanly, and supports invalidateAndResolve', () async {
      var visitorCalls = 0;
      var vrBlocked = true;
      var resolveRound = 0;
      final fakeVisitor = 'Cgs4OUVrS29GQXczayi3jsPZBkgBYp1234567890';
      final seenClientIds = <String, String>{};
      final probeRangeParams = <String?>[];
      final probeRangeHeaders = <String?>[];

      final client = MockClient((req) async {
        if (req.url.path == '/sw.js_data') {
          visitorCalls++;
          return http.Response(')]}\'["$fakeVisitor"]', 200);
        }
        if (req.method == 'POST') {
          expect(req.headers['X-Goog-Visitor-Id'], fakeVisitor);
          final body = jsonDecode(req.body) as Map<String, dynamic>;
          final clientObj = body['context']['client'] as Map<String, dynamic>;
          expect(clientObj['visitorData'], fakeVisitor);
          final cname = clientObj['clientName'] as String;
          seenClientIds[cname] = req.headers['X-YouTube-Client-Name'] ?? '';
          final streamUrl = switch (cname) {
            'ANDROID_VR' => vrBlocked
                ? 'https://rr1.googlevideo.com/forbidden?id=vr&r=$resolveRound'
                : 'https://rr0.googlevideo.com/ok?id=vr&r=$resolveRound',
            'IOS' => 'https://rr1.googlevideo.com/forbidden?id=ios&r=$resolveRound',
            _ => 'https://rr2.googlevideo.com/ok?id=android&r=$resolveRound',
          };
          return http.Response(
            jsonEncode({
              'playabilityStatus': {'status': 'OK'},
              'videoDetails': {
                'title': 'Τόσα γράμματα',
                'author': 'Giannis Parios - Topic',
                'lengthSeconds': '217',
                'thumbnail': {
                  'thumbnails': [
                    {'url': 'https://img.example.invalid/small.jpg', 'width': 120},
                    {'url': 'https://img.example.invalid/large.jpg', 'width': 640},
                  ],
                },
              },
              'streamingData': {
                'adaptiveFormats': [
                  {
                    'itag': 251,
                    'mimeType': 'audio/webm; codecs="opus"',
                    'bitrate': 142000,
                    'contentLength': '3637732',
                    'initRange': {'start': '0', 'end': '260'},
                    'indexRange': {'start': '261', 'end': '780'},
                    'approxDurationMs': '217000',
                    'url': streamUrl,
                  },
                ],
              },
            }),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        }
        probeRangeParams.add(req.url.queryParameters['range']);
        probeRangeHeaders.add(req.headers['Range']);
        if (req.url.path == '/forbidden') {
          return http.Response('forbidden', 403);
        }
        return http.Response.bytes(
          List<int>.filled(64, 1),
          200,
          headers: {'content-type': 'audio/webm'},
        );
      });

      final resolver = DirectYouTubeStreamResolver(client: client);
      final first = await resolver.resolve('tNIw47J-7MI');
      expect(first, isNotNull);
      expect(first!.clientName, 'ANDROID');
      expect(first.url, contains('id=android'));
      expect(first.contentLength, 3637732);
      expect(first.hasDashRanges, isTrue);
      expect(first.title, 'Τόσα γράμματα');
      expect(first.artist, 'Giannis Parios');
      expect(first.durationSec, 217);
      expect(first.thumbnailUrl, 'https://img.example.invalid/large.jpg');
      expect(visitorCalls, 1);
      expect(seenClientIds['ANDROID_VR'], '28');
      expect(seenClientIds['IOS'], '5');
      expect(seenClientIds['ANDROID'], '3');
      expect(probeRangeParams, everyElement('0-1023'));
      expect(probeRangeHeaders, everyElement(isNull));

      final meta = resolver.getCachedMetadata('tNIw47J-7MI');
      expect(meta?.title, 'Τόσα γράμματα');
      expect(meta?.artist, 'Giannis Parios');

      // Cached hit returns identical stream.
      final second = await resolver.resolve('tNIw47J-7MI');
      expect(second?.url, first.url);

      // invalidateAndResolve evicts cache and prefers ANDROID_VR when available.
      vrBlocked = false;
      resolveRound = 1;
      final refreshed = await resolver.invalidateAndResolve('tNIw47J-7MI');
      expect(refreshed, isNotNull);
      expect(refreshed!.clientName, 'ANDROID_VR');
      expect(refreshed.url, contains('id=vr&r=1'));
    });

    test('fetchRadioNext unwraps both direct and wrapper renderers and falls back RDAMVM -> RD', () async {
      final seenPlaylists = <String>[];
      final client = MockClient((req) async {
        if (req.url.path == '/sw.js_data') {
          return http.Response(')]}\'["Cgs4OUVrS29GQXczayi3jsPZBkgBYp1234567890"]', 200);
        }
        expect(req.url.toString(), contains('/youtubei/v1/next'));
        expect(req.headers['X-YouTube-Client-Name'], '67');
        final body = jsonDecode(req.body) as Map<String, dynamic>;
        expect(body['enablePersistentPlaylistPanel'], isTrue);
        final plId = body['playlistId'] as String;
        seenPlaylists.add(plId);

        if (plId.startsWith('RDAMVM')) {
          // Return only 1 item so resolver falls back to RD<id>
          return http.Response(
            jsonEncode({
              'contents': {
                'singleColumnMusicWatchNextResultsRenderer': {
                  'tabbedRenderer': {
                    'watchNextTabbedResultsRenderer': {
                      'tabs': [
                        {
                          'tabRenderer': {
                            'content': {
                              'musicQueueRenderer': {
                                'content': {
                                  'playlistPanelRenderer': {
                                    'contents': [
                                      {
                                        'playlistPanelVideoRenderer': {
                                          'videoId': 'tNIw47J-7MI', // seed, excluded
                                          'title': {'runs': [{'text': 'Seed Song'}]},
                                          'longBylineText': {'runs': [{'text': 'Seed Artist'}]},
                                        },
                                      },
                                      {
                                        'playlistPanelVideoRenderer': {
                                          'videoId': 'AbCdEfGhIj1',
                                          'title': {'runs': [{'text': 'Direct Track'}]},
                                          'longBylineText': {
                                            'runs': [
                                              {'text': 'Artist One - Topic'},
                                              {'text': ' • '},
                                              {'text': 'Album One'},
                                            ],
                                          },
                                          'lengthText': {'runs': [{'text': '3:45'}]},
                                          'thumbnail': {
                                            'thumbnails': [
                                              {'url': 'https://img.example.invalid/a.jpg', 'width': 480},
                                            ],
                                          },
                                        },
                                      },
                                    ],
                                  },
                                },
                              },
                            },
                          },
                        },
                      ],
                    },
                  },
                },
              },
            }),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        }

        // RD<id> returns wrapper-nested items
        return http.Response(
          jsonEncode({
            'contents': {
              'singleColumnMusicWatchNextResultsRenderer': {
                'tabbedRenderer': {
                  'watchNextTabbedResultsRenderer': {
                    'tabs': [
                      {
                        'tabRenderer': {
                          'content': {
                            'musicQueueRenderer': {
                              'content': {
                                'playlistPanelRenderer': {
                                  'contents': [
                                    {
                                      'playlistPanelVideoWrapperRenderer': {
                                        'primaryRenderer': {
                                          'playlistPanelVideoRenderer': {
                                            'videoId': 'ZyXwVuTsRq2',
                                            'title': {'runs': [{'text': 'Wrapped Track'}]},
                                            'shortBylineText': {'runs': [{'text': 'Artist Two'}]},
                                            'lengthText': {'simpleText': '4:10'},
                                            'thumbnail': {
                                              'thumbnails': [
                                                {'url': 'https://img.example.invalid/b_small.jpg', 'width': 120},
                                                {'url': 'https://img.example.invalid/b_hi.jpg', 'width': 640},
                                              ],
                                            },
                                          },
                                        },
                                      },
                                    },
                                    {
                                      'playlistPanelVideoRenderer': {
                                        'videoId': 'MnOpQrStUv3',
                                        'title': {'runs': [{'text': 'Third Track'}]},
                                        'longBylineText': {'runs': [{'text': 'Artist Three'}]},
                                        'lengthText': {'runs': [{'text': '1:02:03'}]},
                                      },
                                    },
                                  ],
                                },
                              },
                            },
                          },
                        },
                      },
                    ],
                  },
                },
              },
            },
          }),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'},
        );
      });

      final resolver = DirectYouTubeStreamResolver(client: client);
      final radio = await resolver.fetchRadioNext('tNIw47J-7MI', limit: 10);
      expect(seenPlaylists, ['RDAMVMtNIw47J-7MI', 'RDtNIw47J-7MI']);
      expect(radio.length, 3);
      expect(radio[0]['id'], 'AbCdEfGhIj1');
      expect(radio[0]['title'], 'Direct Track');
      expect(radio[0]['artist'], 'Artist One');
      expect(radio[0]['duration_sec'], 225);
      expect(radio[1]['id'], 'ZyXwVuTsRq2');
      expect(radio[1]['title'], 'Wrapped Track');
      expect(radio[1]['artist'], 'Artist Two');
      expect(radio[1]['thumbnail'], 'https://img.example.invalid/b_hi.jpg');
      expect(radio[1]['duration_sec'], 250);
      expect(radio[2]['id'], 'MnOpQrStUv3');
      expect(radio[2]['duration_sec'], 3723);
    });

    test('detects placeholder Track <id> titles and Unknown Artist labels accurately', () {
      expect(DirectYouTubeStreamResolver.isPlaceholderTitle('Track tNIw47J-7MI', 'tNIw47J-7MI'), isTrue);
      expect(DirectYouTubeStreamResolver.isPlaceholderTitle('tNIw47J-7MI', 'tNIw47J-7MI'), isTrue);
      expect(DirectYouTubeStreamResolver.isPlaceholderTitle('Τόσα γράμματα', 'tNIw47J-7MI'), isFalse);
      expect(DirectYouTubeStreamResolver.isPlaceholderArtist('Unknown Artist'), isTrue);
      expect(DirectYouTubeStreamResolver.isPlaceholderArtist('<unknown>'), isTrue);
      expect(DirectYouTubeStreamResolver.isPlaceholderArtist('Giannis Parios'), isFalse);
    });
  });

  group('DirectChunkedStreamProxy', () {
    test('serves static DASH MPD XML with XML-escaped BaseURL and SegmentBase ranges', () async {
      final proxy = DirectChunkedStreamProxy.createForTest();
      addTearDown(proxy.dispose);

      final noRanges = DirectAudioStream(
        url: 'https://rr1.googlevideo.com/videoplayback?id=1&itag=251',
        userAgent: 'TestUA/1.0',
        streamType: 'OPUS',
        bitrate: 142000,
        itag: 251,
        expiresAt: DateTime.now().add(const Duration(hours: 1)),
        clientName: 'ANDROID_VR',
        mimeType: 'audio/webm; codecs="opus"',
      );
      expect(await proxy.registerDashMpd(noRanges), isNull);

      final withRanges = DirectAudioStream(
        url: 'https://rr1.googlevideo.com/videoplayback?id=1&itag=251&clen=3637732',
        userAgent: 'TestUA/1.0',
        streamType: 'OPUS',
        bitrate: 142000,
        itag: 251,
        expiresAt: DateTime.now().add(const Duration(hours: 1)),
        clientName: 'ANDROID_VR',
        mimeType: 'audio/webm; codecs="opus"',
        contentLength: 3637732,
        initRangeStart: 0,
        initRangeEnd: 271,
        indexRangeStart: 272,
        indexRangeEnd: 795,
        approxDurationMs: 217500,
        audioChannels: 2,
        audioSampleRate: 48000,
      );

      final mpdUrl = await proxy.registerDashMpd(withRanges, videoId: 'tNIw47J-7MI');
      expect(mpdUrl, isNotNull);
      expect(mpdUrl!, contains('/m/'));
      expect(mpdUrl, endsWith('.mpd'));

      final resp = await http.get(Uri.parse(mpdUrl));
      expect(resp.statusCode, 200);
      expect(resp.headers['content-type'], contains('application/dash+xml'));
      expect(resp.body, contains('type="static"'));
      expect(resp.body, contains('mediaPresentationDuration="PT217.500S"'));
      expect(resp.body, contains('mimeType="audio/webm"'));
      expect(resp.body, contains('codecs="opus"'));
      expect(resp.body, contains('bandwidth="142000"'));
      expect(resp.body, contains('<SegmentBase indexRange="272-795">'));
      expect(resp.body, contains('<Initialization range="0-271"/>'));
      expect(
        resp.body,
        contains(
          '<BaseURL>https://rr1.googlevideo.com/videoplayback?id=1&amp;itag=251&amp;clen=3637732</BaseURL>',
        ),
      );
    });

    test('translates open-ended, partial, suffix (-N), and out-of-bounds (416) ranges cleanly', () async {
      final fullPayload = List<int>.generate(12288, (i) => i % 251);
      final seenRanges = <String>[];
      final upstream = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => upstream.close(force: true));

      upstream.listen((req) async {
        final rng = req.headers.value(HttpHeaders.rangeHeader);
        if (rng == null || !rng.startsWith('bytes=')) {
          req.response.statusCode = HttpStatus.forbidden;
          await req.response.close();
          return;
        }
        seenRanges.add(rng);
        final parts = rng.substring(6).split('-');
        final start = int.parse(parts[0]);
        final end = int.parse(parts[1]);
        final slice = fullPayload.sublist(start, end + 1);
        req.response.statusCode = HttpStatus.partialContent;
        req.response.headers.set(HttpHeaders.contentTypeHeader, 'audio/webm');
        req.response.headers.set(
          HttpHeaders.contentRangeHeader,
          'bytes $start-$end/${fullPayload.length}',
        );
        req.response.contentLength = slice.length;
        req.response.add(slice);
        await req.response.close();
      });

      final proxy = DirectChunkedStreamProxy.createForTest(chunkSize: 4096);
      addTearDown(proxy.dispose);

      final proxyUrl = await proxy.register(DirectAudioStream(
        url: 'http://127.0.0.1:${upstream.port}/videoplayback',
        userAgent: 'TestUA/1.0',
        streamType: 'OPUS',
        bitrate: 140000,
        itag: 251,
        expiresAt: DateTime.now().add(const Duration(hours: 1)),
        clientName: 'ANDROID_VR',
        mimeType: 'audio/webm; codecs="opus"',
        contentLength: fullPayload.length,
      ));
      expect(proxyUrl, isNotNull);
      expect(proxyUrl!, endsWith('.webm'));

      // 1. Open-ended GET -> receives full 12KB via 3 x 4KB chunks.
      final fullResp = await http.get(Uri.parse(proxyUrl));
      expect(fullResp.statusCode, 200);
      expect(fullResp.headers['content-type'], 'audio/webm');
      expect(fullResp.bodyBytes, equals(fullPayload));
      expect(seenRanges, ['bytes=0-4095', 'bytes=4096-8191', 'bytes=8192-12287']);

      // 2. Partial byte range GET -> HTTP 206 with exact slice.
      seenRanges.clear();
      final partialResp = await http.get(
        Uri.parse(proxyUrl),
        headers: {'Range': 'bytes=2000-9999'},
      );
      expect(partialResp.statusCode, 206);
      expect(partialResp.headers['content-range'], 'bytes 2000-9999/12288');
      expect(partialResp.bodyBytes, equals(fullPayload.sublist(2000, 10000)));
      expect(seenRanges, ['bytes=2000-6095', 'bytes=6096-9999']);

      // 3. Suffix range bytes=-1024 -> LAST 1024 bytes, NOT bytes 0..1024!
      seenRanges.clear();
      final suffixResp = await http.get(
        Uri.parse(proxyUrl),
        headers: {'Range': 'bytes=-1024'},
      );
      expect(suffixResp.statusCode, 206);
      expect(suffixResp.headers['content-range'], 'bytes 11264-12287/12288');
      expect(suffixResp.bodyBytes, equals(fullPayload.sublist(11264, 12288)));
      expect(seenRanges, ['bytes=11264-12287']);

      // 4. Out-of-bounds range -> 416 Range Not Satisfiable.
      seenRanges.clear();
      final oobResp = await http.get(
        Uri.parse(proxyUrl),
        headers: {'Range': 'bytes=12288-'},
      );
      expect(oobResp.statusCode, 416);
      expect(oobResp.headers['content-range'], 'bytes */12288');
      expect(seenRanges, isEmpty);
    });

    test('uses native &range=start-end query param mode and rejects byte-0 200 OK on non-zero seek', () async {
      final fullPayload = List<int>.generate(12288, (i) => (i + 7) % 251);
      final seenQueryRanges = <String?>[];
      final seenRangeHeaders = <String?>[];
      var ignoreRangeAndReturnFull = false;

      final upstream = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => upstream.close(force: true));

      upstream.listen((req) async {
        seenQueryRanges.add(req.uri.queryParameters['range']);
        seenRangeHeaders.add(req.headers.value(HttpHeaders.rangeHeader));

        if (ignoreRangeAndReturnFull) {
          req.response.statusCode = HttpStatus.ok;
          req.response.headers.set(HttpHeaders.contentTypeHeader, 'audio/webm');
          req.response.contentLength = fullPayload.length;
          req.response.add(fullPayload);
          await req.response.close();
          return;
        }

        final qRange = req.uri.queryParameters['range'];
        if (qRange == null) {
          req.response.statusCode = HttpStatus.forbidden;
          await req.response.close();
          return;
        }
        final parts = qRange.split('-');
        final start = int.parse(parts[0]);
        final end = int.parse(parts[1]);
        final slice = fullPayload.sublist(start, end + 1);
        req.response.statusCode = HttpStatus.ok;
        req.response.headers.set(HttpHeaders.contentTypeHeader, 'audio/webm');
        req.response.contentLength = slice.length;
        req.response.add(slice);
        await req.response.close();
      });

      final proxy = DirectChunkedStreamProxy.createForTest(
        chunkSize: 4096,
        forceQueryRange: true,
      );
      addTearDown(proxy.dispose);

      final proxyUrl = await proxy.register(DirectAudioStream(
        url: 'http://127.0.0.1:${upstream.port}/videoplayback?clen=${fullPayload.length}',
        userAgent: 'TestUA/1.0',
        streamType: 'OPUS',
        bitrate: 140000,
        itag: 251,
        expiresAt: DateTime.now().add(const Duration(hours: 1)),
        clientName: 'ANDROID_VR',
        mimeType: 'audio/webm; codecs="opus"',
        contentLength: fullPayload.length,
      ));

      // Seek past byte 0 with native &range= query parameter.
      final seekResp = await http.get(
        Uri.parse(proxyUrl!),
        headers: {'Range': 'bytes=4096-10000'},
      );
      expect(seekResp.statusCode, 206);
      expect(seekResp.headers['content-range'], 'bytes 4096-10000/12288');
      expect(seekResp.bodyBytes, equals(fullPayload.sublist(4096, 10001)));
      expect(seenQueryRanges, ['4096-8191', '8192-10000']);
      expect(seenRangeHeaders, everyElement(isNull));

      // If upstream ignores &range= and returns full byte-0 body on a seek,
      // proxy MUST reject with 502 instead of forging 206 with byte-0 data!
      ignoreRangeAndReturnFull = true;
      final badSeekResp = await http.get(
        Uri.parse(proxyUrl),
        headers: {'Range': 'bytes=4096-8191'},
      );
      expect(badSeekResp.statusCode, 502);
    });

    test('invokes onRefresh on upstream 403 and retries seek chunk cleanly', () async {
      final fullPayload = List<int>.generate(8192, (i) => (i * 3) % 251);
      var refreshCalls = 0;

      final upstream = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => upstream.close(force: true));

      upstream.listen((req) async {
        if (req.uri.queryParameters['v'] == 'stale') {
          req.response.statusCode = HttpStatus.forbidden;
          await req.response.close();
          return;
        }
        final rng = req.headers.value(HttpHeaders.rangeHeader)!;
        final parts = rng.substring(6).split('-');
        final start = int.parse(parts[0]);
        final end = int.parse(parts[1]);
        final slice = fullPayload.sublist(start, end + 1);
        req.response.statusCode = HttpStatus.partialContent;
        req.response.headers.set(HttpHeaders.contentTypeHeader, 'audio/webm');
        req.response.headers.set(
          HttpHeaders.contentRangeHeader,
          'bytes $start-$end/${fullPayload.length}',
        );
        req.response.contentLength = slice.length;
        req.response.add(slice);
        await req.response.close();
      });

      final proxy = DirectChunkedStreamProxy.createForTest(chunkSize: 4096);
      addTearDown(proxy.dispose);

      DirectAudioStream makeStream(String version) => DirectAudioStream(
            url: 'http://127.0.0.1:${upstream.port}/videoplayback?v=$version',
            userAgent: 'TestUA/1.0',
            streamType: 'OPUS',
            bitrate: 140000,
            itag: 251,
            expiresAt: DateTime.now().add(const Duration(hours: 1)),
            clientName: 'ANDROID_VR',
            mimeType: 'audio/webm; codecs="opus"',
            contentLength: fullPayload.length,
          );

      final proxyUrl = await proxy.register(
        makeStream('stale'),
        videoId: 'tNIw47J-7MI',
        onRefresh: () async {
          refreshCalls++;
          return makeStream('fresh');
        },
      );

      final seekResp = await http.get(
        Uri.parse(proxyUrl!),
        headers: {'Range': 'bytes=4096-8191'},
      );
      expect(refreshCalls, 1);
      expect(seekResp.statusCode, 206);
      expect(seekResp.bodyBytes, equals(fullPayload.sublist(4096, 8192)));
    });

    test('rejects HTTP 200 full-body response on non-zero seek in Range-header mode instead of forging 206', () async {
      final fullPayload = List<int>.generate(8192, (i) => i % 251);
      final upstream = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => upstream.close(force: true));

      upstream.listen((req) async {
        req.response.statusCode = HttpStatus.ok;
        req.response.headers.set(HttpHeaders.contentTypeHeader, 'audio/webm');
        req.response.contentLength = fullPayload.length;
        req.response.add(fullPayload);
        await req.response.close();
      });

      final proxy = DirectChunkedStreamProxy.createForTest(
        chunkSize: 4096,
        forceQueryRange: false,
      );
      addTearDown(proxy.dispose);

      final proxyUrl = await proxy.register(DirectAudioStream(
        url: 'http://127.0.0.1:${upstream.port}/videoplayback',
        userAgent: 'TestUA/1.0',
        streamType: 'OPUS',
        bitrate: 140000,
        itag: 251,
        expiresAt: DateTime.now().add(const Duration(hours: 1)),
        clientName: 'ANDROID_VR',
        mimeType: 'audio/webm; codecs="opus"',
        contentLength: fullPayload.length,
      ));

      final seekResp = await http.get(
        Uri.parse(proxyUrl!),
        headers: {'Range': 'bytes=4096-8191'},
      );
      expect(seekResp.statusCode, 502);
    });
  });
}
