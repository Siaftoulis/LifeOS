import 'dart:async';
import 'dart:convert';
import 'dart:io';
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

/// Buffered streaming reader over a decompressed `Stream<List<int>>`.
class _AsyncByteReader {
  final StreamIterator<List<int>> _iter;
  List<int> _chunk = const [];
  int _pos = 0;

  _AsyncByteReader(Stream<List<int>> stream) : _iter = StreamIterator(stream);

  Future<bool> _ensureData() async {
    while (_pos >= _chunk.length) {
      final hasNext = await _iter.moveNext();
      if (!hasNext) return false;
      _chunk = _iter.current;
      _pos = 0;
    }
    return true;
  }

  Future<int> readByte() async {
    if (!await _ensureData()) {
      throw const FormatException('Unexpected EOF in delta stream');
    }
    return _chunk[_pos++];
  }

  Future<int> readUvarint() async {
    int x = 0;
    int s = 0;
    for (int i = 0; i < 10; i++) {
      final b = await readByte();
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

  Future<Uint8List> readExact(int length) async {
    final out = Uint8List(length);
    int filled = 0;
    while (filled < length) {
      if (!await _ensureData()) {
        throw const FormatException('Unexpected EOF while reading delta payload');
      }
      final avail = _chunk.length - _pos;
      final take = (length - filled) < avail ? (length - filled) : avail;
      out.setRange(filled, filled + take, _chunk, _pos);
      _pos += take;
      filled += take;
    }
    return out;
  }

  Future<void> expectEof() async {
    if (await _ensureData()) {
      throw const FormatException('Unexpected trailing bytes after END sentinel');
    }
  }

  Future<void> cancel() => _iter.cancel();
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

/// Streaming pure-Dart applier for LifeOS LDP1 binary delta patches.
///
/// Reconstructs the exact bit-for-bit target file (preserving Android APK
/// V1/V2/V3/V4 release signatures) using constant small memory and strict
/// SHA-256 verification on both input base and reconstructed target.
class DeltaPatcher {
  static const int _opEnd = 0x00;
  static const int _opCopy = 0x01;
  static const int _opInsert = 0x02;
  static const int _opDiff = 0x03;
  static const int _ioChunkSize = 64 * 1024;

  static Future<void> applyPatch({
    required File baseFile,
    required File patchFile,
    required File outFile,
    String? knownBaseSha256,
    void Function(double progress)? onProgress,
  }) async {
    final patchRaf = await patchFile.open();
    LdpHeader header;
    try {
      final rawHeader = await patchRaf.read(LdpHeader.headerSize);
      header = LdpHeader.parse(rawHeader);
    } finally {
      await patchRaf.close();
    }

    final actualBaseSize = await baseFile.length();
    if (actualBaseSize != header.baseSize) {
      throw FormatException(
        'Base size mismatch: got $actualBaseSize, expected ${header.baseSize}',
      );
    }
    final actualBaseHex = knownBaseSha256 != null && knownBaseSha256.length == 64
        ? knownBaseSha256.toLowerCase()
        : (await sha256.bind(baseFile.openRead()).first).toString().toLowerCase();
    if (actualBaseHex != header.baseSha256Hex) {
      throw const FormatException('Base SHA-256 mismatch');
    }

    final tmpOut = File('${outFile.path}.part');
    if (await tmpOut.exists()) {
      await tmpOut.delete();
    }

    final baseRaf = await baseFile.open();
    final outSink = tmpOut.openWrite();
    final digestCapture = _DigestCaptureSink();
    final outHashSink = sha256.startChunkedConversion(digestCapture);
    final decompressed = patchFile.openRead(LdpHeader.headerSize).transform(gzip.decoder);
    final reader = _AsyncByteReader(decompressed);

    int written = 0;
    bool completed = false;
    try {
      while (true) {
        final op = await reader.readByte();
        if (op == _opEnd) {
          break;
        }
        switch (op) {
          case _opCopy:
            final off = await reader.readUvarint();
            final length = await reader.readUvarint();
            if (off < 0 || length < 0 || off > header.baseSize || length > header.baseSize - off) {
              throw const FormatException('COPY record out of bounds');
            }
            if (length > header.targetSize - written) {
              throw const FormatException('COPY record overflows target size');
            }
            await baseRaf.setPosition(off);
            int rem = length;
            while (rem > 0) {
              final take = rem < _ioChunkSize ? rem : _ioChunkSize;
              final chunk = await baseRaf.read(take);
              if (chunk.length != take) {
                throw const FormatException('Short read from base APK');
              }
              outSink.add(chunk);
              outHashSink.add(chunk);
              rem -= take;
              written += take;
            }
            break;

          case _opInsert:
            final length = await reader.readUvarint();
            if (length < 0 || length > header.targetSize - written) {
              throw const FormatException('INSERT record overflows target size');
            }
            int rem = length;
            while (rem > 0) {
              final take = rem < _ioChunkSize ? rem : _ioChunkSize;
              final chunk = await reader.readExact(take);
              outSink.add(chunk);
              outHashSink.add(chunk);
              rem -= take;
              written += take;
            }
            break;

          case _opDiff:
            final off = await reader.readUvarint();
            final length = await reader.readUvarint();
            if (off < 0 || length < 0 || off > header.baseSize || length > header.baseSize - off) {
              throw const FormatException('DIFF record out of bounds');
            }
            if (length > header.targetSize - written) {
              throw const FormatException('DIFF record overflows target size');
            }
            await baseRaf.setPosition(off);
            int rem = length;
            while (rem > 0) {
              final take = rem < _ioChunkSize ? rem : _ioChunkSize;
              final baseChunk = await baseRaf.read(take);
              if (baseChunk.length != take) {
                throw const FormatException('Short read from base APK');
              }
              final diffChunk = await reader.readExact(take);
              final merged = Uint8List(take);
              for (int i = 0; i < take; i++) {
                merged[i] = (baseChunk[i] + diffChunk[i]) & 0xff;
              }
              outSink.add(merged);
              outHashSink.add(merged);
              rem -= take;
              written += take;
            }
            break;

          default:
            throw FormatException('Unknown LDP1 opcode: 0x${op.toRadixString(16)}');
        }
        if (onProgress != null && header.targetSize > 0) {
          onProgress(written / header.targetSize);
        }
      }

      // Exhaust stream so gzip verifies CRC32 and ISIZE trailer bytes.
      await reader.expectEof();

      await outSink.flush();
      outHashSink.close();

      if (written != header.targetSize) {
        throw FormatException(
          'Target size mismatch: got $written, expected ${header.targetSize}',
        );
      }
      final outHex = digestCapture.digest?.toString().toLowerCase() ?? '';
      if (outHex != header.targetSha256Hex) {
        throw const FormatException('Reconstructed target SHA-256 mismatch');
      }
      completed = true;
    } finally {
      await reader.cancel();
      await outSink.close();
      await baseRaf.close();
      if (!completed && await tmpOut.exists()) {
        await tmpOut.delete().catchError((_) => tmpOut);
      }
    }

    if (await outFile.exists()) {
      await outFile.delete();
    }
    await tmpOut.rename(outFile.path);
  }
}
