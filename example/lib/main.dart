import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:ios_screen_recording_flutter_plugin/ios_screen_recording_flutter_plugin.dart';

void main() {
  runApp(const MyApp());
}

class MyApp extends StatefulWidget {
  const MyApp({super.key});

  @override
  State<MyApp> createState() => _MyAppState();
}

class _MyAppState extends State<MyApp> {
  final _plugin = IosScreenRecordingFlutterPlugin();
  Timer? _timer;
  Uint8List? _jpeg;
  int _frames = 0;
  double _fps = 0;
  DateTime _lastFpsTick = DateTime.now();
  bool _recordVideoOnStart = false;
  bool _isCapturing = false;
  StreamSubscription<Map<String, dynamic>>? _eventsSub;
  String? _lastVideoUrl;
  bool? _savedToCameraRoll;
  String? _savedAssetLocalId;

  @override
  void initState() {
    super.initState();
    _eventsSub = _plugin.events.listen((event) {
      if (event['type'] == 'started') {
        setState(() => _isCapturing = true);
      } else if (event['type'] == 'stopped') {
        setState(() => _isCapturing = false);
      } else if (event['type'] == 'screen_recording') {
        setState(() {
          final data = Map<String, dynamic>.from(event['data'] as Map);
          _lastVideoUrl = data['videoFileUrl'] as String?;
          _savedToCameraRoll = data['savedToCameraRoll'] as bool?;
          _savedAssetLocalId = data['savedAssetLocalId'] as String?;
        });
      }
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    _eventsSub?.cancel();
    super.dispose();
  }

  Future<void> _start({required bool recordVideo}) async {
    await _plugin.startScreenCapture(
      previewConfig: const PreviewConfig(
          previewMaxFps: 5, previewMaxDimension: 320, jpegQuality: 0.5),
      recordVideo: recordVideo,
      recordingConfig: RecordingConfig(
        videoCodec: 'hevc',
        videoResolution: '540p',
        videoFps: 24,
        saveToCameraRoll: recordVideo,
      ),
    );
    _timer?.cancel();
    _timer = Timer.periodic(const Duration(milliseconds: 200), (_) async {
      final frame = await _plugin.getLatestFrame(timeoutMs: 1200);
      if (frame != null) {
        setState(() {
          _jpeg = frame.jpegBytes;
          _frames++;
          final now = DateTime.now();
          if (now.difference(_lastFpsTick).inSeconds >= 1) {
            _fps = _frames / now.difference(_lastFpsTick).inSeconds;
            _frames = 0;
            _lastFpsTick = now;
          }
        });
      }
    });
  }

  Future<void> _stop() async {
    _timer?.cancel();
    await _plugin.stopScreenCapture();
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      home: Scaffold(
        appBar:
            AppBar(title: const Text('iOS Screen Recording Plugin Example')),
        body: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SizedBox(
                height: 360,
                child: Center(
                  child: _jpeg == null
                      ? const Text('No frame yet')
                      : Image.memory(_jpeg!, gaplessPlayback: true),
                ),
              ),
              SwitchListTile(
                title: const Text('Record video on start (and save to Photos)'),
                value: _recordVideoOnStart,
                onChanged: _isCapturing
                    ? null
                    : (v) => setState(() => _recordVideoOnStart = v),
              ),
              if (_lastVideoUrl != null)
                Padding(
                  padding: const EdgeInsets.all(8.0),
                  child: Text('Last video: $_lastVideoUrl'),
                ),
              if (_savedToCameraRoll != null)
                Padding(
                  padding: const EdgeInsets.all(8.0),
                  child: Text(
                      'Saved to Photos: ${_savedToCameraRoll!} ${_savedAssetLocalId != null ? '(assetId: $_savedAssetLocalId)' : ''}'),
                ),
              Padding(
                padding: const EdgeInsets.all(8.0),
                child: Text('FPS: ${_fps.toStringAsFixed(1)}'),
              ),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                children: [
                  ElevatedButton(
                    onPressed: _isCapturing
                        ? null
                        : () => _start(recordVideo: _recordVideoOnStart),
                    child: const Text('Start Capture'),
                  ),
                  ElevatedButton(
                    onPressed: _isCapturing ? _stop : null,
                    child: const Text('Stop Capture'),
                  ),
                ],
              ),
              const SizedBox(height: 12),
            ],
          ),
        ),
      ),
    );
  }
}
