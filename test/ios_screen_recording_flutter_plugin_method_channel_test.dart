import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ios_screen_recording_flutter_plugin/ios_screen_recording_flutter_plugin_method_channel.dart';
import 'package:ios_screen_recording_flutter_plugin/ios_screen_recording_flutter_plugin_platform_interface.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final MethodChannelIosScreenRecordingFlutterPlugin platform =
      MethodChannelIosScreenRecordingFlutterPlugin();
  const MethodChannel channel =
      MethodChannel('ios_screen_recording_flutter_plugin/methods');

  final List<MethodCall> log = <MethodCall>[];

  setUp(() {
    log.clear();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      channel,
      (MethodCall methodCall) async {
        log.add(methodCall);
        switch (methodCall.method) {
          case 'getLatestFrame':
            return <String, Object?>{
              'jpegBytes': Uint8List(0),
              'width': 100,
              'height': 100,
              'pixelRatio': 2.0,
              'timestampMs': 123,
            };
          default:
            return null;
        }
      },
    );
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  test('start and stop screen capture invoke methods', () async {
    await platform.startScreenCapture(recordVideo: true);
    await platform.stopScreenCapture();

    expect(log.map((c) => c.method),
        containsAll(<String>['startScreenCapture', 'stopScreenCapture']));
    final startArgs = log
        .firstWhere((c) => c.method == 'startScreenCapture')
        .arguments as Map;
    expect(startArgs['recordVideo'], true);
  });

  test('getLatestFrame returns PreviewFrame', () async {
    final frame = await platform.getLatestFrame();
    expect(frame, isNotNull);
    expect(frame!.width, 100);
    expect(frame.height, 100);
  });
}
