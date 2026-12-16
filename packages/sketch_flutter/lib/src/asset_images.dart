import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:sketch_engine/sketch_engine.dart' as se;

import 'flutter_sink.dart';
import 'l10n/sketch_localizations.dart';

/// Optional second interface of a [SketchImageResolver]: what a placeholder should say when no image can be drawn.
abstract interface class SketchImageStatus {
  /// A short label for the placeholder of [asset] (for example "Image missing"), or null while it is still loading.
  String? placeholderLabel(se.AssetRef asset);
}

/// Decodes image assets of a document for display, with bounded memory (ADR-0013).
///
/// - Decoding is asynchronous and happens once per asset; until it is done a placeholder is drawn and [onDecoded] is
///   called when the image becomes available (the editor then repaints and recaptures its cache).
/// - Images are decoded at most [maxDecodeSide] pixels on their longer side, keeping the aspect ratio, so one image
///   costs at most `maxDecodeSide^2 x 4` bytes however large the original is. The original bytes are never changed.
/// - Decoded images are kept within [maxBytes] (least recently used are disposed first) and decoded again when
///   needed.
/// - Missing and damaged assets are never decoded; their placeholder says why. Bytes that fail to decode are reported
///   the same way, and the document is not changed.
class AssetImageCache implements SketchImageResolver, SketchImageStatus {
  AssetImageCache(this.assets, {this.maxDecodeSide = 2048, this.maxBytes = 192 * 1024 * 1024, this.onDecoded});

  /// The current asset store (read on every request, so the cache follows the document).
  se.AssetStore Function() assets;
  final int maxDecodeSide;
  final int maxBytes;
  void Function()? onDecoded;

  final Map<String, ui.Image> _images = {};
  final Map<String, int> _lastUse = {};
  final Map<String, Future<void>> _pending = {};
  final Map<String, String> _failed = {};
  int _clock = 0;
  int decodes = 0, evictions = 0;
  bool _disposed = false;

  /// Bytes held by decoded images.
  int get bytes => _images.values.fold(0, (s, i) => s + i.width * i.height * 4);
  int get decodedCount => _images.length;

  /// Why [id] cannot be shown (missing, damaged, undecodable), or null.
  ImagePlaceholderReason? problemFor(String id) {
    final a = assets()[id];
    if (a == null || a.status == se.AssetStatus.missing) return ImagePlaceholderReason.missing;
    if (a.status == se.AssetStatus.damaged) return ImagePlaceholderReason.damaged;
    return _failed[id] == null ? null : ImagePlaceholderReason.unreadable;
  }

  /// The strings of the placeholder labels (set by the editor from its widget tree; English by default).
  SketchLocalizations localizations = const SketchLocalizationsEn();

  @override
  String? placeholderLabel(se.AssetRef asset) {
    final r = problemFor(asset.id);
    return r == null ? null : localizations.imagePlaceholder(r);
  }

  @override
  ui.Image? imageFor(se.AssetRef asset) {
    final img = _images[asset.id];
    if (img != null) {
      _lastUse[asset.id] = ++_clock;
      return img;
    }
    final a = assets()[asset.id];
    if (a == null || !a.usable || _failed.containsKey(asset.id) || _pending.containsKey(asset.id)) return null;
    unawaited(_pending[asset.id] = _decode(a));
    return null;
  }

  /// Decodes every usable asset of [ids] now (for exports, which cannot wait for a repaint).
  Future<void> preload(Iterable<String> ids) async {
    for (final id in ids) {
      final a = assets()[id];
      if (a == null || !a.usable || _images.containsKey(id) || _failed.containsKey(id)) continue;
      await (_pending[id] ??= _decode(a));
    }
  }

  Future<void> _decode(se.StoredAsset a) async {
    final id = a.ref.id;
    try {
      final w = a.ref.pixelWidth, h = a.ref.pixelHeight;
      final k = math.max(w, h) > maxDecodeSide ? maxDecodeSide / math.max(w, h) : 1.0;
      final codec = await ui.instantiateImageCodec(a.bytes!, targetWidth: k < 1 ? math.max(1, (w * k).round()) : null, targetHeight: k < 1 ? math.max(1, (h * k).round()) : null);
      final frame = await codec.getNextFrame();
      codec.dispose();
      if (_disposed) {
        frame.image.dispose();
        return;
      }
      _images[id] = frame.image;
      _lastUse[id] = ++_clock;
      decodes++;
      _evict(keep: id);
      onDecoded?.call();
    } catch (e) {
      _failed[id] = '$e';
      onDecoded?.call();
    } finally {
      _pending.remove(id);
    }
  }

  void _evict({String? keep}) {
    while (bytes > maxBytes && _images.length > 1) {
      final victim = (_lastUse.entries.where((e) => e.key != keep && _images.containsKey(e.key)).toList()..sort((a, b) => a.value.compareTo(b.value))).firstOrNull?.key;
      if (victim == null) return;
      _images.remove(victim)?.dispose();
      _lastUse.remove(victim);
      evictions++;
    }
  }

  /// Forgets everything (a new document was loaded).
  void clear() {
    for (final i in _images.values) {
      i.dispose();
    }
    _images.clear();
    _lastUse.clear();
    _failed.clear();
  }

  void dispose() {
    _disposed = true;
    clear();
  }
}
