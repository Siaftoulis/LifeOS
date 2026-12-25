import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';
import 'package:crypto/crypto.dart';

/// Parsed metadata for a single binary delta patch in `delta-manifest.json`.
class DeltaPatchInfo {
  final String fromTag;
  final String abi;
  final String file;
  final String url;
  final int size;
  final String patchSha256;
  final String baseSha256;
  final String targetSha256;

  const DeltaPatchInfo({
    required this.fromTag,
    required this.abi,
    required this.file,
    required this.url,
    required this.size,
    required this.patchSha256,
    required this.baseSha256,
    required this.targetSha256,
  });

  factory DeltaPatchInfo.fromJson(Map<String, dynamic> json) {
    return DeltaPatchInfo(
      fromTag: (json['from_tag'] as String? ?? '').trim(),
      abi: (json['abi'] as String? ?? '').trim().toLowerCase(),
      file: (json['file'] as String? ?? '').trim(),
      url: (json['url'] as String? ?? '').trim(),
      size: (json['size'] as num?)?.toInt() ?? 0,
      patchSha256: (json['patch_sha256'] as String? ?? '').trim().toLowerCase(),
      baseSha256: (json['base_sha256'] as String? ?? '').trim().toLowerCase(),
      targetSha256: (json['target_sha256'] as String? ?? '').trim().toLowerCase(),
    );
  }
}

/// Release delta manifest published as `delta-manifest.json`.
class DeltaManifest {
  final String format;
  final String targetTag;
  final List<DeltaPatchInfo> patches;
  final Map<String, String> targetAbiSha256;

  const DeltaManifest({
    required this.format,
    required this.targetTag,
    required this.patches,
    this.targetAbiSha256 = const {},
  });

  factory DeltaManifest.fromJson(Map<String, dynamic> json) {
    final rawPatches = (json['patches'] as List?) ?? const [];
    final rawTargetSha = (json['target_sha256'] as Map?) ?? const {};
    return DeltaManifest(
      format: (json['format'] as String? ?? '').trim(),
      targetTag: (json['target_tag'] as String? ?? '').trim(),
      patches: rawPatches
          .whereType<Map<String, dynamic>>()
          .map(DeltaPatchInfo.fromJson)
          .toList(),
      targetAbiSha256: rawTargetSha.map(
        (k, v) => MapEntry(k.toString().toLowerCase(), v.toString().toLowerCase()),
      ),
    );
  }

  DeltaPatchInfo? findMatchingPatch({
    required String abi,
    required String baseSha256,
  }) {
    final normAbi = abi.trim().toLowerCase();
    final normBase = baseSha256.trim().toLowerCase();
    for (final p in patches) {
      if (p.abi == normAbi && p.baseSha256 == normBase && p.file.isNotEmpty) {
        return p;
      }
    }
    return null;
  }
}

/// Parsed 88-byte uncompressed header for an LDP1 binary delta patch.
class LdpHeader {
  static const int headerSize = 88;
  static const int expectedVersion = 1;

  final int version;
  final int baseSize;
  final int targetSize;
  final String baseSha256Hex;
  final String targetSha256Hex;

  const LdpHeader({
    required this.version,
    required this.baseSize,
    required this.targetSize,
    required this.baseSha256Hex,
    required this.targetSha256Hex,
  });

  factory LdpHeader.parse(Uint8List raw) {
    if (raw.length < headerSize) {
      throw const FormatException('Truncated LDP1 header');
    }
    final magic = ascii.decode(raw.sublist(0, 4), allowInvalid: true);
    if (magic != 'LDP1') {
      throw const FormatException('Invalid LDP1 magic');
    }
    final bd = ByteData.sublistView(raw);
    final version = bd.getUint32(4, Endian.little);
    if (version != expectedVersion) {
      throw FormatException('Unsupported LDP1 version: $version');
    }
    final baseSize = bd.getUint64(8, Endian.little);
    final targetSize = bd.getUint64(16, Endian.little);
    return LdpHeader(
      version: version,
      baseSize: baseSize,
      targetSize: targetSize,
      baseSha256Hex: _toHex(raw.sublist(24, 56)),
      targetSha256Hex: _toHex(raw.sublist(56, 88)),
    );
  }
}

String _toHex(List<int> bytes) {
  final sb = StringBuffer();
  for (final b in bytes) {
    sb.write(b.toRadixString(16).padLeft(2, '0'));
  }
  return sb.toString();
}

class _DigestCaptureSink implements Sink<Digest> {
  Digest? digest;

  @override
  void add(Digest data) {
    digest = data;
  }

  @override
  void close() {}
}

/// 1 MB sliding read-ahead window over a synchronous [RandomAccessFile].
/// Turns hundreds of thousands of small sequential/nearby COPY & DIFF reads
/// into a handful of OS read syscalls while keeping heap usage fixed at 1 MB.
class _SlidingBaseReader {
  static const int _windowSize = 1024 * 1024;
  final RandomAccessFile _raf;
  final int _fileSize;
  final Uint8List _buf = Uint8List(_windowSize);
  int _bufStart = 0;
  int _bufLen = 0;

  _SlidingBaseReader(this._raf, this._fileSize);

  void _refill(int offset) {
    _raf.setPositionSync(offset);
    final want = (_fileSize - offset) < _windowSize ? (_fileSize - offset) : _windowSize;
    final got = _raf.readIntoSync(_buf, 0, want);
    if (got != want) {
      throw const FormatException('Short read from base APK');
    }
    _bufStart = offset;
    _bufLen = got;
  }

  void copyRange(int offset, int length, _BufferedOutWriter writer) {
    var pos = offset;
    var rem = length;
    while (rem > 0) {
      if (pos < _bufStart || pos >= _bufStart + _bufLen) {
        _refill(pos);
      }
      final idx = pos - _bufStart;
      final avail = _bufLen - idx;
      final take = rem < avail ? rem : avail;
      writer.writeSlice(_buf, idx, idx + take);
      pos += take;
      rem -= take;
    }
  }

  void diffRange(int offset, Uint8List ops, int diffPos, int length, _BufferedOutWriter writer) {
    var basePos = offset;
    var opPos = diffPos;
    var rem = length;
    while (rem > 0) {
      if (basePos < _bufStart || basePos >= _bufStart + _bufLen) {
        _refill(basePos);
      }
      final idx = basePos - _bufStart;
      final avail = _bufLen - idx;
      final take = rem < avail ? rem : avail;
      writer.writeDiff(_buf, idx, ops, opPos, take);
      basePos += take;
      opPos += take;
      rem -= take;
    }
  }
}

/// 256 KB buffered synchronous writer that simultaneously feeds SHA-256 in
/// large blocks instead of per-opcode allocations.
class _BufferedOutWriter {
  static const int _bufSize = 256 * 1024;
  final RandomAccessFile _raf;
  final ByteConversionSink _hashSink;
  final Uint8List _buf = Uint8List(_bufSize);
  int _pos = 0;

  _BufferedOutWriter(this._raf, this._hashSink);

  void flush() {
    if (_pos == 0) return;
    _raf.writeFromSync(_buf, 0, _pos);
    // Copy slice only if partial? No, _buf.sublistView is zero-copy and consumed synchronously.
    _hashSink.addSlice(_buf, 0, _pos, false);
    _pos = 0;
  }

  void writeSlice(Uint8List src, int start, int end) {
    var s = start;
    while (s < end) {
      final avail = _bufSize - _pos;
      final rem = end - s;
      final take = rem < avail ? rem : avail;
      _buf.setRange(_pos, _pos + take, src, s);
      _pos += take;
      s += take;
      if (_pos == _bufSize) flush();
    }
  }

  void writeDiff(Uint8List baseBuf, int baseIdx, Uint8List ops, int diffIdx, int length) {
    var b = baseIdx;
    var d = diffIdx;
    var rem = length;
    while (rem > 0) {
      final avail = _bufSize - _pos;
      final take = rem < avail ? rem : avail;
      for (var i = 0; i < take; i++) {
        _buf[_pos + i] = (baseBuf[b + i] + ops[d + i]) & 0xff;
      }
      _pos += take;
      b += take;
      d += take;
      rem -= take;
      if (_pos == _bufSize) flush();
    }
  }

  void finish() {
    flush();
    _hashSink.close();
  }
}

class _PatchJob {
  final String basePath;
  final String patchPath;
  final String outPath;
  final String? knownBaseSha256;
  final String? expectedTargetSha256;
  final SendPort progressPort;

  const _PatchJob({
    required this.basePath,
    required this.patchPath,
    required this.outPath,
    required this.knownBaseSha256,
    required this.expectedTargetSha256,
    required this.progressPort,
  });
}

void _runPatchIsolate(_PatchJob job) {
  const opEnd = 0x00;
  const opCopy = 0x01;
  const opInsert = 0x02;
  const opDiff = 0x03;

  try {
    final baseFile = File(job.basePath);
    final patchFile = File(job.patchPath);
    final outFile = File(job.outPath);

    final patchBytes = patchFile.readAsBytesSync();
    if (patchBytes.length < LdpHeader.headerSize) {
      throw const FormatException('Truncated LDP1 patch');
    }
    final header = LdpHeader.parse(Uint8List.sublistView(patchBytes, 0, LdpHeader.headerSize));

    final actualBaseSize = baseFile.lengthSync();
    if (actualBaseSize != header.baseSize) {
      throw FormatException(
        'Base size mismatch: got $actualBaseSize, expected ${header.baseSize}',
      );
    }

    if (job.expectedTargetSha256 != null &&
        job.expectedTargetSha256!.length == 64 &&
        job.expectedTargetSha256!.toLowerCase() != header.targetSha256Hex) {
      throw const FormatException('Patch target SHA-256 does not match manifest');
    }

    final baseRaf = baseFile.openSync(mode: FileMode.read);
    final tmpOut = File('${outFile.path}.part');
    if (tmpOut.existsSync()) {
      tmpOut.deleteSync();
    }
    final outRaf = tmpOut.openSync(mode: FileMode.write);
    var completed = false;

    try {
      // Verify base SHA-256 synchronously using 256 KB blocks if not already verified.
      if (job.knownBaseSha256 == null || job.knownBaseSha256!.length != 64) {
        final baseCapture = _DigestCaptureSink();
        final baseHasher = sha256.startChunkedConversion(baseCapture);
        final hBuf = Uint8List(256 * 1024);
        baseRaf.setPositionSync(0);
        while (true) {
          final n = baseRaf.readIntoSync(hBuf);
          if (n <= 0) break;
          baseHasher.addSlice(hBuf, 0, n, false);
        }
        baseHasher.close();
        if (baseCapture.digest?.toString().toLowerCase() != header.baseSha256Hex) {
          throw const FormatException('Base SHA-256 mismatch');
        }
      } else if (job.knownBaseSha256!.toLowerCase() != header.baseSha256Hex) {
        throw const FormatException('Base SHA-256 mismatch');
      }

      // Decompress entire opcode stream (validates gzip CRC32 + ISIZE trailer).
      final compressedPayload = Uint8List.sublistView(patchBytes, LdpHeader.headerSize);
      final rawOps = gzip.decode(compressedPayload);
      final ops = rawOps is Uint8List ? rawOps : Uint8List.fromList(rawOps);
      final opsLen = ops.length;
      var cursor = 0;

      int readByte() {
        if (cursor >= opsLen) {
          throw const FormatException('Unexpected EOF in delta stream');
        }
        return ops[cursor++];
      }

      int readUvarint() {
        var x = 0;
        var s = 0;
        for (var i = 0; i < 10; i++) {
          final b = readByte();
          if (b < 0x80) {
            if (i == 9 && b > 1) {
              throw const FormatException('uvarint overflow in delta stream');
            }
            return x | (b << s);
          }
          x |= (b & 0x7f) << s;
          s += 7;
        }
        throw const FormatException('uvarint overflow in delta stream');
      }

      final digestCapture = _DigestCaptureSink();
      final outHashSink = sha256.startChunkedConversion(digestCapture);
      final baseReader = _SlidingBaseReader(baseRaf, actualBaseSize);
      final writer = _BufferedOutWriter(outRaf, outHashSink);

      var written = 0;
      var lastPct = -1;
      final targetSize = header.targetSize;

      while (true) {
        final op = readByte();
        if (op == opEnd) break;

        switch (op) {
          case opCopy:
            final off = readUvarint();
            final length = readUvarint();
            if (off < 0 || length < 0 || off > actualBaseSize || length > actualBaseSize - off) {
              throw const FormatException('COPY record out of bounds');
            }
            if (length > targetSize - written) {
              throw const FormatException('COPY record overflows target size');
            }
            baseReader.copyRange(off, length, writer);
            written += length;
            break;

          case opInsert:
            final length = readUvarint();
            if (length < 0 || length > targetSize - written || length > opsLen - cursor) {
              throw const FormatException('INSERT record out of bounds');
            }
            writer.writeSlice(ops, cursor, cursor + length);
            cursor += length;
            written += length;
            break;

          case opDiff:
            final off = readUvarint();
            final length = readUvarint();
            if (off < 0 || length < 0 || off > actualBaseSize || length > actualBaseSize - off) {
              throw const FormatException('DIFF record out of bounds');
            }
            if (length > targetSize - written || length > opsLen - cursor) {
              throw const FormatException('DIFF record out of bounds');
            }
            baseReader.diffRange(off, ops, cursor, length, writer);
            cursor += length;
            written += length;
            break;

          default:
            throw FormatException('Unknown LDP1 opcode: 0x${op.toRadixString(16)}');
        }

        if (targetSize > 0) {
          final pct = (written * 100) ~/ targetSize;
          if (pct != lastPct) {
            lastPct = pct;
            job.progressPort.send(pct);
          }
        }
      }

      if (cursor != opsLen) {
        throw const FormatException('Unexpected trailing bytes after END sentinel');
      }

      writer.finish();

      if (written != targetSize) {
        throw FormatException(
          'Target size mismatch: got $written, expected $targetSize',
        );
      }
      final outHex = digestCapture.digest?.toString().toLowerCase() ?? '';
      if (outHex != header.targetSha256Hex) {
        throw const FormatException('Reconstructed target SHA-256 mismatch');
      }
      completed = true;
    } finally {
      outRaf.closeSync();
      baseRaf.closeSync();
      if (!completed && tmpOut.existsSync()) {
        try {
          tmpOut.deleteSync();
        } catch (_) {}
      }
    }

    if (outFile.existsSync()) {
      outFile.deleteSync();
    }
    tmpOut.renameSync(outFile.path);
    job.progressPort.send(const {'done': true});
  } catch (e) {
    job.progressPort.send({'error': e.toString()});
  }
}

/// High-speed background-isolate applier for LifeOS LDP1 binary delta patches.
///
/// Reconstructs the exact bit-for-bit target file (preserving Android APK
/// V1/V2/V3/V4 release signatures) using synchronous buffered I/O (1 MB base
/// read window + 256 KB write/hash buffer), flat opcode parsing, and strict
/// SHA-256 verification. Typical 43 MB APK patch finishes in < 1 second.
class DeltaPatcher {
  static Future<void> applyPatch({
    required File baseFile,
    required File patchFile,
    required File outFile,
    String? knownBaseSha256,
    String? expectedTargetSha256,
    void Function(double progress)? onProgress,
  }) async {
    final receivePort = ReceivePort();
    final completer = Completer<void>();

    StreamSubscription<dynamic>? sub;
    sub = receivePort.listen((msg) {
      if (msg is int) {
        if (onProgress != null) {
          onProgress((msg / 100.0).clamp(0.0, 1.0));
        }
      } else if (msg is Map) {
        if (msg['done'] == true) {
          if (!completer.isCompleted) completer.complete();
        } else {
          final errText = msg['error']?.toString() ?? 'Delta patch failed';
          if (!completer.isCompleted) {
            completer.completeError(FormatException(errText));
          }
        }
      } else if (msg is List && msg.isNotEmpty) {
        if (!completer.isCompleted) {
          completer.completeError(FormatException(msg.first.toString()));
        }
      }
    });

    try {
      await Isolate.spawn(
        _runPatchIsolate,
        _PatchJob(
          basePath: baseFile.path,
          patchPath: patchFile.path,
          outPath: outFile.path,
          knownBaseSha256: knownBaseSha256,
          expectedTargetSha256: expectedTargetSha256,
          progressPort: receivePort.sendPort,
        ),
        errorsAreFatal: true,
        onError: receivePort.sendPort,
      );
      await completer.future;
    } finally {
      await sub.cancel();
      receivePort.close();
    }
  }
}
