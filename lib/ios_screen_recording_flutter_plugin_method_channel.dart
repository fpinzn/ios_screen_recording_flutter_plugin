import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'ios_screen_recording_flutter_plugin_platform_interface.dart';

/// An implementation of [IosScreenRecordingFlutterPluginPlatform] that uses method channels.
class MethodChannelIosScreenRecordingFlutterPlugin
    extends IosScreenRecordingFlutterPluginPlatform {
  @visibleForTesting
  final MethodChannel methodChannel =
      const MethodChannel('ios_screen_recording_flutter_plugin/methods');

  final EventChannel _eventChannel =
      const EventChannel('ios_screen_recording_flutter_plugin/events');

  Stream<Map<String, dynamic>>? _events;

  @override
  Future<void> startScreenCapture({
    PreviewConfig previewConfig = const PreviewConfig(),
    bool recordVideo = false,
    RecordingConfig? recordingConfig,
  }) async {
    await methodChannel.invokeMethod('startScreenCapture', {
      'preview': previewConfig.toMap(),
      'recordVideo': recordVideo,
      if (recordingConfig != null) 'recording': recordingConfig.toMap(),
    });
  }

  @override
  Future<void> stopScreenCapture() async {
    await methodChannel.invokeMethod('stopScreenCapture');
  }

  @override
  Future<PreviewFrame?> getLatestFrame({int timeoutMs = 1200}) async {
    final result = await methodChannel
        .invokeMethod<Map<dynamic, dynamic>?>('getLatestFrame', {
      'timeoutMs': timeoutMs,
    });
    if (result == null) return null;
    return PreviewFrame.fromMap(result);
  }

  @override
  Stream<Map<String, dynamic>> get events {
    _events ??= _eventChannel.receiveBroadcastStream().map((dynamic event) {
      if (event is Map) {
        return Map<String, dynamic>.from(event as Map);
      }
      return <String, dynamic>{'type': 'unknown'};
    });
    return _events!;
  }
}
