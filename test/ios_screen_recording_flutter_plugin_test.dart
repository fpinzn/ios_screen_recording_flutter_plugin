import 'package:flutter_test/flutter_test.dart';
import 'package:ios_screen_recording_flutter_plugin/ios_screen_recording_flutter_plugin.dart';
import 'package:ios_screen_recording_flutter_plugin/ios_screen_recording_flutter_plugin_platform_interface.dart';
import 'package:ios_screen_recording_flutter_plugin/ios_screen_recording_flutter_plugin_method_channel.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

class MockIosScreenRecordingFlutterPluginPlatform
    with MockPlatformInterfaceMixin
    implements IosScreenRecordingFlutterPluginPlatform {
  @override
  Future<void> startScreenCapture(
      {PreviewConfig previewConfig = const PreviewConfig(),
      bool recordVideo = false,
      RecordingConfig? recordingConfig}) async {}

  @override
  Future<void> stopScreenCapture() async {}

  @override
  Future<PreviewFrame?> getLatestFrame({int timeoutMs = 1200}) async => null;

  @override
  Stream<Map<String, dynamic>> get events => const Stream.empty();
}

void main() {
  final IosScreenRecordingFlutterPluginPlatform initialPlatform =
      IosScreenRecordingFlutterPluginPlatform.instance;

  test('$MethodChannelIosScreenRecordingFlutterPlugin is the default instance',
      () {
    expect(initialPlatform,
        isInstanceOf<MethodChannelIosScreenRecordingFlutterPlugin>());
  });

  test('start/stop compile via facade', () async {
    final plugin = IosScreenRecordingFlutterPlugin();
    IosScreenRecordingFlutterPluginPlatform.instance =
        MockIosScreenRecordingFlutterPluginPlatform();

    await plugin.startScreenCapture(recordVideo: true);
    await plugin.stopScreenCapture();
  });
}
