/// Finding the media inside a segment that a CDN serves dressed as an image.
///
/// Some hosts put a small fake image header (PNG, JPEG or GIF) in front of
/// each MPEG-TS or fragmented-MP4 segment and serve it as `image/png`. FFmpeg
/// trusts the signature, probes a still picture and never plays. This is not
/// encryption: the media bytes sit inside the file unchanged.
///
/// The Polaris host (JC2) builds a whole PNG: a 1x1 image, then a private
/// chunk (`tsDa`) whose data is the TS, then the chunk CRC and `IEND` - 16
/// bytes of trailer after the media. Where the wrapper is a PNG, the chunk's
/// own length says exactly where the media ends, so the trailer is never fed
/// to the demuxer.
library;

/// The kind of payload found behind the image header.
enum DisguisedPayload { mpegTs, mp4 }

/// Where the real payload starts and what it is.
class DisguisedSegment {
  const DisguisedSegment(this.offset, this.payload, {this.length});

  final int offset;
  final DisguisedPayload payload;

  /// Bytes of media from [offset], when the wrapper states it (a PNG chunk).
  /// Null means "to the end of the file".
  final int? length;

  /// Size of the unwrapped body, given the upstream file's size.
  int? bodySize(int? upstreamTotal) =>
      length ?? (upstreamTotal == null ? null : upstreamTotal - offset);

  String get contentType =>
      payload == DisguisedPayload.mpegTs ? 'video/mp2t' : 'video/mp4';
}

/// How many bytes of a segment are enough to decide. The headers seen so far
/// are 64 bytes; this leaves room for a real thumbnail in front.
const int kDisguiseSniffBytes = 16 * 1024;

const List<int> _png = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A];
const List<int> _jpeg = [0xFF, 0xD8, 0xFF];
const List<int> _gif = [0x47, 0x49, 0x46, 0x38]; // "GIF8"

const int _tsPacket = 188;
const int _tsSync = 0x47;

/// Box types a fragmented-MP4 segment or init section can open with.
const Set<String> _mp4Boxes = {
  'ftyp',
  'styp',
  'moof',
  'moov',
  'sidx',
  'emsg',
  'mdat',
  'prft',
};

bool _startsWith(List<int> bytes, List<int> prefix) {
  if (bytes.length < prefix.length) return false;
  for (var i = 0; i < prefix.length; i++) {
    if (bytes[i] != prefix[i]) return false;
  }
  return true;
}

/// Length of the image signature [head] starts with, or 0 if none.
int imageSignatureLength(List<int> head) {
  if (_startsWith(head, _png)) return _png.length;
  if (_startsWith(head, _gif)) return _gif.length;
  if (_startsWith(head, _jpeg)) return _jpeg.length;
  return 0;
}

/// Three sync bytes one packet apart, or as many as [head] still holds (at
/// least two), mark the start of an MPEG-TS run.
bool _isTsRun(List<int> head, int at) {
  var seen = 0;
  for (var p = at; p < head.length && seen < 3; p += _tsPacket) {
    if (head[p] != _tsSync) return false;
    seen++;
  }
  return seen >= 2;
}

bool _isMp4Box(List<int> head, int at) {
  if (at + 8 > head.length) return false;
  final size =
      (head[at] << 24) | (head[at + 1] << 16) | (head[at + 2] << 8) | head[at + 3];
  if (size != 1 && size < 8) return false; // 1 = 64-bit size follows
  final type = String.fromCharCodes(head.sublist(at + 4, at + 8));
  return _mp4Boxes.contains(type);
}

/// Like [findDisguisedPayload], but also recognises media that is only
/// mislabelled - a plain TS or fMP4 segment served as `image/jpeg` - and
/// reports it at offset 0, so the proxy can give it its real type.
DisguisedSegment? findMediaInImageReply(List<int> head) {
  final wrapped = findDisguisedPayload(head);
  if (wrapped != null) return wrapped;
  if (head.isNotEmpty && head[0] == _tsSync && _isTsRun(head, 0)) {
    return const DisguisedSegment(0, DisguisedPayload.mpegTs);
  }
  if (_isMp4Box(head, 0)) return const DisguisedSegment(0, DisguisedPayload.mp4);
  return null;
}

/// Where the media starts in a segment whose first bytes are [head], or null
/// when [head] does not open with an image signature or no media follows it
/// (a real image is passed on untouched).
DisguisedSegment? findDisguisedPayload(List<int> head) {
  final start = imageSignatureLength(head);
  if (start == 0) return null;
  if (start == _png.length) {
    final chunk = _mediaPngChunk(head);
    if (chunk != null) return chunk;
  }
  for (var i = start; i < head.length; i++) {
    if (head[i] == _tsSync && _isTsRun(head, i)) {
      return DisguisedSegment(i, DisguisedPayload.mpegTs);
    }
    if (_isMp4Box(head, i)) {
      return DisguisedSegment(i, DisguisedPayload.mp4);
    }
  }
  return null;
}

int _be32(List<int> b, int at) =>
    (b[at] << 24) | (b[at + 1] << 16) | (b[at + 2] << 8) | b[at + 3];

/// Walks the PNG chunk list for a chunk whose data is media.
DisguisedSegment? _mediaPngChunk(List<int> head) {
  var pos = _png.length;
  while (pos + 8 <= head.length) {
    final len = _be32(head, pos);
    final data = pos + 8;
    if (len < 0 || data > head.length) return null;
    if (data < head.length) {
      if (head[data] == _tsSync && _isTsRun(head, data)) {
        return DisguisedSegment(data, DisguisedPayload.mpegTs, length: len);
      }
      if (_isMp4Box(head, data)) {
        return DisguisedSegment(data, DisguisedPayload.mp4, length: len);
      }
    }
    pos = data + len + 4; // data + CRC
  }
  return null;
}

/// A `Range: bytes=a-b` request (b open when null). Multi-range and suffix
/// forms (`bytes=-500`) are not parsed: the proxy passes those on untouched.
class RequestedRange {
  const RequestedRange(this.start, this.end);
  final int start;
  final int? end;
}

RequestedRange? parseRangeHeader(String? value) {
  if (value == null) return null;
  final m = RegExp(r'^\s*bytes=(\d+)-(\d*)\s*$').firstMatch(value);
  if (m == null) return null;
  final start = int.parse(m.group(1)!);
  final end = m.group(2)!.isEmpty ? null : int.parse(m.group(2)!);
  if (end != null && end < start) return null;
  return RequestedRange(start, end);
}

/// A `Content-Range: bytes s-e/T` reply header (T null when `*`).
class ContentRange {
  const ContentRange(this.start, this.end, this.total);
  final int start;
  final int end;
  final int? total;

  int get length => end - start + 1;

  @override
  String toString() => 'bytes $start-$end/${total ?? '*'}';
}

ContentRange? parseContentRange(String? value) {
  if (value == null) return null;
  final m = RegExp(r'^\s*bytes\s+(\d+)-(\d+)/(\d+|\*)\s*$').firstMatch(value);
  if (m == null) return null;
  final total = m.group(3) == '*' ? null : int.parse(m.group(3)!);
  return ContentRange(int.parse(m.group(1)!), int.parse(m.group(2)!), total);
}

/// The upstream `Range` for a client asking for [client] bytes of a segment
/// whose media starts [offset] bytes into the upstream file. The player only
/// ever sees the unwrapped body, so its byte 0 is upstream byte [offset].
String? shiftRangeHeader(String? client, DisguisedSegment segment) {
  final r = parseRangeHeader(client);
  if (r == null) return null;
  final offset = segment.offset;
  final length = segment.length;
  if (length != null && r.start >= length) return null;
  var end = r.end;
  if (length != null) end = end == null || end >= length ? length - 1 : end;
  return 'bytes=${r.start + offset}-${end == null ? '' : end + offset}';
}

/// The reply range the player should see for an upstream [upstream] range of
/// a segment wrapped by [offset] bytes. A range starting inside the wrapper
/// (only ever 0, the sniffed case) starts at 0 once the wrapper is cut.
ContentRange clientContentRange(
  ContentRange upstream,
  DisguisedSegment segment,
) {
  final offset = segment.offset;
  final start = upstream.start >= offset ? upstream.start - offset : 0;
  final total = segment.bodySize(upstream.total);
  var end = upstream.end - offset;
  if (total != null && end > total - 1) end = total - 1;
  return ContentRange(start, end, total);
}

/// What the proxy has learnt about which URLs are wrapped, so a later ranged
/// request for the same segment (a reconnect mid-segment, a seek) can be
/// translated before it goes upstream. Bounded; oldest entries go first.
class DisguiseMemory {
  DisguiseMemory({this.capacity = 2048});
  final int capacity;
  final Map<String, DisguisedSegment> _byUrl = <String, DisguisedSegment>{};

  DisguisedSegment? lookup(String url) => _byUrl[url];

  void remember(String url, DisguisedSegment segment) {
    _byUrl.remove(url);
    _byUrl[url] = segment;
    while (_byUrl.length > capacity) {
      _byUrl.remove(_byUrl.keys.first);
    }
  }
}
