import 'dart:isolate';
import 'dart:typed_data';

import 'package:camera/camera.dart';
import 'package:image/image.dart' as img;

import 'grid_overlay.dart';

/// Serializable copy of a single camera plane safe to pass across isolates.
class RawFramePlane {
  const RawFramePlane({
    required this.bytes,
    required this.bytesPerRow,
    this.bytesPerPixel,
  });

  final Uint8List bytes;
  final int bytesPerRow;
  final int? bytesPerPixel;
}

/// Platform-neutral snapshot of a camera frame ready for JPEG encoding.
class RawCameraFrame {
  const RawCameraFrame({
    required this.width,
    required this.height,
    required this.formatGroup,
    required this.planes,
    this.rotationDegrees = 0,
  });

  /// Copies plane buffers out of a [CameraImage] so native camera buffers can
  /// be recycled immediately while encoding runs on background worker isolates.
  factory RawCameraFrame.fromCameraImage(
    CameraImage image, {
    int rotationDegrees = 0,
  }) {
    return RawCameraFrame(
      width: image.width,
      height: image.height,
      formatGroup: image.format.group,
      rotationDegrees: rotationDegrees,
      planes: [
        for (final plane in image.planes)
          RawFramePlane(
            bytes: _fastCopyBytes(plane.bytes),
            bytesPerRow: plane.bytesPerRow,
            bytesPerPixel: plane.bytesPerPixel,
          ),
      ],
    );
  }

  static Uint8List _fastCopyBytes(Uint8List source) {
    final copy = Uint8List(source.length);
    copy.setRange(0, source.length, source);
    return copy;
  }

  final int width;
  final int height;
  final ImageFormatGroup formatGroup;
  final List<RawFramePlane> planes;

  /// Clockwise rotation needed to orient the sensor frame upright (`0/90/180/270`).
  final int rotationDegrees;
}

/// Result of encoding a [RawCameraFrame] into a JPEG image.
class EncodedJpegFrame {
  const EncodedJpegFrame({
    required this.bytes,
    required this.width,
    required this.height,
  });

  final Uint8List bytes;
  final int width;
  final int height;
}

/// Reusable stateful JPEG encoder that caches Huffman/quantization tables and
/// scratch RGB buffers across frames inside a persistent worker isolate.
class FastFrameJpegConverter {
  FastFrameJpegConverter({int initialQuality = 72})
    : _jpegEncoder = img.JpegEncoder(quality: initialQuality);

  final img.JpegEncoder _jpegEncoder;
  Uint8List? _rgbScratch;

  EncodedJpegFrame encode(
    RawCameraFrame frame, {
    int quality = 72,
    int gridDivisions = 0,
  }) {
    if (frame.planes.isEmpty || frame.width <= 0 || frame.height <= 0) {
      throw ArgumentError('Camera frame has invalid dimensions or no planes.');
    }

    final rotation = ((frame.rotationDegrees % 360) + 360) % 360;
    if (_isRawJpeg(frame)) {
      return _encodeRawJpegInput(frame, rotation, quality, gridDivisions);
    }

    final swapAxes = rotation == 90 || rotation == 270;
    final outWidth = swapAxes ? frame.height : frame.width;
    final outHeight = swapAxes ? frame.width : frame.height;
    final rgb = _acquireRgbBuffer(outWidth * outHeight * 3);

    _writeOrientedRgb(frame, rgb, rotation);
    if (gridDivisions > 0) {
      CameraGridOverlay.drawOntoRgb(
        rgb,
        width: outWidth,
        height: outHeight,
        divisions: gridDivisions,
      );
    }

    final wrapped = img.Image.fromBytes(
      width: outWidth,
      height: outHeight,
      bytes: rgb.buffer,
      numChannels: 3,
    );

    _jpegEncoder.setQuality(quality.clamp(10, 100));
    final jpeg = _jpegEncoder.encode(
      wrapped,
      chroma: img.JpegChroma.yuv420,
      singleFrame: true,
    );
    return EncodedJpegFrame(bytes: jpeg, width: outWidth, height: outHeight);
  }

  Uint8List _acquireRgbBuffer(int byteLength) {
    final existing = _rgbScratch;
    if (existing != null && existing.length == byteLength) {
      return existing;
    }
    final allocated = Uint8List(byteLength);
    _rgbScratch = allocated;
    return allocated;
  }

  EncodedJpegFrame _encodeRawJpegInput(
    RawCameraFrame frame,
    int rotation,
    int quality,
    int gridDivisions,
  ) {
    final rawBytes = frame.planes.first.bytes;
    if (rotation == 0 && gridDivisions <= 0) {
      return EncodedJpegFrame(
        bytes: rawBytes,
        width: frame.width,
        height: frame.height,
      );
    }
    final decoded = img.decodeJpg(rawBytes);
    if (decoded == null) {
      throw ArgumentError('Failed to decode passthrough JPEG camera frame.');
    }
    final rotated = rotation == 0
        ? decoded
        : img.copyRotate(decoded, angle: rotation);
    final rgb = rotated.getBytes(order: img.ChannelOrder.rgb);
    if (gridDivisions > 0) {
      CameraGridOverlay.drawOntoRgb(
        rgb,
        width: rotated.width,
        height: rotated.height,
        divisions: gridDivisions,
      );
    }
    final wrapped = img.Image.fromBytes(
      width: rotated.width,
      height: rotated.height,
      bytes: rgb.buffer,
      numChannels: 3,
    );
    _jpegEncoder.setQuality(quality.clamp(10, 100));
    final jpeg = _jpegEncoder.encode(
      wrapped,
      chroma: img.JpegChroma.yuv420,
      singleFrame: true,
    );
    return EncodedJpegFrame(
      bytes: jpeg,
      width: rotated.width,
      height: rotated.height,
    );
  }

  static bool _isRawJpeg(RawCameraFrame frame) {
    if (frame.formatGroup == ImageFormatGroup.jpeg) return true;
    if (frame.planes.length != 1) return false;
    final bytes = frame.planes.first.bytes;
    return bytes.length >= 2 && bytes[0] == 0xFF && bytes[1] == 0xD8;
  }

  static void _writeOrientedRgb(
    RawCameraFrame frame,
    Uint8List dst,
    int rotation,
  ) {
    switch (frame.formatGroup) {
      case ImageFormatGroup.bgra8888:
        _convertBgra8888(frame, dst, rotation);
      case ImageFormatGroup.nv21:
        _convertNv21(frame, dst, rotation);
      case ImageFormatGroup.yuv420:
        if (frame.planes.length >= 3) {
          _convertYuv420ThreePlane(frame, dst, rotation);
        } else {
          _convertYuv420BiPlanar(frame, dst, rotation);
        }
      default:
        _convertFallback(frame, dst, rotation);
    }
  }

  static void _convertFallback(
    RawCameraFrame frame,
    Uint8List dst,
    int rotation,
  ) {
    if (frame.planes.length >= 3) {
      _convertYuv420ThreePlane(frame, dst, rotation);
    } else if (frame.planes.length == 2) {
      _convertYuv420BiPlanar(frame, dst, rotation);
    } else if (frame.planes.first.bytesPerRow >= frame.width * 4) {
      _convertBgra8888(frame, dst, rotation);
    } else {
      _convertNv21(frame, dst, rotation);
    }
  }

  /// Computes `(rowStartOffset, xStepBytes)` in [dst] for source row [y] under
  /// clockwise [rotation] (`0`, `90`, `180`, `270`).
  static (int, int) _rowStepper(int width, int height, int y, int rotation) {
    return switch (rotation) {
      90 => ((height - 1 - y) * 3, height * 3),
      180 => (((height - 1 - y) * width + (width - 1)) * 3, -3),
      270 => (((width - 1) * height + y) * 3, -height * 3),
      _ => (y * width * 3, 3),
    };
  }

  static void _convertBgra8888(
    RawCameraFrame frame,
    Uint8List dst,
    int rotation,
  ) {
    final plane = frame.planes.first;
    final bytes = plane.bytes;
    final bytesLen = bytes.length;
    final rowStride = plane.bytesPerRow;
    final width = frame.width;
    final height = frame.height;

    for (var y = 0; y < height; y++) {
      var srcIdx = y * rowStride;
      var (dstIdx, stepX) = _rowStepper(width, height, y, rotation);
      for (var x = 0; x < width; x++) {
        if (srcIdx + 2 >= bytesLen) break;
        dst[dstIdx] = bytes[srcIdx + 2];
        dst[dstIdx + 1] = bytes[srcIdx + 1];
        dst[dstIdx + 2] = bytes[srcIdx];
        srcIdx += 4;
        dstIdx += stepX;
      }
    }
  }

  static void _convertYuv420ThreePlane(
    RawCameraFrame frame,
    Uint8List dst,
    int rotation,
  ) {
    final yPlane = frame.planes[0];
    final uPlane = frame.planes[1];
    final vPlane = frame.planes[2];
    final yBytes = yPlane.bytes;
    final uBytes = uPlane.bytes;
    final vBytes = vPlane.bytes;
    final yLen = yBytes.length;
    final uLen = uBytes.length;
    final vLen = vBytes.length;
    final yStride = yPlane.bytesPerRow;
    final uStride = uPlane.bytesPerRow;
    final vStride = vPlane.bytesPerRow;
    final uPixStride = uPlane.bytesPerPixel ?? 1;
    final vPixStride = vPlane.bytesPerPixel ?? uPixStride;
    final width = frame.width;
    final height = frame.height;

    for (var y = 0; y < height; y++) {
      final yRow = y * yStride;
      final uvY = y >> 1;
      final uRow = uvY * uStride;
      final vRow = uvY * vStride;
      var (dstIdx, stepX) = _rowStepper(width, height, y, rotation);

      for (var x = 0; x < width; x++) {
        final yIdx = yRow + x;
        final uvX = x >> 1;
        final uIdx = uRow + uvX * uPixStride;
        final vIdx = vRow + uvX * vPixStride;
        if (yIdx < yLen && uIdx < uLen && vIdx < vLen) {
          _writeYuvRgb(dst, dstIdx, yBytes[yIdx], uBytes[uIdx], vBytes[vIdx]);
        }
        dstIdx += stepX;
      }
    }
  }

  static void _convertYuv420BiPlanar(
    RawCameraFrame frame,
    Uint8List dst,
    int rotation,
  ) {
    final yPlane = frame.planes[0];
    final uvPlane = frame.planes[1];
    final yBytes = yPlane.bytes;
    final uvBytes = uvPlane.bytes;
    final yLen = yBytes.length;
    final uvLen = uvBytes.length;
    final yStride = yPlane.bytesPerRow;
    final uvStride = uvPlane.bytesPerRow;
    final width = frame.width;
    final height = frame.height;

    for (var y = 0; y < height; y++) {
      final yRow = y * yStride;
      final uvRow = (y >> 1) * uvStride;
      var (dstIdx, stepX) = _rowStepper(width, height, y, rotation);

      for (var x = 0; x < width; x++) {
        final yIdx = yRow + x;
        final uvIdx = uvRow + (x & ~1);
        if (yIdx < yLen && uvIdx + 1 < uvLen) {
          _writeYuvRgb(
            dst,
            dstIdx,
            yBytes[yIdx],
            uvBytes[uvIdx],
            uvBytes[uvIdx + 1],
          );
        }
        dstIdx += stepX;
      }
    }
  }

  static void _convertNv21(
    RawCameraFrame frame,
    Uint8List dst,
    int rotation,
  ) {
    final bytes = frame.planes.first.bytes;
    final bytesLen = bytes.length;
    final width = frame.width;
    final height = frame.height;
    final frameSize = width * height;

    for (var y = 0; y < height; y++) {
      final yRow = y * width;
      final vuRow = frameSize + (y >> 1) * width;
      var (dstIdx, stepX) = _rowStepper(width, height, y, rotation);

      for (var x = 0; x < width; x++) {
        final yIdx = yRow + x;
        final vuIdx = vuRow + (x & ~1);
        if (yIdx < bytesLen) {
          final v = vuIdx < bytesLen ? bytes[vuIdx] : 128;
          final u = vuIdx + 1 < bytesLen ? bytes[vuIdx + 1] : 128;
          _writeYuvRgb(dst, dstIdx, bytes[yIdx], u, v);
        }
        dstIdx += stepX;
      }
    }
  }

  @pragma('vm:prefer-inline')
  static void _writeYuvRgb(
    Uint8List dst,
    int dstIdx,
    int luma,
    int cb,
    int cr,
  ) {
    final c = 298 * (luma - 16) + 128;
    final d = cb - 128;
    final e = cr - 128;
    var r = (c + 409 * e) >> 8;
    var g = (c - 100 * d - 208 * e) >> 8;
    var b = (c + 516 * d) >> 8;
    if (r < 0) {
      r = 0;
    } else if (r > 255) {
      r = 255;
    }
    if (g < 0) {
      g = 0;
    } else if (g > 255) {
      g = 255;
    }
    if (b < 0) {
      b = 0;
    } else if (b > 255) {
      b = 255;
    }
    dst[dstIdx] = r;
    dst[dstIdx + 1] = g;
    dst[dstIdx + 2] = b;
  }
}

/// Stateless convenience facade used by tests and one-shot calls.
abstract final class FrameJpegEncoder {
  static final FastFrameJpegConverter _sharedSync = FastFrameJpegConverter();

  /// One-shot background isolate encode (for live streaming prefer
  /// `FrameEncoderPool` which reuses persistent worker isolates).
  static Future<EncodedJpegFrame> encodeAsync(
    RawCameraFrame frame, {
    int quality = 72,
    int gridDivisions = 0,
  }) {
    return Isolate.run(
      () => FastFrameJpegConverter(
        initialQuality: quality,
      ).encode(frame, quality: quality, gridDivisions: gridDivisions),
    );
  }

  /// Synchronously encodes [frame] to 4:2:0 JPEG bytes in a single pass.
  static EncodedJpegFrame encodeSync(
    RawCameraFrame frame, {
    int quality = 72,
    int gridDivisions = 0,
  }) {
    return _sharedSync.encode(
      frame,
      quality: quality,
      gridDivisions: gridDivisions,
    );
  }
}
