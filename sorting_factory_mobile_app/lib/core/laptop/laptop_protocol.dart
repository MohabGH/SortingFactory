import 'dart:convert';

import 'package:flutter/material.dart';

import '../robot/sort_item.dart';

/// The three AI classification modes selectable on the Monitoring Phone.
///
/// Selecting a mode instructs the Laptop to activate the matching AI model.
enum AutoClassificationMode {
  shape(
    wireKey: 'shape',
    title: 'Shape Mode',
    shortLabel: 'Shape',
    description: 'AI classifies Square (Bin 1), Triangle (Bin 2) or Circle (Bin 3).',
    category: SortCategory.shape,
    icon: Icons.category_outlined,
    selectedIcon: Icons.category_rounded,
  ),
  color(
    wireKey: 'color',
    title: 'Color Mode',
    shortLabel: 'Color',
    description: 'AI classifies Red (Bin 1), Blue (Bin 2) or Green (Bin 3).',
    category: SortCategory.color,
    icon: Icons.palette_outlined,
    selectedIcon: Icons.palette_rounded,
  ),
  material(
    wireKey: 'material',
    title: 'Material Mode',
    shortLabel: 'Material',
    description: 'AI classifies Paper (Bin 1), Plastic (Bin 2) or Metal (Bin 3).',
    category: SortCategory.material,
    icon: Icons.recycling_outlined,
    selectedIcon: Icons.recycling_rounded,
  );

  const AutoClassificationMode({
    required this.wireKey,
    required this.title,
    required this.shortLabel,
    required this.description,
    required this.category,
    required this.icon,
    required this.selectedIcon,
  });

  final String wireKey;
  final String title;
  final String shortLabel;
  final String description;
  final SortCategory category;
  final IconData icon;
  final IconData selectedIcon;

  List<SortItem> get allowedItems => SortItem.of(category);

  bool acceptsItem(SortItem item) => item.category == category;

  static AutoClassificationMode? fromWire(String? raw) {
    if (raw == null) return null;
    final clean = raw.trim().toLowerCase();
    return switch (clean) {
      'shape' || 'shapes' => AutoClassificationMode.shape,
      'color' || 'colors' || 'colour' => AutoClassificationMode.color,
      'material' || 'materials' => AutoClassificationMode.material,
      _ => null,
    };
  }
}

/// Grid coordinate of a detected object relative to the red middle square `(0, 0)`.
@immutable
class GridCoordinate {
  const GridCoordinate({required this.x, required this.y});

  final num x;
  final num y;

  static String _fmt(num value) =>
      value is int || value == value.roundToDouble()
          ? '${value.round()}'
          : value.toStringAsFixed(2);

  String get display => '(${_fmt(x)}, ${_fmt(y)})';

  Map<String, num> toJson() => {'x': x, 'y': y};

  @override
  bool operator ==(Object other) =>
      other is GridCoordinate && other.x == x && other.y == y;

  @override
  int get hashCode => Object.hash(x, y);

  @override
  String toString() => display;
}

/// Parsed classification packet sent by the Laptop AI to the Monitoring Phone.
@immutable
class LaptopClassificationResult {
  const LaptopClassificationResult({
    required this.item,
    this.coordinate,
    this.confidence,
    required this.rawPayload,
  });

  final SortItem item;
  final GridCoordinate? coordinate;

  /// Confidence normalized to `0.0–1.0` when reported by the laptop.
  final double? confidence;
  final String rawPayload;
}

/// Reported lifecycle state of the Laptop AI service.
enum LaptopRemoteState {
  unknown('Connected'),
  waiting('Waiting mode'),
  modelReady('Model active'),
  error('Model error');

  const LaptopRemoteState(this.label);

  final String label;
}

/// Structured representation of a message received from the Laptop over Wi-Fi.
@immutable
sealed class LaptopInboundEvent {
  const LaptopInboundEvent();
}

final class LaptopStatusEvent extends LaptopInboundEvent {
  const LaptopStatusEvent({
    required this.state,
    this.mode,
    this.message,
  });

  final LaptopRemoteState state;
  final AutoClassificationMode? mode;
  final String? message;
}

final class LaptopClassificationEvent extends LaptopInboundEvent {
  const LaptopClassificationEvent(this.result);

  final LaptopClassificationResult result;
}

final class LaptopUnknownEvent extends LaptopInboundEvent {
  const LaptopUnknownEvent(this.raw);

  final String raw;
}

/// Wire protocol spoken over Wi-Fi between the **Monitoring Phone** and the
/// **AI Laptop**.
///
/// Outbound messages from the phone use compact JSON lines; inbound parsing
/// accepts both JSON objects and simple colon/comma-delimited text lines.
abstract final class LaptopProtocol {
  static const int defaultPort = 8765;
  static const String defaultPath = '/ws';

  /// Signal sent when the user selects Shape, Color, or Material mode.
  static String encodeSelectMode(AutoClassificationMode mode) => jsonEncode({
    'type': 'select_mode',
    'mode': mode.wireKey,
  });

  /// Signal sent when the user exits the active automatic mode so the laptop
  /// stops the model and returns to waiting mode.
  static String encodeStopMode() => jsonEncode({
    'type': 'stop_mode',
    'state': 'waiting',
  });

  /// Signal #2 sent right after the phone commands the ESP32 to start sorting.
  static String encodeSortStarted(
    SortItem item, {
    required AutoClassificationMode mode,
    GridCoordinate? coordinate,
  }) => jsonEncode({
    'type': 'sort_started',
    'mode': mode.wireKey,
    'code': item.code,
    'item': item.label.toLowerCase(),
    'bin': item.bin,
    if (coordinate != null) 'coordinate': coordinate.toJson(),
  });

  /// Signal sent when the ESP32 notifies `SORT_DONE` to the phone.
  static String encodeSortFinished(
    SortItem? item, {
    AutoClassificationMode? mode,
    String espStatus = 'SORT_DONE',
  }) => jsonEncode({
    'type': 'sort_finished',
    'status': espStatus,
    if (mode != null) 'mode': mode.wireKey,
    if (item != null) 'code': item.code,
    if (item != null) 'item': item.label.toLowerCase(),
    if (item != null) 'bin': item.bin,
  });

  /// Parses an incoming WebSocket message (JSON or plain text) from the laptop.
  static LaptopInboundEvent parseInbound(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return LaptopUnknownEvent(raw);

    if (trimmed.startsWith('{') && trimmed.endsWith('}')) {
      final parsedJson = _tryParseJsonMap(trimmed);
      if (parsedJson != null) {
        return _parseJsonObject(parsedJson, trimmed);
      }
    }
    return _parsePlainText(trimmed);
  }

  static Map<String, Object?>? _tryParseJsonMap(String text) {
    try {
      final decoded = jsonDecode(text);
      if (decoded is Map<String, Object?>) return decoded;
      if (decoded is Map) {
        return decoded.map((k, v) => MapEntry('$k', v));
      }
    } catch (_) {}
    return null;
  }

  static LaptopInboundEvent _parseJsonObject(
    Map<String, Object?> map,
    String raw,
  ) {
    final type = (map['type'] ?? map['event'] ?? '').toString().toLowerCase();
    final state = (map['state'] ?? map['status'] ?? '').toString().toLowerCase();

    if (type == 'error' || state == 'error') {
      return LaptopStatusEvent(
        state: LaptopRemoteState.error,
        mode: AutoClassificationMode.fromWire(map['mode']?.toString()),
        message: (map['message'] ?? map['detail'] ?? 'Laptop reported an error')
            .toString(),
      );
    }

    if (type == 'waiting' || state == 'waiting' || state == 'idle') {
      return LaptopStatusEvent(
        state: LaptopRemoteState.waiting,
        message: map['message']?.toString(),
      );
    }

    if (type == 'model_ready' ||
        type == 'ready' ||
        state == 'model_ready' ||
        state == 'ready') {
      return LaptopStatusEvent(
        state: LaptopRemoteState.modelReady,
        mode: AutoClassificationMode.fromWire(map['mode']?.toString()),
        message: map['message']?.toString(),
      );
    }

    final itemToken =
        map['code'] ??
        map['item'] ??
        map['class'] ??
        map['label'] ??
        map['result'] ??
        map['object'] ??
        map['prediction'];
    final resolvedItem = resolveSortItem(itemToken?.toString());
    if (resolvedItem != null) {
      return LaptopClassificationEvent(
        LaptopClassificationResult(
          item: resolvedItem,
          coordinate: _extractCoordinateFromMap(map),
          confidence: _extractConfidence(map),
          rawPayload: raw,
        ),
      );
    }

    if (type == 'status') {
      return LaptopStatusEvent(
        state: LaptopRemoteState.unknown,
        mode: AutoClassificationMode.fromWire(map['mode']?.toString()),
        message: map['message']?.toString(),
      );
    }

    return LaptopUnknownEvent(raw);
  }

  static GridCoordinate? _extractCoordinateFromMap(Map<String, Object?> map) {
    final direct = _pairFromNumbers(
      map['x'] ?? map['grid_x'] ?? map['col'],
      map['y'] ?? map['grid_y'] ?? map['row'],
    );
    if (direct != null) return direct;

    final nested = map['coordinate'] ?? map['coord'] ?? map['position'] ?? map['grid'];
    if (nested is Map) {
      return _pairFromNumbers(
        nested['x'] ?? nested['grid_x'] ?? nested['col'],
        nested['y'] ?? nested['grid_y'] ?? nested['row'],
      );
    }
    if (nested is List && nested.length >= 2) {
      return _pairFromNumbers(nested[0], nested[1]);
    }
    return null;
  }

  static GridCoordinate? _pairFromNumbers(Object? rawX, Object? rawY) {
    final x = _asNum(rawX);
    final y = _asNum(rawY);
    if (x == null || y == null) return null;
    return GridCoordinate(x: x, y: y);
  }

  static num? _asNum(Object? value) {
    if (value is num) return value;
    if (value is String) return num.tryParse(value.trim());
    return null;
  }

  static double? _extractConfidence(Map<String, Object?> map) {
    final raw = _asNum(map['confidence'] ?? map['score'] ?? map['probability']);
    if (raw == null) return null;
    final val = raw.toDouble();
    return val > 1.0 ? (val / 100.0).clamp(0.0, 1.0) : val.clamp(0.0, 1.0);
  }

  static LaptopInboundEvent _parsePlainText(String text) {
    final upper = text.toUpperCase();
    if (upper == 'WAITING' || upper == 'STATE:WAITING' || upper == 'IDLE') {
      return const LaptopStatusEvent(state: LaptopRemoteState.waiting);
    }
    if (upper == 'READY' ||
        upper == 'MODEL_READY' ||
        upper.startsWith('MODEL_READY:') ||
        upper.startsWith('READY:')) {
      final parts = text.split(':');
      return LaptopStatusEvent(
        state: LaptopRemoteState.modelReady,
        mode: parts.length > 1 ? AutoClassificationMode.fromWire(parts[1]) : null,
      );
    }
    if (upper.startsWith('ERROR:')) {
      return LaptopStatusEvent(
        state: LaptopRemoteState.error,
        message: text.substring(6).trim(),
      );
    }

    // Strip optional prefix such as `RESULT:`, `DETECTED:`, `CLASS:`, `SORT:`.
    var body = text;
    for (final prefix in ['RESULT:', 'DETECTED:', 'CLASS:', 'CLASSIFICATION:', 'OBJECT:']) {
      if (upper.startsWith(prefix)) {
        body = text.substring(prefix.length).trim();
        break;
      }
    }

    final cleaned = body
        .replaceAll('(', ',')
        .replaceAll(')', '')
        .replaceAll(';', ',');
    final tokens = cleaned
        .split(',')
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty)
        .toList();
    if (tokens.isEmpty) return LaptopUnknownEvent(text);

    final item = resolveSortItem(tokens.first);
    if (item == null) return LaptopUnknownEvent(text);

    GridCoordinate? coord;
    if (tokens.length >= 3) {
      final x = _parseNamedNumber(tokens[1]);
      final y = _parseNamedNumber(tokens[2]);
      if (x != null && y != null) {
        coord = GridCoordinate(x: x, y: y);
      }
    }
    return LaptopClassificationEvent(
      LaptopClassificationResult(
        item: item,
        coordinate: coord,
        rawPayload: text,
      ),
    );
  }

  static num? _parseNamedNumber(String token) {
    final eq = token.indexOf('=');
    final digits = eq >= 0 ? token.substring(eq + 1).trim() : token;
    return num.tryParse(digits);
  }

  /// Resolves a single-letter ESP32 code or human class name into a [SortItem].
  static SortItem? resolveSortItem(String? raw) {
    if (raw == null) return null;
    final clean = raw.trim();
    if (clean.isEmpty) return null;

    final byCode = SortItem.fromCode(clean);
    if (byCode != null) return byCode;

    return switch (clean.toLowerCase()) {
      'red' => SortItem.red,
      'blue' => SortItem.blue,
      'green' => SortItem.green,
      'square' || 'rect' || 'rectangle' => SortItem.square,
      'triangle' || 'tri' => SortItem.triangle,
      'circle' || 'round' => SortItem.circle,
      'paper' || 'cardboard' => SortItem.paper,
      'plastic' => SortItem.plastic,
      'metal' ||
      'metallic' ||
      'steel' ||
      'aluminum' ||
      'aluminium' ||
      'iron' ||
      'tin' ||
      'can' => SortItem.metal,
      _ => null,
    };
  }
}
