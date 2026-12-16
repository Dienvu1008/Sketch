import 'assets.dart';
import 'model.dart';

/// The persisted aggregate: metadata plus the scene. View state (zoom, pan, selection, tool) is deliberately absent.
class SketchDocument {
  SketchDocument({
    required this.id,
    this.title = '',
    this.description = '',
    required this.createdAt,
    required this.updatedAt,
    this.settings = const CanvasSettings(),
    required this.scene,
    this.metadata = const {},
    this.extra = const {},
    this.assets = AssetStore.empty,
  });

  /// Format version this build reads and writes natively.
  static const int currentFormatVersion = 1;

  final String id, title, description;
  final DateTime createdAt, updatedAt;
  final CanvasSettings settings;
  final Scene scene;

  /// Free-form JSON owned by the host application.
  final Map<String, Object?> metadata;

  /// Unknown top-level members kept so that data written by a newer minor revision is not lost on re-save.
  final Map<String, Object?> extra;

  /// Image bytes and their status (ADR-0013). Not part of the scene JSON: SKCH stores them as asset blocks, a host store
  /// keeps them elsewhere. Content-addressed, so undo and redo of image elements never need to touch it.
  final AssetStore assets;

  SketchDocument copyWith({String? title, String? description, DateTime? updatedAt, CanvasSettings? settings, Scene? scene, Map<String, Object?>? metadata, AssetStore? assets}) => SketchDocument(
        id: id,
        title: title ?? this.title,
        description: description ?? this.description,
        createdAt: createdAt,
        updatedAt: updatedAt ?? this.updatedAt,
        settings: settings ?? this.settings,
        scene: scene ?? this.scene,
        metadata: metadata ?? this.metadata,
        extra: extra,
        assets: assets ?? this.assets,
      );
}
