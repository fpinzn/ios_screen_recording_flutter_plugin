import 'dart:typed_data';

import 'package:plugin_platform_interface/plugin_platform_interface.dart';

import 'ios_screen_recording_flutter_plugin_method_channel.dart';

/// Frame returned by getLatestFrame. Using a typedef-like class for clarity.
class PreviewFrame {
  PreviewFrame({
    required this.jpegBytes,
    required this.width,
    required this.height,
    required this.pixelRatio,
    required this.timestampMs,
  });

  final Uint8List jpegBytes;
  final int width;
  final int height;
  final double pixelRatio;
  final int timestampMs;

  factory PreviewFrame.fromMap(Map<dynamic, dynamic> map) {
    return PreviewFrame(
      jpegBytes: map['jpegBytes'] as Uint8List,
      width: map['width'] as int,
      height: map['height'] as int,
      pixelRatio: (map['pixelRatio'] as num).toDouble(),
      timestampMs: map['timestampMs'] as int,
    );
  }
}

class PreviewConfig {
  const PreviewConfig({
    this.previewMaxFps = 5,
    this.previewMaxDimension = 320,
    this.jpegQuality = 0.5,
  });

  final int previewMaxFps;
  final int previewMaxDimension;
  final double jpegQuality; // 0..1

  Map<String, Object> toMap() => {
        'previewMaxFps': previewMaxFps,
        'previewMaxDimension': previewMaxDimension,
        'jpegQuality': jpegQuality,
      };
}

class RecordingConfig {
  const RecordingConfig({
    this.videoCodec = 'hevc', // 'hevc' | 'h264'
    this.videoResolution = '540p', // '540p' | '720p' | 'screenNative'
    this.videoFps = 24,
    this.videoBitrateKbps, // optional override
    this.saveToCameraRoll = false,
  });

  final String videoCodec;
  final String videoResolution;
  final int videoFps;
  final int? videoBitrateKbps;
  final bool saveToCameraRoll;

  Map<String, Object?> toMap() => {
        'videoCodec': videoCodec,
        'videoResolution': videoResolution,
        'videoFps': videoFps,
        'videoBitrateKbps': videoBitrateKbps,
        'saveToCameraRoll': saveToCameraRoll,
      };
}

abstract class IosScreenRecordingFlutterPluginPlatform
    extends PlatformInterface {
  IosScreenRecordingFlutterPluginPlatform() : super(token: _token);

  static final Object _token = Object();

  static IosScreenRecordingFlutterPluginPlatform _instance =
      MethodChannelIosScreenRecordingFlutterPlugin();

  static IosScreenRecordingFlutterPluginPlatform get instance => _instance;

  static set instance(IosScreenRecordingFlutterPluginPlatform instance) {
    PlatformInterface.verifyToken(instance, _token);
    _instance = instance;
  }

  Future<void> startScreenCapture({
    PreviewConfig previewConfig = const PreviewConfig(),
    bool recordVideo = false,
    RecordingConfig? recordingConfig,
  });

  Future<void> stopScreenCapture();

  Future<PreviewFrame?> getLatestFrame({int timeoutMs = 1200});

  // Broadcast events: started, stopped, screen_recording, error (future expansion)
  Stream<Map<String, dynamic>> get events;
}
