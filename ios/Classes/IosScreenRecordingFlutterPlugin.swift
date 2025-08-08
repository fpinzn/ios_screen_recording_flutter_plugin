import Flutter
import UIKit
import ReplayKit
import AVFoundation
import CoreImage
import Photos

public class IosScreenRecordingFlutterPlugin: NSObject, FlutterPlugin {
  private var methodChannel: FlutterMethodChannel!
  private var eventChannel: FlutterEventChannel!
  private var eventSink: FlutterEventSink?

  public static func register(with registrar: FlutterPluginRegistrar) {
    let instance = IosScreenRecordingFlutterPlugin()
    instance.methodChannel = FlutterMethodChannel(name: "ios_screen_recording_flutter_plugin/methods", binaryMessenger: registrar.messenger())
    registrar.addMethodCallDelegate(instance, channel: instance.methodChannel)

    instance.eventChannel = FlutterEventChannel(name: "ios_screen_recording_flutter_plugin/events", binaryMessenger: registrar.messenger())
    instance.eventChannel.setStreamHandler(instance)
  }

  private let captureManager = ScreenCaptureManager()

  override init() {
    super.init()
    captureManager.onRecordingFinished = { [weak self] url, startEpoch, savedToCameraRoll, assetLocalId in
      var data: [String: Any] = [
        "videoFileUrl": url.absoluteString,
        "videoFileStartTimestamp": Int64(startEpoch * 1000)
      ]
      data["savedToCameraRoll"] = savedToCameraRoll
      if let id = assetLocalId { data["savedAssetLocalId"] = id }
      let payload: [String: Any] = [
        "type": "screen_recording",
        "data": data
      ]
      self?.emit(payload)
    }
  }

  public func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "startScreenCapture":
      guard let args = call.arguments as? [String: Any] else { result(FlutterError(code: "bad_args", message: "Expected map", details: nil)); return }
      let preview = args["preview"] as? [String: Any] ?? [:]
      let recordVideo = args["recordVideo"] as? Bool ?? false
      let recording = args["recording"] as? [String: Any] ?? [:]
      let previewConfig = PreviewConfig.fromMap(preview)
      let recordingConfig = RecordingConfig.fromMap(recording)
      captureManager.start(preview: previewConfig, shouldRecord: recordVideo, recording: recordingConfig) { [weak self] started in
        if started { self?.emit(["type": "started"]) }
        result(nil)
      }

    case "stopScreenCapture":
      captureManager.stop { [weak self] in
        self?.emit(["type": "stopped"]) 
        result(nil)
      }

    case "getLatestFrame":
      let args = call.arguments as? [String: Any]
      let timeoutMs = (args?["timeoutMs"] as? NSNumber)?.intValue ?? 1200
      captureManager.getLatestFrame(timeoutMs: timeoutMs) { frameMap in
        result(frameMap)
      }

    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private func emit(_ event: [String: Any]) {
    eventSink?(event)
  }
}

extension IosScreenRecordingFlutterPlugin: FlutterStreamHandler {
  public func onListen(withArguments arguments: Any?, eventSink events: @escaping FlutterEventSink) -> FlutterError? {
    self.eventSink = events
    return nil
  }
  public func onCancel(withArguments arguments: Any?) -> FlutterError? {
    self.eventSink = nil
    return nil
  }
}

// MARK: - Configs
fileprivate struct PreviewConfig {
  let maxFps: Int
  let maxDimension: Int
  let jpegQuality: Double

  static func fromMap(_ map: [String: Any]) -> PreviewConfig {
    let fps = max(1, min(30, map["previewMaxFps"] as? Int ?? 5))
    let dim = max(64, min(1080, map["previewMaxDimension"] as? Int ?? 320))
    let q = max(0.1, min(0.95, map["jpegQuality"] as? Double ?? 0.5))
    return PreviewConfig(maxFps: fps, maxDimension: dim, jpegQuality: q)
  }
}

fileprivate struct RecordingConfig {
  let codec: String // 'hevc' | 'h264'
  let resolution: String // '540p' | '720p' | 'screenNative'
  let fps: Int
  let bitrateKbps: Int?
  let saveToCameraRoll: Bool

  static func fromMap(_ map: [String: Any]) -> RecordingConfig {
    let codec = (map["videoCodec"] as? String)?.lowercased() ?? "hevc"
    let res = (map["videoResolution"] as? String)?.lowercased() ?? "540p"
    let fps = max(10, min(60, map["videoFps"] as? Int ?? 24))
    let br = map["videoBitrateKbps"] as? Int
    let save = map["saveToCameraRoll"] as? Bool ?? false
    return RecordingConfig(codec: codec, resolution: res, fps: fps, bitrateKbps: br, saveToCameraRoll: save)
  }
}

// MARK: - Manager
fileprivate class ScreenCaptureManager {
  private let recorder = RPScreenRecorder.shared()
  private let ciContext = CIContext()
  private let processingQueue = DispatchQueue(label: "co.plugin.capture", qos: .userInitiated)

  private var isCapturing = false
  private var lastFrameAt: CFTimeInterval = 0
  private var throttleInterval: Double = 1.0 / 5.0
  private var maxDimension: CGFloat = 320
  private var jpegQuality: CGFloat = 0.5

  private var latestFrame: (data: Data, width: Int, height: Int, scale: CGFloat, ts: Int64)?

  // Recording
  private var assetWriter: AVAssetWriter?
  private var assetWriterInput: AVAssetWriterInput?
  private var recordingStartEpoch: TimeInterval?
  private var recordingConfig: RecordingConfig?
  private var shouldRecord: Bool = false
  private var sessionStarted = false

  // Callback to emit event when recording ends
  var onRecordingFinished: ((URL, TimeInterval, Bool, String?) -> Void)?

  func start(preview: PreviewConfig, shouldRecord: Bool, recording: RecordingConfig, completion: @escaping (Bool) -> Void) {
    guard !isCapturing else { completion(true); return }
    throttleInterval = 1.0 / Double(preview.maxFps)
    maxDimension = CGFloat(preview.maxDimension)
    jpegQuality = CGFloat(preview.jpegQuality)
    self.shouldRecord = shouldRecord
    self.recordingConfig = shouldRecord ? recording : nil
    self.sessionStarted = false

    recorder.isMicrophoneEnabled = false
    recorder.startCapture(handler: { [weak self] sample, type, error in
      guard let self = self else { return }
      if let error = error { print("ReplayKit error: \(error)"); return }
      if type == .video {
        self.handleVideoSample(sample)
        if self.shouldRecord { self.appendToWriter(sample) }
      }
    }, completionHandler: { [weak self] err in
      guard let self = self else { return }
      if let err = err { print("Failed to start capture: \(err)"); completion(false); return }
      self.isCapturing = true
      self.recordingStartEpoch = Date().timeIntervalSince1970
      completion(true)
    })
  }

  func stop(completion: @escaping () -> Void) {
    guard isCapturing else { completion(); return }
    recorder.stopCapture { [weak self] _ in
      guard let self = self else { return }
      self.isCapturing = false
      self.latestFrame = nil
      self.lastFrameAt = 0
      self.finishWriterIfNeeded {}
      self.shouldRecord = false
      self.sessionStarted = false
      completion()
    }
  }

  func getLatestFrame(timeoutMs: Int, completion: @escaping (Any?) -> Void) {
    if let frame = latestFrame {
      completion(frameToMap(frame))
      return
    }
    // Wait briefly for first frame
    if !isCapturing {
      completion(nil)
      return
    }
    let waitBudget = max(1.2, throttleInterval * 1.5)
    let start = CACurrentMediaTime()
    func spin() {
      if let frame = self.latestFrame { completion(self.frameToMap(frame)); return }
      if CACurrentMediaTime() - start > waitBudget { completion(nil); return }
      usleep(50_000)
      spin()
    }
    processingQueue.async { spin() }
  }

  private func handleVideoSample(_ sampleBuffer: CMSampleBuffer) {
    let now = CACurrentMediaTime()
    if now - lastFrameAt < throttleInterval { return }
    lastFrameAt = now

    guard let pb = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
    let ci = CIImage(cvPixelBuffer: pb)
    let w = ci.extent.width
    let h = ci.extent.height
    let scaleFactor = min(maxDimension / max(w, h), 1.0)
    let scaled: CIImage
    if scaleFactor < 1.0 {
      let t = CGAffineTransform(scaleX: scaleFactor, y: scaleFactor)
      scaled = ci.transformed(by: t)
    } else {
      scaled = ci
    }
    guard let cg = ciContext.createCGImage(scaled, from: scaled.extent) else { return }
    let ui = UIImage(cgImage: cg)
    guard let data = ui.jpegData(compressionQuality: jpegQuality) else { return }

    let width = Int(scaled.extent.width.rounded())
    let height = Int(scaled.extent.height.rounded())
    let scale = UIScreen.main.scale
    let ts = Int64(Date().timeIntervalSince1970 * 1000)

    latestFrame = (data, width, height, scale, ts)
  }

  private func frameToMap(_ frame: (data: Data, width: Int, height: Int, scale: CGFloat, ts: Int64)) -> [String: Any] {
    return [
      "jpegBytes": FlutterStandardTypedData(bytes: frame.data),
      "width": frame.width,
      "height": frame.height,
      "pixelRatio": frame.scale,
      "timestampMs": frame.ts,
    ]
  }

  // MARK: - Recording
  private func computeOutputSize(sampleBuffer: CMSampleBuffer, config: RecordingConfig) -> (Int, Int) {
    guard let pb = CMSampleBufferGetImageBuffer(sampleBuffer) else { return (960, 540) }
    let sampleW = CGFloat(CVPixelBufferGetWidth(pb))
    let sampleH = CGFloat(CVPixelBufferGetHeight(pb))
    let aspect = sampleW / sampleH

    if config.resolution == "screenNative" {
      return (Int(sampleW), Int(sampleH))
    }

    // Define target long edge for named presets
    let targetLong: CGFloat
    switch config.resolution {
    case "720p": targetLong = 1280
    case "540p": fallthrough
    default: targetLong = 960
    }

    let outW: Int
    let outH: Int
    if aspect >= 1.0 {
      // Landscape: width is long edge
      outW = Int(targetLong.rounded())
      outH = Int((targetLong / aspect).rounded())
    } else {
      // Portrait: height is long edge
      outH = Int(targetLong.rounded())
      outW = Int((targetLong * aspect).rounded())
    }
    return (max(outW, 2), max(outH, 2))
  }

  private func ensureWriterReadyForFirstSample(_ sampleBuffer: CMSampleBuffer) {
    guard assetWriter == nil, let config = recordingConfig else { return }

    let documentsPath = NSSearchPathForDirectoriesInDomains(.documentDirectory, .userDomainMask, true)[0]
    let url = URL(fileURLWithPath: documentsPath).appendingPathComponent("screen_\(Int(Date().timeIntervalSince1970)).mp4")

    do {
      let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
      let useHEVC = config.codec == "hevc" && AVAssetExportSession.allExportPresets().contains(AVAssetExportPresetHEVCHighestQuality)
      let codecKey: AVVideoCodecType = useHEVC ? .hevc : .h264

      let (w, h) = computeOutputSize(sampleBuffer: sampleBuffer, config: config)
      var videoSettings: [String: Any] = [
        AVVideoCodecKey: codecKey,
        AVVideoWidthKey: w,
        AVVideoHeightKey: h,
        AVVideoCompressionPropertiesKey: [
          AVVideoAverageBitRateKey: NSNumber(value: (config.bitrateKbps ?? (useHEVC ? 1800 : 3000)) * 1000),
          AVVideoMaxKeyFrameIntervalDurationKey: 2.0,
        ]
      ]
      // Preserve aspect when scaling
      videoSettings[AVVideoScalingModeKey] = AVVideoScalingModeResizeAspect

      let format = CMSampleBufferGetFormatDescription(sampleBuffer)
      let input = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings, sourceFormatHint: format)
      input.expectsMediaDataInRealTime = true
      guard writer.canAdd(input) else { return }
      writer.add(input)
      assetWriter = writer
      assetWriterInput = input
      recordingStartEpoch = Date().timeIntervalSince1970
      writer.startWriting()
      // Start session at the PTS of the first received sample to avoid black/long artifacts
      let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
      writer.startSession(atSourceTime: pts)
      sessionStarted = true
    } catch {
      print("asset writer init error: \(error)")
    }
  }

  private func appendToWriter(_ sampleBuffer: CMSampleBuffer) {
    ensureWriterReadyForFirstSample(sampleBuffer)
    guard let input = assetWriterInput, let writer = assetWriter else { return }
    if writer.status == .failed || writer.status == .cancelled || writer.status == .unknown { return }
    if input.isReadyForMoreMediaData {
      input.append(sampleBuffer)
    }
  }

  private func finishWriterIfNeeded(_ completion: @escaping () -> Void) {
    guard let writer = assetWriter else { completion(); return }
    assetWriterInput?.markAsFinished()
    writer.finishWriting { [weak self] in
      guard let self = self else { return }
      let url = writer.outputURL
      let startEpoch = self.recordingStartEpoch ?? Date().timeIntervalSince1970
      let saveToPhotos = self.recordingConfig?.saveToCameraRoll ?? false
      self.assetWriter = nil
      self.assetWriterInput = nil
      self.recordingConfig = nil
      self.recordingStartEpoch = nil
      self.sessionStarted = false

      if saveToPhotos {
        self.saveToCameraRoll(url: url) { saved, localId in
          DispatchQueue.main.async { self.onRecordingFinished?(url, startEpoch, saved, localId) }
          completion()
        }
      } else {
        DispatchQueue.main.async { self.onRecordingFinished?(url, startEpoch, false, nil) }
        completion()
      }
    }
  }

  private func saveToCameraRoll(url: URL, completion: @escaping (Bool, String?) -> Void) {
    if #available(iOS 14, *) {
      PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
        guard status == .authorized || status == .limited else {
          completion(false, nil)
          return
        }
        self.performSaveToPhotos(url: url, completion: completion)
      }
    } else {
      PHPhotoLibrary.requestAuthorization { status in
        guard status == .authorized else {
          completion(false, nil)
          return
        }
        self.performSaveToPhotos(url: url, completion: completion)
      }
    }
  }

  private func performSaveToPhotos(url: URL, completion: @escaping (Bool, String?) -> Void) {
    var localId: String?
    PHPhotoLibrary.shared().performChanges({
      let req = PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: url)
      if let placeholder = req?.placeholderForCreatedAsset {
        localId = placeholder.localIdentifier
      }
    }, completionHandler: { success, error in
      if let error = error { print("Photos save error: \(error)") }
      completion(success, localId)
    })
  }

  private func resolutionPixels(_ key: String) -> (Int, Int) {
    switch key {
    case "540p": return (960, 540)
    case "720p": return (1280, 720)
    case "screenNative":
      let b = UIScreen.main.nativeBounds
      return (Int(b.width), Int(b.height))
    default: return (960, 540)
    }
  }
}
