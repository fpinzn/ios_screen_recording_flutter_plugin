import 'dart:async';

import 'ios_screen_recording_flutter_plugin_platform_interface.dart';

export 'ios_screen_recording_flutter_plugin_platform_interface.dart'
    show PreviewConfig, RecordingConfig, PreviewFrame;

class IosScreenRecordingFlutterPlugin {
  static IosScreenRecordingFlutterPluginPlatform get _platform =>
      IosScreenRecordingFlutterPluginPlatform.instance;

  Future<void> startScreenCapture({
    PreviewConfig previewConfig = const PreviewConfig(),
    bool recordVideo = false,
    RecordingConfig? recordingConfig,
  }) =>
      _platform.startScreenCapture(
        previewConfig: previewConfig,
        recordVideo: recordVideo,
        recordingConfig: recordingConfig,
      );

  Future<void> stopScreenCapture() => _platform.stopScreenCapture();

  Future<PreviewFrame?> getLatestFrame({int timeoutMs = 1200}) =>
      _platform.getLatestFrame(timeoutMs: timeoutMs);

  Stream<Map<String, dynamic>> get events => _platform.events;
}
