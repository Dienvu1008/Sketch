import 'dart:math' as math;

enum BrushType { pen, pencil, basic, highlighter }

enum SmoothingStrategy {
  /// Raw positions are used as captured (render-time midpoint curves only).
  none,

  /// A 1-2-1 kernel over positions. Rounds every turn, corners included. Kept for comparison.
  uniform,

  /// Splits the stroke at detected corners and smooths each part separately with fixed end points.
  cornerPreserving,
}

/// Render-time smoothing. Never applied to stored samples.
class SmoothingConfig {
  const SmoothingConfig({
    this.strategy = SmoothingStrategy.cornerPreserving,
    this.passes = 2,
    this.cornerAngleDegrees = 55,
    this.cornerWindowFactor = 1.5,
    this.minSpacingFactor = 0.2,
  });

  final SmoothingStrategy strategy;

  /// Number of 1-2-1 passes.
  final int passes;

  /// A turn of at least this many degrees (measured over [cornerWindowFactor] x brush width of path length on each
  /// side) is a corner.
  final double cornerAngleDegrees;
  final double cornerWindowFactor;

  /// Samples closer than `width * factor` to the previous kept sample are skipped for rendering only.
  final double minSpacingFactor;

  Map<String, Object?> toJson() => {
        'strategy': strategy.name,
        'passes': passes,
        'cornerAngle': cornerAngleDegrees,
        'cornerWindow': cornerWindowFactor,
        'minSpacing': minSpacingFactor,
      };

  static SmoothingConfig fromJson(Map<String, Object?> m) => SmoothingConfig(
        strategy: SmoothingStrategy.values.byName(m['strategy'] as String),
        passes: (m['passes'] as num).toInt(),
        cornerAngleDegrees: (m['cornerAngle'] as num).toDouble(),
        cornerWindowFactor: (m['cornerWindow'] as num).toDouble(),
        minSpacingFactor: (m['minSpacing'] as num).toDouble(),
      );

  @override
  bool operator ==(Object other) =>
      other is SmoothingConfig &&
      other.strategy == strategy &&
      other.passes == passes &&
      other.cornerAngleDegrees == cornerAngleDegrees &&
      other.cornerWindowFactor == cornerWindowFactor &&
      other.minSpacingFactor == minSpacingFactor;

  @override
  int get hashCode => Object.hash(strategy, passes, cornerAngleDegrees, cornerWindowFactor, minSpacingFactor);
}

/// Maps normalized pressure (0..1) to the effective pressure that drives the stroke width.
/// Device dependent, so it is configuration, not data: stored samples are never altered.
class PressureResponse {
  const PressureResponse({this.gamma = 1.0});

  /// 1 is linear. Above 1 needs more force for a wide line; below 1 widens sooner.
  final double gamma;

  double apply(double p) {
    final c = p < 0 ? 0.0 : (p > 1 ? 1.0 : p);
    return gamma == 1.0 ? c : math.pow(c, gamma).toDouble();
  }

  @override
  bool operator ==(Object other) => other is PressureResponse && other.gamma == gamma;

  @override
  int get hashCode => gamma.hashCode;
}

enum MissingPressureMode {
  /// Use [BrushConfig.missingPressureValue] for every sample.
  constant,

  /// Slower movement gives a wider line (a render heuristic).
  speed,
}

/// Everything needed, together with the stored samples, to reproduce a stroke's outline deterministically.
class BrushConfig {
  const BrushConfig({
    this.type = BrushType.pen,
    this.width = 4,
    this.thinning = 0.6,
    this.pressureResponse = const PressureResponse(),
    this.missingPressure = MissingPressureMode.speed,
    this.missingPressureValue = 0.6,
    this.smoothing = const SmoothingConfig(),
    this.taperStart = 0,
    this.taperEnd = 0,
  });

  factory BrushConfig.forType(BrushType type, {double width = 4}) => switch (type) {
        BrushType.pen => BrushConfig(type: type, width: width),
        BrushType.pencil => BrushConfig(type: type, width: width, thinning: 0.35, smoothing: const SmoothingConfig(passes: 1)),
        BrushType.basic => BrushConfig(type: type, width: width, thinning: 0, missingPressure: MissingPressureMode.constant),
        BrushType.highlighter => BrushConfig(type: type, width: width * 3, thinning: 0, missingPressure: MissingPressureMode.constant),
      };

  final BrushType type;

  /// Nominal width in document units (before pressure).
  final double width;

  /// 0: width ignores pressure. 0.6: radius runs from 40 % to 100 % of width/2.
  final double thinning;
  final PressureResponse pressureResponse;
  final MissingPressureMode missingPressure;
  final double missingPressureValue;
  final SmoothingConfig smoothing;
  final double taperStart, taperEnd;

  BrushConfig copyWith({double? width, SmoothingConfig? smoothing, double? thinning, PressureResponse? pressureResponse, double? taperStart, double? taperEnd}) =>
      BrushConfig(
        type: type,
        width: width ?? this.width,
        thinning: thinning ?? this.thinning,
        pressureResponse: pressureResponse ?? this.pressureResponse,
        missingPressure: missingPressure,
        missingPressureValue: missingPressureValue,
        smoothing: smoothing ?? this.smoothing,
        taperStart: taperStart ?? this.taperStart,
        taperEnd: taperEnd ?? this.taperEnd,
      );

  Map<String, Object?> toJson() => {
        'type': type.name,
        'width': width,
        'thinning': thinning,
        'gamma': pressureResponse.gamma,
        'missing': missingPressure.name,
        'missingValue': missingPressureValue,
        'smoothing': smoothing.toJson(),
        'taperStart': taperStart,
        'taperEnd': taperEnd,
      };

  static BrushConfig fromJson(Map<String, Object?> m) => BrushConfig(
        type: BrushType.values.byName(m['type'] as String),
        width: (m['width'] as num).toDouble(),
        thinning: (m['thinning'] as num).toDouble(),
        pressureResponse: PressureResponse(gamma: (m['gamma'] as num).toDouble()),
        missingPressure: MissingPressureMode.values.byName(m['missing'] as String),
        missingPressureValue: (m['missingValue'] as num).toDouble(),
        smoothing: SmoothingConfig.fromJson(m['smoothing'] as Map<String, Object?>),
        taperStart: (m['taperStart'] as num).toDouble(),
        taperEnd: (m['taperEnd'] as num).toDouble(),
      );

  @override
  bool operator ==(Object other) =>
      other is BrushConfig &&
      other.type == type &&
      other.width == width &&
      other.thinning == thinning &&
      other.pressureResponse == pressureResponse &&
      other.missingPressure == missingPressure &&
      other.missingPressureValue == missingPressureValue &&
      other.smoothing == smoothing &&
      other.taperStart == taperStart &&
      other.taperEnd == taperEnd;

  @override
  int get hashCode => Object.hash(type, width, thinning, pressureResponse, missingPressure, missingPressureValue, smoothing, taperStart, taperEnd);
}
