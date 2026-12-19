import 'dart:math' as math;
import 'dart:typed_data';

/// Precomputed square-grid lines and center reference square for a frame of
/// size `[width] × [height]`.
///
/// Every cell is a true 1:1 square (`cellSize × cellSize`) anchored symmetrically
/// around the image midpoint so the middle square `(0, 0)` always sits dead
/// center regardless of aspect ratio.
class CameraGridLayout {
  const CameraGridLayout({
    required this.width,
    required this.height,
    required this.divisions,
    required this.cellSize,
    required this.centerLeft,
    required this.centerTop,
    required this.centerRight,
    required this.centerBottom,
    required this.verticalLines,
    required this.horizontalLines,
  });

  factory CameraGridLayout.compute({
    required int width,
    required int height,
    required int divisions,
  }) {
    final safeDiv = _normalizeOddDivisions(divisions);
    final shortSide = math.min(width, height);
    final cellSize = math.max(4, shortSide ~/ safeDiv);

    final cx = width ~/ 2;
    final cy = height ~/ 2;

    final cLeft = (cx - (cellSize ~/ 2)).clamp(0, math.max(0, width - 1)).toInt();
    final cTop = (cy - (cellSize ~/ 2)).clamp(0, math.max(0, height - 1)).toInt();
    final cRight = (cLeft + cellSize).clamp(0, math.max(0, width - 1)).toInt();
    final cBottom = (cTop + cellSize).clamp(0, math.max(0, height - 1)).toInt();

    final xs = <int>[];
    for (var x = cLeft; x >= 0; x -= cellSize) {
      xs.add(x);
    }
    for (var x = cLeft + cellSize; x < width; x += cellSize) {
      xs.add(x);
    }
    xs.sort();

    final ys = <int>[];
    for (var y = cTop; y >= 0; y -= cellSize) {
      ys.add(y);
    }
    for (var y = cTop + cellSize; y < height; y += cellSize) {
      ys.add(y);
    }
    ys.sort();

    return CameraGridLayout(
      width: width,
      height: height,
      divisions: safeDiv,
      cellSize: cellSize,
      centerLeft: cLeft,
      centerTop: cTop,
      centerRight: cRight,
      centerBottom: cBottom,
      verticalLines: xs,
      horizontalLines: ys,
    );
  }

  final int width;
  final int height;
  final int divisions;
  final int cellSize;

  final int centerLeft;
  final int centerTop;
  final int centerRight;
  final int centerBottom;

  final List<int> verticalLines;
  final List<int> horizontalLines;

  static int _normalizeOddDivisions(int raw) {
    final clamped = raw.clamp(3, 21);
    return clamped.isOdd ? clamped : clamped + 1;
  }
}

/// Renders the uniform square grid and bright red middle reference square
/// directly into a 3-channel RGB byte buffer prior to JPEG encoding.
abstract final class CameraGridOverlay {
  static const int _gridR = 232;
  static const int _gridG = 232;
  static const int _gridB = 232;

  static const int _redR = 255;
  static const int _redG = 20;
  static const int _redB = 20;

  static void drawOntoRgb(
    Uint8List rgb, {
    required int width,
    required int height,
    required int divisions,
  }) {
    if (divisions <= 0 || width < 8 || height < 8) return;
    if (rgb.length < width * height * 3) return;

    final layout = CameraGridLayout.compute(
      width: width,
      height: height,
      divisions: divisions,
    );

    // 1. Draw 1 px neutral white/gray grid lines across the entire frame.
    for (final x in layout.verticalLines) {
      _drawVerticalLine(rgb, width, height, x, _gridR, _gridG, _gridB);
    }
    for (final y in layout.horizontalLines) {
      _drawHorizontalLine(rgb, width, height, y, _gridR, _gridG, _gridB);
    }

    // 2. Draw the bright red middle reference square (0, 0) on top with >=2 px
    //    stroke so 4:2:0 JPEG chroma subsampling preserves saturated red.
    final shortSide = math.min(width, height);
    final redStroke = shortSide >= 600 ? 3 : 2;
    _drawRectBorder(
      rgb,
      width: width,
      height: height,
      left: layout.centerLeft,
      top: layout.centerTop,
      right: layout.centerRight,
      bottom: layout.centerBottom,
      thickness: redStroke,
      r: _redR,
      g: _redG,
      b: _redB,
    );
  }

  static void _drawVerticalLine(
    Uint8List rgb,
    int width,
    int height,
    int x,
    int r,
    int g,
    int b,
  ) {
    if (x < 0 || x >= width) return;
    final rowStride = width * 3;
    var offset = x * 3;
    for (var y = 0; y < height; y++) {
      rgb[offset] = r;
      rgb[offset + 1] = g;
      rgb[offset + 2] = b;
      offset += rowStride;
    }
  }

  static void _drawHorizontalLine(
    Uint8List rgb,
    int width,
    int height,
    int y,
    int r,
    int g,
    int b,
  ) {
    if (y < 0 || y >= height) return;
    var offset = y * width * 3;
    for (var x = 0; x < width; x++) {
      rgb[offset] = r;
      rgb[offset + 1] = g;
      rgb[offset + 2] = b;
      offset += 3;
    }
  }

  static void _drawRectBorder(
    Uint8List rgb, {
    required int width,
    required int height,
    required int left,
    required int top,
    required int right,
    required int bottom,
    required int thickness,
    required int r,
    required int g,
    required int b,
  }) {
    for (var t = 0; t < thickness; t++) {
      _drawHorizontalSpan(rgb, width, height, top + t, left, right, r, g, b);
      _drawHorizontalSpan(rgb, width, height, bottom - t, left, right, r, g, b);
      _drawVerticalSpan(rgb, width, height, left + t, top, bottom, r, g, b);
      _drawVerticalSpan(rgb, width, height, right - t, top, bottom, r, g, b);
    }
  }

  static void _drawHorizontalSpan(
    Uint8List rgb,
    int width,
    int height,
    int y,
    int xStart,
    int xEnd,
    int r,
    int g,
    int b,
  ) {
    if (y < 0 || y >= height) return;
    final start = xStart.clamp(0, width - 1);
    final end = xEnd.clamp(0, width - 1);
    var offset = (y * width + start) * 3;
    for (var x = start; x <= end; x++) {
      rgb[offset] = r;
      rgb[offset + 1] = g;
      rgb[offset + 2] = b;
      offset += 3;
    }
  }

  static void _drawVerticalSpan(
    Uint8List rgb,
    int width,
    int height,
    int x,
    int yStart,
    int yEnd,
    int r,
    int g,
    int b,
  ) {
    if (x < 0 || x >= width) return;
    final start = yStart.clamp(0, height - 1);
    final end = yEnd.clamp(0, height - 1);
    final rowStride = width * 3;
    var offset = (start * width + x) * 3;
    for (var y = start; y <= end; y++) {
      rgb[offset] = r;
      rgb[offset + 1] = g;
      rgb[offset + 2] = b;
      offset += rowStride;
    }
  }
}
