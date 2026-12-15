import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:sketch_engine/sketch_engine.dart';
import 'package:test/test.dart';

bool axisAligned(List<(double, double)> p) {
  for (var i = 1; i < p.length; i++) {
    if (p[i].$1 != p[i - 1].$1 && p[i].$2 != p[i - 1].$2) return false;
  }
  return true;
}

void main() {
  group('orthogonal routing (S4-0 spike)', () {
    test('every side combination: axis-aligned, exact end points, leaves and enters perpendicular to the side', () {
      final rng = math.Random(4);
      const sides = [AnchorSide.top, AnchorSide.right, AnchorSide.bottom, AnchorSide.left, AnchorSide.none];
      for (var trial = 0; trial < 400; trial++) {
        final a = RouteEnd(rng.nextDouble() * 400, rng.nextDouble() * 400, sides[trial % 5]);
        final b = RouteEnd(rng.nextDouble() * 400, rng.nextDouble() * 400, sides[(trial ~/ 5) % 5]);
        final r = routeOrthogonal(a, b);
        expect(r.first, (a.x, a.y));
        expect(r.last, (b.x, b.y));
        expect(axisAligned(r), isTrue, reason: 'trial $trial $r');
        expect(r.length, lessThanOrEqualTo(6));
        if (a.side != AnchorSide.none) {
          final (dx, dy) = a.outward;
          final s = (r[1].$1 - r[0].$1, r[1].$2 - r[0].$2);
          expect(s.$1 * dx + s.$2 * dy, greaterThan(0), reason: 'first segment goes outward, trial $trial');
        }
        if (b.side != AnchorSide.none) {
          final (dx, dy) = b.outward;
          final n = r.length;
          final s = (r[n - 2].$1 - r[n - 1].$1, r[n - 2].$2 - r[n - 1].$2);
          expect(s.$1 * dx + s.$2 * dy, greaterThan(0), reason: 'last segment arrives from outside, trial $trial');
        }
        expect(routeOrthogonal(a, b), r, reason: 'deterministic');
      }
    });

    test('typical shapes: right-to-left side by side is a Z; right-to-top is an L', () {
      final z = routeOrthogonal(const RouteEnd(100, 50, AnchorSide.right), const RouteEnd(300, 150, AnchorSide.left));
      expect(z, [(100.0, 50.0), (200.0, 50.0), (200.0, 150.0), (300.0, 150.0)], reason: 'stub points merge into the straight runs');
      final l = routeOrthogonal(const RouteEnd(100, 50, AnchorSide.right), const RouteEnd(300, 200, AnchorSide.top));
      expect(l.length, 3, reason: 'one bend after collinear points are merged: $l');
    });

    test('straight route and label position', () {
      final s = routeStraight(const RouteEnd(0, 0), const RouteEnd(100, 0), waypoints: const [(50, 50)]);
      expect(s, [(0.0, 0.0), (50.0, 50.0), (100.0, 0.0)]);
      final mid = pointAlong(const [(0.0, 0.0), (100.0, 0.0), (100.0, 100.0)], 0.5);
      expect(mid, (100.0, 0.0));
      expect(polylineLength(const [(0.0, 0.0), (3.0, 4.0)]), 5);
    });
  });

  group('SHA-256 (pure Dart)', () {
    test('standard test vectors', () {
      expect(sha256Hex(Uint8List(0)), 'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855');
      expect(sha256Hex(Uint8List.fromList(utf8.encode('abc'))), 'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad');
      expect(sha256Hex(Uint8List.fromList(utf8.encode('abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq'))), '248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1');
      expect(sha256Hex(Uint8List.fromList(List.filled(1000000, 0x61))), 'cdc76e5c9914fb9281a1c7e284d73e67f1809a48a497200e046d39ccc7112cd0');
    });

    test('padding boundaries 55, 56, 63, 64 bytes differ and are stable', () {
      final seen = <String>{};
      for (final n in [55, 56, 57, 63, 64, 65]) {
        final h = sha256Hex(Uint8List(n));
        expect(h.length, 64);
        expect(seen.add(h), isTrue);
      }
    });
  });

  group('image sniffing', () {
    test('recognizes PNG, JPEG, WebP, GIF by magic bytes; rejects others', () {
      expect(sniffImageMime(Uint8List.fromList([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0])), 'image/png');
      expect(sniffImageMime(Uint8List.fromList([0xFF, 0xD8, 0xFF, 0xE0])), 'image/jpeg');
      expect(sniffImageMime(Uint8List.fromList(utf8.encode('RIFF\x00\x00\x00\x00WEBPVP8 '))), 'image/webp');
      expect(sniffImageMime(Uint8List.fromList(utf8.encode('GIF89a...'))), 'image/gif');
      expect(sniffImageMime(Uint8List.fromList(utf8.encode('<svg xmlns='))), isNull);
      expect(sniffImageMime(Uint8List(2)), isNull);
    });
  });
}
