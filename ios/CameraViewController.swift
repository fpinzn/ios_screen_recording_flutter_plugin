/*
See the LICENSE.txt file for this sample's licensing information.

Abstract:
The app's main view controller object.
*/

import UIKit
import AVFoundation
import Vision
import SwiftUI
import ReplayKit
import VideoToolbox

final class CameraViewController: UIViewController {
    private let dispatchQueueML = DispatchQueue(label: "com.dognito.dispatchqueueml")
    private let recordingQueue = DispatchQueue(label: "co.dognito.dispatchqueuerecording")

    private var cameraSession: AVCaptureSession?
    var cameraType: String?
    var cameraPosition: String?
    private let cameraVideoRecorder: CameraVideoRecorder
    private let animalPoseDetector: AnimalPoseDetector
    private let recordVideo: Bool
    private var videoCaptureDelegate: VideoCaptureDelegate?
    private var videoDataOutput: AVCaptureVideoDataOutput?
    private var audioDataOutput: AVCaptureAudioDataOutput?

    // Persistent ReplayKit frame feed
    private var isReplayKitRunning = false
    private let replayKitQueue = DispatchQueue(label: "co.dognito.replaykit", qos: .userInitiated)
    private let replayKitCIContext = CIContext()
    private var latestFrameData: Data?
    private var lastReplayKitFrameTime: CFTimeInterval = 0
    private let maxThumbnailDimension: CGFloat = 320
    private var throttleIntervalSec: Double = 1.0 / 3.0
    private var streamPluginRef: AnimalPoseStream?
    private var recordScreenVideo: Bool = false
    private var isScreenCaptureEnabled: Bool = false

    func configureScreenCapture(enable: Bool, updateIntervalMs screenCaptureIntervalMs: Int) {
        throttleIntervalSec = max(Double(screenCaptureIntervalMs) / 1000.0, 0.05)
        isScreenCaptureEnabled = enable
        print("⚙️ configureScreenCapture: enable=\(enable) interval=\(throttleIntervalSec)s")
        if enable {
            startReplayKitFeedIfNeeded()
        } else {
            stopReplayKitFeedIfRunning()
        }
    }

    init(recordVideo: Bool, debug: Bool, cameraVideoRecorder: CameraVideoRecorder, animalPoseDetector: AnimalPoseDetector, streamPlugin: AnimalPoseStream? = nil, recordScreenVideo: Bool = false) {
        self.recordVideo = recordVideo
        self.cameraVideoRecorder = cameraVideoRecorder
        self.animalPoseDetector = animalPoseDetector
        self.streamPluginRef = streamPlugin
        self.recordScreenVideo = recordScreenVideo
        super.init(nibName: nil, bundle: nil)
        
        // Initialize video capture delegate after super.init()
        self.videoCaptureDelegate = VideoCaptureDelegate(
            cameraVideoRecorder: recordVideo ? cameraVideoRecorder : nil,
            animalPoseDetector: animalPoseDetector
        )
        
        // Set the controller reference in the recorder so it can remove outputs
        if recordVideo {
            cameraVideoRecorder.setCameraController(self)
        }
        NSLog("CameraViewController initialized with recordVideo: \(recordVideo)")
        
        // Prepare camera session in background
        DispatchQueue.global(qos: .userInteractive).async { [weak self] in
            do {
                try self?.prepareAVSessionInBackground()
            } catch {
                NSLog("Failed to prepare AV session in background: \(error)")
            }
        }
    }

    required init?(coder aDecoder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        
        if recordVideo {
            UIApplication.shared.isIdleTimerDisabled = true
            
            NSLog("🚩 recordVideo = \(recordVideo)")
            
            // Start recording in a background thread to avoid blocking the UI
            DispatchQueue.global(qos: .userInitiated).async {
                let t0 = CFAbsoluteTimeGetCurrent()
                self.cameraVideoRecorder.startRecording(deviceOrientation: UIDevice.current.orientation)
                NSLog("⏱ startRecording() returned in \(CFAbsoluteTimeGetCurrent() - t0)s")
            }
        }
    }

    let cameraQueue = DispatchQueue(
        label: "CameraOutput",
        qos: .userInteractive
        )
    override func loadView() {
        NSLog("load view")
        view.self = CameraView()
    }
    var cameraView: CameraView {
        (view as? CameraView)!
      }
    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        NSLog("viewDidAppear")
        
        // Ensure camera session is prepared first
        do {
            if cameraSession == nil {
                NSLog("Preparing AV session...")
                try prepareAVSessionInBackground()
                
                // Wait for session to be ready
                DispatchQueue.main.async { [weak self] in
                    guard let self = self else { return }
                    self.setupPreviewLayer()
                }
            } else {
                setupPreviewLayer()
            }
        } catch {
            NSLog("Failed to prepare camera session: \(error.localizedDescription)")
        }
        
        // Only start ReplayKit if explicitly enabled via configureScreenCapture
        if isScreenCaptureEnabled {
            startReplayKitFeedIfNeeded()
        }
    }
    
    private func setupPreviewLayer() {
        NSLog("Setting up preview layer...")
        guard let session = cameraSession else {
            NSLog("Cannot setup preview layer - camera session is nil")
            return
        }
        
        // Setup the preview layer on main thread
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            
            self.cameraView.previewLayer.session = session
            self.cameraView.previewLayer.videoGravity = .resizeAspectFill
            
            if self.cameraView.previewLayer.superlayer == nil {
                self.view.layer.insertSublayer(self.cameraView.previewLayer, at: 0)
            }
            
            AnimalPoseDetector.sharedPreviewLayer = self.cameraView.previewLayer
            
            NSLog("Preview layer setup complete. Starting camera session...")
            
            // Start the session on a background thread
            DispatchQueue.global(qos: .userInteractive).async {
                session.startRunning()
                NSLog("Camera session is now running")
            }
        }
    }
    override func viewWillDisappear(_ animated: Bool) {
        NSLog("viewWillDisappear")

        cameraSession?.stopRunning()
        stopReplayKitFeedIfRunning()

         if recordVideo {
            UIApplication.shared.isIdleTimerDisabled = false
            cameraVideoRecorder.stopRecording()
        }

        // If we were recording screen, finalize and emit event
        finalizeScreenRecordingIfNeeded()

        super.viewWillDisappear(animated)
    }
    
    private func prepareAVSessionInBackground() throws {
        guard cameraSession == nil else {
            NSLog("Camera session already exists")
            return
        }
        
        NSLog("Starting camera session preparation...")
        let session = AVCaptureSession()
        var currentCamera: AVCaptureDevice?
        var discoverySession: AVCaptureDevice.DiscoverySession
        
        session.beginConfiguration()
        session.sessionPreset = AVCaptureSession.Preset.high
        
        let cameraPositionInt = cameraPositionFromString(cameraPosition)
        
        // Configure camera discovery session
        if let cameraType = cameraType {
            let selectedCamera = getDeviceTypeFromSettings(cameraTypeString: cameraType)
            discoverySession = AVCaptureDevice.DiscoverySession(
                deviceTypes: [selectedCamera, .builtInUltraWideCamera, .builtInWideAngleCamera,
                            .builtInTripleCamera, .builtInDualWideCamera, .builtInTelephotoCamera],
                mediaType: .video,
                position: cameraPositionInt
            )
        } else {
            discoverySession = AVCaptureDevice.DiscoverySession(
                deviceTypes: [.builtInUltraWideCamera, .builtInWideAngleCamera,
                            .builtInTripleCamera, .builtInDualWideCamera, .builtInTelephotoCamera],
                mediaType: .video,
                position: cameraPositionInt
            )
        }
        
        guard let captureDevice = discoverySession.devices.first else {
            throw NSError(domain: "CameraError", code: -1, userInfo: [NSLocalizedDescriptionKey: "No suitable camera device found"])
        }
        
        currentCamera = captureDevice
        do {
            try currentCamera!.lockForConfiguration()
            currentCamera!.videoZoomFactor = 1.0 // Zoom out as far as possible
            currentCamera!.unlockForConfiguration()
        } catch {
            NSLog("Failed to configure camera device: \(error)")
            throw error
        }
        
        guard let deviceInput = try? AVCaptureDeviceInput(device: currentCamera!) else {
            throw NSError(domain: "CameraError", code: -2, userInfo: [NSLocalizedDescriptionKey: "Failed to create camera input"])
        }
        
        guard session.canAddInput(deviceInput) else {
            throw NSError(domain: "CameraError", code: -3, userInfo: [NSLocalizedDescriptionKey: "Cannot add camera input to session"])
        }
        
        session.addInput(deviceInput)
        
        // Add audio input if needed
        if let audioDevice = AVCaptureDevice.default(for: .audio) {
            do {
                let audioInput = try AVCaptureDeviceInput(device: audioDevice)
                if session.canAddInput(audioInput) {
                    session.addInput(audioInput)
                    NSLog("Added audio input to capture session")
                }
            } catch {
                NSLog("Failed to add audio input: \(error)")
                // Continue without audio - not critical
            }
        }
        
        let dataOutput = AVCaptureVideoDataOutput()
        guard session.canAddOutput(dataOutput) else {
            throw NSError(domain: "CameraError", code: -4, userInfo: [NSLocalizedDescriptionKey: "Cannot add video output to session"])
        }
        
        session.addOutput(dataOutput)
        self.videoDataOutput = dataOutput
        
        guard let delegate = videoCaptureDelegate else {
            throw NSError(domain: "CameraError", code: -5, userInfo: [NSLocalizedDescriptionKey: "Video capture delegate is nil"])
        }
        
        dataOutput.setSampleBufferDelegate(delegate, queue: cameraQueue)
        dataOutput.alwaysDiscardsLateVideoFrames = true
        
        // Setup audio output
        let audioOutput = AVCaptureAudioDataOutput()
        audioOutput.setSampleBufferDelegate(delegate, queue: DispatchQueue(label: "audioQueue"))
        
        if session.canAddOutput(audioOutput) {
            session.addOutput(audioOutput)
            self.audioDataOutput = audioOutput
            NSLog("Added audio output to capture session")
        } else {
            NSLog("Could not add audio output to capture session")
        }
        
        session.commitConfiguration()
        NSLog("Camera session preparation completed successfully")
        
        cameraSession = session
    }
    
    func getDeviceTypeFromSettings (cameraTypeString: String) -> AVCaptureDevice.DeviceType{
        let deviceType: AVCaptureDevice.DeviceType
        switch cameraTypeString {
        case "wide":
            deviceType = .builtInWideAngleCamera
        case "ultrawide":
            deviceType = .builtInUltraWideCamera
        case "telephoto":
            deviceType = .builtInTelephotoCamera
        default:
            fatalError("Unknown camera type")
        }
        return deviceType
    }
    // in your ViewController that creates the preview
    override func viewDidLayoutSubviews() {
      super.viewDidLayoutSubviews()
      cameraView.previewLayer.frame = view.bounds
    NSLog("Preview size = \(cameraView.previewLayer.bounds.size)")

      AnimalPoseDetector.sharedPreviewLayer = cameraView.previewLayer
    }
    
    func removeDataOutputs() {
        print("🛑 CameraViewController: Removing data outputs from session")
        guard let session = cameraSession else {
            print("❌ No camera session available")
            return
        }
        
        session.beginConfiguration()
        
        if let videoOutput = videoDataOutput {
            session.removeOutput(videoOutput)
            videoDataOutput = nil
            print("✅ Removed video data output")
        }
        
        if let audioOutput = audioDataOutput {
            session.removeOutput(audioOutput)
            audioDataOutput = nil
            print("✅ Removed audio data output")
        }
        
        session.commitConfiguration()
        print("✅ All data outputs removed, camera preview continues")
    }

    // MARK: - Persistent ReplayKit capture
    private func startReplayKitFeedIfNeeded() {
        guard !isReplayKitRunning else { return }
        let recorder = RPScreenRecorder.shared()
        guard recorder.isAvailable else {
            print("❌ ReplayKit feed not available (will retry when requested)")
            return
        }
        recorder.isMicrophoneEnabled = false
        print("▶️ Starting ReplayKit frame feed…")
        recorder.startCapture(handler: { [weak self] sample, type, error in
            guard let self = self else { return }
            if let error = error {
                print("❌ ReplayKit handler error: \(error.localizedDescription)")
                return
            }
            guard type == .video, let pbSample = sample as CMSampleBuffer? else { return }
            self.appendToScreenWriter(pbSample)
            guard let pb = CMSampleBufferGetImageBuffer(sample) else { return }

            // Throttle according to configured interval
            let now = CACurrentMediaTime()
            if now - self.lastReplayKitFrameTime < self.throttleIntervalSec { return }
            self.lastReplayKitFrameTime = now

            self.replayKitQueue.async { [weak self] in
                guard let self = self else { return }
                autoreleasepool {
                    let ci = CIImage(cvPixelBuffer: pb)
                    let w = ci.extent.width
                    let h = ci.extent.height
                    let scale = min(self.maxThumbnailDimension / max(w, h), 1.0)
                    let scaledImage: CIImage
                    if scale < 1.0 {
                        let transform = CGAffineTransform(scaleX: scale, y: scale)
                        scaledImage = ci.transformed(by: transform)
                    } else {
                        scaledImage = ci
                    }
                    if let cg = self.replayKitCIContext.createCGImage(scaledImage, from: scaledImage.extent) {
                        let ui = UIImage(cgImage: cg)
                        self.latestFrameData = ui.jpegData(compressionQuality: 0.5)
                    }
                }
            }
        }, completionHandler: { error in
            if let error = error {
                print("❌ Failed to start ReplayKit feed: \(error.localizedDescription)")
                self.isReplayKitRunning = false
            } else {
                self.isReplayKitRunning = true
                print("✅ ReplayKit frame feed started")
                self.startScreenWriterIfNeeded()
            }
        })
    }

    private func stopReplayKitFeedIfRunning() {
        guard isReplayKitRunning else { return }
        print("🛑 Stopping ReplayKit frame feed…")
        RPScreenRecorder.shared().stopCapture { error in
            if let error = error {
                print("⚠️ stopCapture error: \(error.localizedDescription)")
            }
        }
        isReplayKitRunning = false
        latestFrameData = nil
        lastReplayKitFrameTime = 0
    }

    // Method to return latest cached frame; if enabled, wait briefly for first frame
    func captureView() -> Data? {
        if let data = latestFrameData {
            return data
        }
        if isScreenCaptureEnabled {
            print("📸 captureView(): no cached frame; ensuring ReplayKit feed and waiting…")
            startReplayKitFeedIfNeeded()
            // Wait up to max(2s, 1.5 * throttleInterval)
            let waitBudget = max(2.0, throttleIntervalSec * 1.5)
            let start = CACurrentMediaTime()
            while CACurrentMediaTime() - start < waitBudget {
                if let data = latestFrameData { return data }
                usleep(50_000)
            }
            print("⚠️ captureView(): timed out waiting for first frame (waited \(waitBudget)s)")
        } else {
            print("⚠️ captureView(): screen capture disabled; no frame available")
        }
        return latestFrameData
    }

    func grabScreenFrame(of targetView: UIView, completion: @escaping (CGImage?) -> Void) {
        let recorder = RPScreenRecorder.shared()
        recorder.isMicrophoneEnabled = false
        
        var gotFrame = false
        recorder.startCapture(handler: { sample, type, err in
            guard err == nil, type == .video, !gotFrame,
                  let pb = CMSampleBufferGetImageBuffer(sample) else { return }
            
            // Convert to CGImage
            var cg: CGImage?
            VTCreateCGImageFromCVPixelBuffer(pb, options: nil, imageOut: &cg)
            guard let fullImage = cg else { return }
            
            DispatchQueue.main.async {
                guard let window = targetView.window else { completion(nil); return }
                // Convert view rect -> window points -> pixels
                let rectInWindow = targetView.convert(targetView.bounds, to: window)
                let scale = UIScreen.main.scale
                let crop = CGRect(x: rectInWindow.minX*scale,
                                y: rectInWindow.minY*scale,
                                width: rectInWindow.width*scale,
                                height: rectInWindow.height*scale)
                
                if let cropped = fullImage.cropping(to: crop) {
                    gotFrame = true
                    RPScreenRecorder.shared().stopCapture { _ in }
                    completion(cropped)
                }
            }
        }, completionHandler: { err in
            if let err = err { print("ReplayKit startCapture error:", err) }
        })
    }
    
    // MARK: - Screen video recording support (mirror camera video event)
    private var screenWriter: AVAssetWriter?
    private var screenWriterInput: AVAssetWriterInput?
    private var screenRecordingStartEpoch: TimeInterval?

    private func startScreenWriterIfNeeded() {
        guard recordScreenVideo, screenWriter == nil else { return }
        let documentsPath = NSSearchPathForDirectoriesInDomains(.documentDirectory, .userDomainMask, true)[0]
        let url = URL(fileURLWithPath: documentsPath).appendingPathComponent("screen_\(Int(Date().timeIntervalSince1970)).mp4")
        do {
            let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
            let videoSettings: [String: Any] = [
                AVVideoCodecKey: AVVideoCodecType.h264,
                AVVideoWidthKey: Int(UIScreen.main.bounds.width),
                AVVideoHeightKey: Int(UIScreen.main.bounds.height)
            ]
            let input = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
            input.expectsMediaDataInRealTime = true
            guard writer.canAdd(input) else { return }
            writer.add(input)
            screenWriter = writer
            screenWriterInput = input
            screenRecordingStartEpoch = Date().timeIntervalSince1970
            writer.startWriting()
            writer.startSession(atSourceTime: .zero)
            print("🎥 Screen writer started at: \(url.path)")
        } catch {
            print("❌ Failed to init screen writer: \(error)")
        }
    }

    private func appendToScreenWriter(_ sampleBuffer: CMSampleBuffer) {
        guard recordScreenVideo, let input = screenWriterInput, input.isReadyForMoreMediaData else { return }
        input.append(sampleBuffer)
    }

    private func finalizeScreenRecordingIfNeeded() {
        guard recordScreenVideo, let writer = screenWriter, let startEpoch = screenRecordingStartEpoch else { return }
        screenWriterInput?.markAsFinished()
        writer.finishWriting { [weak self] in
            guard let self = self else { return }
            let url = writer.outputURL
            self.screenWriter = nil
            self.screenWriterInput = nil
            self.screenRecordingStartEpoch = nil
            // Emit event via stream
            var eventData: [String: Any] = [
                "videoFileUrl": url.absoluteString
            ]
            let timestampMs = Int64(startEpoch * 1000)
            eventData["videoFileStartTimestamp"] = timestampMs
            let payload: [String: Any] = [
                "type": "screen_recording",
                "data": eventData
            ]
            if let jsonData = try? JSONSerialization.data(withJSONObject: payload, options: []), let jsonStr = String(data: jsonData, encoding: .utf8) {
                self.streamPluginRef?.sendDataToFlutter(data: jsonStr)
                print("📹 Screen recording event sent: \(jsonStr)")
            }
        }
    }
    
    deinit {
        NotificationCenter.default.removeObserver(self, name: UIDevice.orientationDidChangeNotification, object: nil)
        if cameraSession?.isRunning == true {
            cameraSession?.stopRunning()
        }
        stopReplayKitFeedIfRunning()
        cameraSession = nil

    }
}

func cameraPositionFromString(_ string: String?) -> AVCaptureDevice.Position {
    switch string {
    case "front":
        return .front
    case "back":
        return .back
    default:
        return .back
    }
}
