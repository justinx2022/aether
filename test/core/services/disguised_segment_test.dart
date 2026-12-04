import 'dart:typed_data';

import 'package:aether/core/services/disguised_segment.dart';
import 'package:flutter_test/flutter_test.dart';

const _png = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A];

Uint8List _ts(int packets) {
  final b = Uint8List(188 * packets);
  for (var p = 0; p < b.length; p += 188) {
    b[p] = 0x47;
  }
  return b;
}

Uint8List _box(String type, int size) {
  final b = Uint8List(size);
  b.buffer.asByteData().setUint32(0, size);
  b.setAll(4, type.codeUnits);
  return b;
}

/// A PNG laid out like a Polaris segment: IHDR, IDAT, a private tsDa chunk
/// holding [media], its CRC, then IEND.
Uint8List pngWrapped(List<int> media) {
  List<int> chunk(String type, List<int> data) {
    final len = Uint8List(4)..buffer.asByteData().setUint32(0, data.length);
    return [...len, ...type.codeUnits, ...data, 0xde, 0xad, 0xbe, 0xef];
  }

  return Uint8List.fromList([
    ..._png,
    ...chunk('IHDR', List<int>.filled(13, 1)),
    ...chunk('IDAT', List<int>.filled(11, 2)),
    ...chunk('tsDa', media).sublist(0, 8 + media.length + 4),
    0, 0, 0, 0, 0x49, 0x45, 0x4e, 0x44, 0xae, 0x42, 0x60, 0x82,
  ]);
}

Uint8List _header(List<int> signature, int length) =>
    Uint8List(length)..setAll(0, signature);

void main() {
  test('finds MPEG-TS behind a 64-byte fake PNG header', () {
    final seg = Uint8List.fromList([..._header(_png, 64), ..._ts(5)]);
    final found = findDisguisedPayload(seg);
    expect(found?.offset, 64);
    expect(found?.payload, DisguisedPayload.mpegTs);
    expect(found?.contentType, 'video/mp2t');
  });

  test('handles the exact header a Polaris segment carried (2026-12-02)', () {
    // The first 64 bytes of a real segment: a valid 1x1 PNG. MPEG-TS follows.
    const header = [
      0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, 0x00, 0x00, 0x00, 0x0d,
      0x49, 0x48, 0x44, 0x52, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
      0x08, 0x06, 0x00, 0x00, 0x00, 0x1f, 0x15, 0xc4, 0x89, 0x00, 0x00, 0x00,
      0x0b, 0x49, 0x44, 0x41, 0x54, 0x78, 0x9c, 0x63, 0x60, 0x00, 0x02, 0x00,
      0x00, 0x05, 0x00, 0x01, 0x7a, 0x5e, 0xab, 0x3f, 0x00, 0x2f, 0xa5, 0xf8,
      0x74, 0x73, 0x44, 0x61,
    ];
    // Its tsDa chunk declares 0x002fa5f8 bytes; this sample is shorter, so
    // only the start is checked here (the length is covered below).
    final seg = Uint8List.fromList([...header, ..._ts(90)]);
    expect(findDisguisedPayload(seg)?.offset, 64);
    expect(findDisguisedPayload(seg)?.payload, DisguisedPayload.mpegTs);
    expect(findDisguisedPayload(seg)?.length, 0x002fa5f8);
  });

  test('a PNG chunk wrapper gives the exact media length, trailer excluded',
      () {
    final ts = _ts(7);
    final seg = Uint8List.fromList([...pngWrapped(ts)]);
    final found = findDisguisedPayload(seg)!;
    expect(found.offset, 64);
    expect(found.length, ts.length);
    expect(seg.length - found.offset - found.length!, 16); // CRC + IEND
    expect(found.bodySize(seg.length), ts.length);
  });

  test('finds fMP4 behind JPEG and GIF headers', () {
    final jpeg = Uint8List.fromList([
      ..._header([0xFF, 0xD8, 0xFF, 0xE0], 40),
      ..._box('styp', 24),
      ..._box('moof', 64),
    ]);
    expect(findDisguisedPayload(jpeg)?.offset, 40);
    expect(findDisguisedPayload(jpeg)?.payload, DisguisedPayload.mp4);

    final gif = Uint8List.fromList([
      ..._header('GIF89a'.codeUnits, 30),
      ..._box('ftyp', 32),
    ]);
    expect(findDisguisedPayload(gif)?.offset, 30);
  });

  test('leaves plain segments and real images alone', () {
    expect(findDisguisedPayload(_ts(5)), isNull);
    expect(findDisguisedPayload(_box('styp', 24)), isNull);
    final realPng = Uint8List.fromList([
      ..._png,
      ...List<int>.generate(2000, (i) => (i * 13) % 71 + 1),
    ]);
    expect(findDisguisedPayload(realPng), isNull);
  });

  test('plain media served as an image is recognised at offset 0', () {
    // Nebula's segments: real fMP4 (styp first), served as image/jpeg.
    final fmp4 = Uint8List.fromList([..._box('styp', 24), ..._box('moof', 64)]);
    expect(findMediaInImageReply(fmp4)?.offset, 0);
    expect(findMediaInImageReply(fmp4)?.contentType, 'video/mp4');
    expect(findMediaInImageReply(_ts(4))?.payload, DisguisedPayload.mpegTs);
    final realJpeg = Uint8List.fromList([
      0xFF, 0xD8, 0xFF, 0xE0,
      ...List<int>.generate(300, (i) => i % 60 + 1),
    ]);
    expect(findMediaInImageReply(realJpeg), isNull);
  });

  test('a lone 0x47 inside the image header is not a TS run', () {
    final head = _header(_png, 64)..[20] = 0x47;
    final seg = Uint8List.fromList([...head, ..._ts(4)]);
    expect(findDisguisedPayload(seg)?.offset, 64);
  });

  group('ranges', () {
    test('request ranges shift past the wrapper', () {
      const open = DisguisedSegment(64, DisguisedPayload.mpegTs);
      expect(shiftRangeHeader('bytes=0-', open), 'bytes=64-');
      expect(shiftRangeHeader('bytes=1000-1999', open), 'bytes=1064-2063');
      expect(shiftRangeHeader('bytes=-500', open), isNull);
      expect(shiftRangeHeader('bytes=0-10,20-30', open), isNull);
      expect(shiftRangeHeader(null, open), isNull);
      // With a known length the upstream range stops before the trailer.
      const sized = DisguisedSegment(64, DisguisedPayload.mpegTs, length: 940);
      expect(shiftRangeHeader('bytes=0-', sized), 'bytes=64-1003');
      expect(shiftRangeHeader('bytes=188-99999', sized), 'bytes=252-1003');
    });

    test('reply ranges are shown in unwrapped positions', () {
      // Sniffed from byte 0: the wrapper is cut, the range starts at 0.
      final fromZero = clientContentRange(
        parseContentRange('bytes 0-3122759/3122760')!,
        const DisguisedSegment(64, DisguisedPayload.mpegTs),
      );
      expect(fromZero.toString(), 'bytes 0-3122695/3122696');
      expect(fromZero.length, 3122696);
      // A shifted request answered from upstream 1064.
      final resumed = clientContentRange(
        parseContentRange('bytes 1064-3122759/3122760')!,
        const DisguisedSegment(64, DisguisedPayload.mpegTs),
      );
      expect(resumed.toString(), 'bytes 1000-3122695/3122696');
      expect(parseContentRange('bytes 0-9/*')!.total, isNull);
      // The real Polaris file: 3122760 bytes, media 3122680 at 64.
      final real = clientContentRange(
        parseContentRange('bytes 0-3122759/3122760')!,
        const DisguisedSegment(64, DisguisedPayload.mpegTs, length: 3122680),
      );
      expect(real.toString(), 'bytes 0-3122679/3122680');
    });

    test('memory forgets the oldest URL first', () {
      final memory = DisguiseMemory(capacity: 2);
      const seg = DisguisedSegment(64, DisguisedPayload.mpegTs);
      memory
        ..remember('a', seg)
        ..remember('b', seg)
        ..remember('c', seg);
      expect(memory.lookup('a'), isNull);
      expect(memory.lookup('c')?.offset, 64);
    });
  });
}
