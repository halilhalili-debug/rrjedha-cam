import Foundation
import AVFoundation
import UIKit

/// Informacion për kamerën aktive, për ndërfaqen.
struct CameraInfo: Equatable {
    var position: AVCaptureDevice.Position = .back
    var minZoom: CGFloat = 1
    var maxZoom: CGFloat = 1
    var zoomPresets: [CGFloat] = [1]
    var hasTorch = false
    var minExposureBias: Float = -2
    var maxExposureBias: Float = 2
    var captureFps: Double = 30
    var formatText = ""
}

/// Menaxhon AVCaptureSession: kamerën (para/mbrapa, zoom, fokus, ekspozim, dritë) dhe mikrofonin.
final class CaptureManager: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, AVCaptureAudioDataOutputSampleBufferDelegate {
    struct Config: Equatable {
        var position: AVCaptureDevice.Position = .back
        /// Përmasat minimale në orientimin natyral të sensorit (horizontal), p.sh. 1920×1080.
        var width: Int32 = 1920
        var height: Int32 = 1080
        var fps: Double = 30
        var stabilization: AVCaptureVideoStabilizationMode = .off
        var orientation: AVCaptureVideoOrientation = .landscapeRight
        var mirrorFront = false
    }

    let session = AVCaptureSession()
    /// Radha e videos: aty vijnë kuadrot e kamerës dhe aty punon edhe enkoderi video.
    let videoQueue = DispatchQueue(label: "rrjedha.capture.video", qos: .userInteractive)
    /// Radha e audios: aty vijnë buffer-at e mikrofonit dhe aty punon enkoderi AAC.
    let audioQueue = DispatchQueue(label: "rrjedha.capture.audio", qos: .userInteractive)
    private let sessionQueue = DispatchQueue(label: "rrjedha.capture.session")

    private let videoOutput = AVCaptureVideoDataOutput()
    private let audioOutput = AVCaptureAudioDataOutput()
    private var videoInput: AVCaptureDeviceInput?
    private var audioInput: AVCaptureDeviceInput?
    private var device: AVCaptureDevice?
    private var config = Config()
    /// Faktori i zoom-it të pajisjes që i korrespondon "1×" (kamera kryesore) në kamerat virtuale.
    private var zoomMultiplier: CGFloat = 1
    private var observers: [NSObjectProtocol] = []

    var onVideoSample: ((CMSampleBuffer) -> Void)?
    var onAudioSample: ((CMSampleBuffer) -> Void)?
    var onCameraInfo: ((CameraInfo) -> Void)?
    var onError: ((String) -> Void)?
    var onConfigured: (() -> Void)?

    override init() {
        super.init()
        // Emrat si tekst: emri Swift i këtyre konstanteve ndryshon mes versioneve të SDK-së.
        let center = NotificationCenter.default
        let runtimeError = Notification.Name("AVCaptureSessionRuntimeErrorNotification")
        let interruptionEnded = Notification.Name("AVCaptureSessionInterruptionEndedNotification")
        observers.append(center.addObserver(forName: runtimeError, object: session, queue: nil) { [weak self] note in
            guard let self else { return }
            let error = note.userInfo?["AVCaptureSessionErrorKey"] as? AVError
            if error?.code != .mediaServicesWereReset {
                self.onError?("Kamera ndaloi papritur. Po provohet sërish…")
            }
            self.startRunning()
        })
        observers.append(center.addObserver(forName: interruptionEnded, object: session, queue: nil) { [weak self] _ in
            self?.startRunning()
        })
    }

    deinit {
        observers.forEach { NotificationCenter.default.removeObserver($0) }
    }

    // MARK: - Konfigurimi

    func configure(_ newConfig: Config) {
        sessionQueue.async {
            self.config = newConfig
            self.session.beginConfiguration()
            if self.session.canSetSessionPreset(.inputPriority) {
                self.session.sessionPreset = .inputPriority
            }
            self.setupAudioIfNeeded()
            self.setupVideo()
            self.setupOutputsIfNeeded()
            self.applyConnectionSettings()
            self.session.commitConfiguration()
            self.publishInfo()
            self.onConfigured?()
        }
    }

    func switchCamera() {
        var newConfig = config
        newConfig.position = config.position == .back ? .front : .back
        configure(newConfig)
    }

    func startRunning() {
        sessionQueue.async {
            if !self.session.isRunning { self.session.startRunning() }
        }
    }

    func stopRunning() {
        sessionQueue.async {
            if self.session.isRunning { self.session.stopRunning() }
        }
    }

    private func setupAudioIfNeeded() {
        guard audioInput == nil, let microphone = AVCaptureDevice.default(for: .audio) else { return }
        do {
            let input = try AVCaptureDeviceInput(device: microphone)
            if session.canAddInput(input) {
                session.addInput(input)
                audioInput = input
            }
        } catch {
            onError?("Mikrofoni nuk është i disponueshëm (kontrollo lejet). Transmetimi do të jetë pa zë.")
        }
    }

    private func setupVideo() {
        if let existing = videoInput {
            session.removeInput(existing)
            videoInput = nil
        }
        let (selectedDevice, selectedFormat) = Self.selectDevice(position: config.position,
                                                                 width: config.width,
                                                                 height: config.height,
                                                                 fps: config.fps)
        guard let camera = selectedDevice else {
            onError?("Kamera nuk u gjet në këtë pajisje.")
            return
        }
        do {
            let input = try AVCaptureDeviceInput(device: camera)
            guard session.canAddInput(input) else {
                onError?("Kamera nuk mund të shtohet në sesion.")
                return
            }
            session.addInput(input)
            videoInput = input
            device = camera

            try camera.lockForConfiguration()
            if let selectedFormat { camera.activeFormat = selectedFormat }
            let fps = Self.supportedFps(camera.activeFormat, desired: config.fps)
            let frameDuration = CMTime(value: 1, timescale: CMTimeScale(fps))
            camera.activeVideoMinFrameDuration = frameDuration
            camera.activeVideoMaxFrameDuration = frameDuration

            zoomMultiplier = Self.mainLensZoomFactor(camera)
            camera.videoZoomFactor = min(max(zoomMultiplier, camera.minAvailableVideoZoomFactor), camera.maxAvailableVideoZoomFactor)
            if camera.isFocusModeSupported(.continuousAutoFocus) { camera.focusMode = .continuousAutoFocus }
            if camera.isExposureModeSupported(.continuousAutoExposure) { camera.exposureMode = .continuousAutoExposure }
            if camera.isLowLightBoostSupported { camera.automaticallyEnablesLowLightBoostWhenAvailable = true }
            camera.isSubjectAreaChangeMonitoringEnabled = false
            camera.unlockForConfiguration()
        } catch {
            onError?("Kamera nuk u konfigurua: \(error.localizedDescription)")
        }
    }

    private func setupOutputsIfNeeded() {
        if !session.outputs.contains(videoOutput) {
            // 420v (video range) është formati standard për H.264/HEVC në transmetim.
            videoOutput.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange]
            videoOutput.alwaysDiscardsLateVideoFrames = true
            videoOutput.setSampleBufferDelegate(self, queue: videoQueue)
            if session.canAddOutput(videoOutput) { session.addOutput(videoOutput) }
        }
        if !session.outputs.contains(audioOutput) {
            audioOutput.setSampleBufferDelegate(self, queue: audioQueue)
            if session.canAddOutput(audioOutput) { session.addOutput(audioOutput) }
        }
    }

    private func applyConnectionSettings() {
        guard let connection = videoOutput.connection(with: .video) else { return }
        if connection.isVideoOrientationSupported {
            connection.videoOrientation = config.orientation
        }
        if connection.isVideoMirroringSupported {
            connection.automaticallyAdjustsVideoMirroring = false
            connection.isVideoMirrored = config.position == .front && config.mirrorFront
        }
        if connection.isVideoStabilizationSupported {
            connection.preferredVideoStabilizationMode = config.stabilization
        }
    }

    private func publishInfo() {
        guard let camera = device else { return }
        var info = CameraInfo()
        info.position = config.position
        let maxDevice = min(camera.maxAvailableVideoZoomFactor, zoomMultiplier * 10)
        info.minZoom = camera.minAvailableVideoZoomFactor / zoomMultiplier
        info.maxZoom = max(info.minZoom, maxDevice / zoomMultiplier)

        var presets: [CGFloat] = []
        if zoomMultiplier > 1 { presets.append(1 / zoomMultiplier) }
        presets.append(1)
        for factor in camera.virtualDeviceSwitchOverVideoZoomFactors {
            let display = CGFloat(factor.doubleValue) / zoomMultiplier
            if display > 1.01 && display <= info.maxZoom { presets.append(display) }
        }
        if !presets.contains(where: { abs($0 - 2) < 0.05 }) && info.maxZoom >= 2 { presets.append(2) }
        info.zoomPresets = presets.sorted()

        info.hasTorch = camera.hasTorch && camera.isTorchModeSupported(.on)
        info.minExposureBias = max(camera.minExposureTargetBias, -3)
        info.maxExposureBias = min(camera.maxExposureTargetBias, 3)
        info.captureFps = Self.supportedFps(camera.activeFormat, desired: config.fps)
        let dims = CMVideoFormatDescriptionGetDimensions(camera.activeFormat.formatDescription)
        info.formatText = "\(dims.width)×\(dims.height)"
        onCameraInfo?(info)
    }

    // MARK: - Zgjedhja e kamerës dhe formatit

    static func selectDevice(position: AVCaptureDevice.Position, width: Int32, height: Int32, fps: Double)
        -> (AVCaptureDevice?, AVCaptureDevice.Format?) {
        let types: [AVCaptureDevice.DeviceType] = position == .back
            ? [.builtInTripleCamera, .builtInDualWideCamera, .builtInDualCamera, .builtInWideAngleCamera]
            : [.builtInWideAngleCamera]
        var fallback: AVCaptureDevice?
        for type in types {
            guard let candidate = AVCaptureDevice.default(type, for: .video, position: position) else { continue }
            if fallback == nil { fallback = candidate }
            if let format = bestFormat(candidate, width: width, height: height, fps: fps) {
                return (candidate, format)
            }
        }
        // Asnjë format me fps-në e kërkuar: merr formatin më të mirë me fps më të ulët.
        if let camera = fallback {
            return (camera, bestFormat(camera, width: width, height: height, fps: 1))
        }
        return (nil, nil)
    }

    static func bestFormat(_ camera: AVCaptureDevice, width: Int32, height: Int32, fps: Double) -> AVCaptureDevice.Format? {
        let videoRange = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        let fullRange = kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
        let candidates = camera.formats.filter { format in
            let dims = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
            let subtype = CMFormatDescriptionGetMediaSubType(format.formatDescription)
            guard subtype == videoRange || subtype == fullRange else { return false }
            guard dims.width * 9 == dims.height * 16, dims.width >= width, dims.height >= height else { return false }
            return format.videoSupportedFrameRateRanges.contains { $0.maxFrameRate + 0.01 >= fps }
        }
        return candidates.min { a, b in
            let da = CMVideoFormatDescriptionGetDimensions(a.formatDescription)
            let db = CMVideoFormatDescriptionGetDimensions(b.formatDescription)
            if da.width != db.width { return da.width < db.width }
            let aVideo = CMFormatDescriptionGetMediaSubType(a.formatDescription) == videoRange
            let bVideo = CMFormatDescriptionGetMediaSubType(b.formatDescription) == videoRange
            if aVideo != bVideo { return aVideo }
            return false
        }
    }

    static func supportedFps(_ format: AVCaptureDevice.Format, desired: Double) -> Double {
        let maxRate = format.videoSupportedFrameRateRanges.map { $0.maxFrameRate }.max() ?? 30
        let minRate = format.videoSupportedFrameRateRanges.map { $0.minFrameRate }.min() ?? 1
        return max(min(desired, floor(maxRate)), ceil(minRate))
    }

    /// Në kamerat virtuale me ultra-wide, faktori 1.0 është ultra-wide; "1×" e përdoruesit është kamera kryesore.
    static func mainLensZoomFactor(_ camera: AVCaptureDevice) -> CGFloat {
        guard camera.isVirtualDevice,
              camera.constituentDevices.contains(where: { $0.deviceType == .builtInUltraWideCamera }),
              let first = camera.virtualDeviceSwitchOverVideoZoomFactors.first else { return 1 }
        return CGFloat(first.doubleValue)
    }

    // MARK: - Kontrollet e kamerës

    private func withDevice(_ body: @escaping (AVCaptureDevice) -> Void) {
        sessionQueue.async {
            guard let camera = self.device else { return }
            do {
                try camera.lockForConfiguration()
                body(camera)
                camera.unlockForConfiguration()
            } catch {
                self.onError?("Kamera nuk pranoi ndryshimin.")
            }
        }
    }

    /// Zoom-i në vlera "për përdoruesin" (0.5×, 1×, 2× …).
    func setZoom(_ display: CGFloat, animated: Bool) {
        let multiplier = zoomMultiplier
        withDevice { camera in
            let maxFactor = min(camera.maxAvailableVideoZoomFactor, multiplier * 10)
            let target = min(max(display * multiplier, camera.minAvailableVideoZoomFactor), maxFactor)
            if animated {
                camera.ramp(toVideoZoomFactor: target, withRate: 6)
            } else {
                camera.cancelVideoZoomRamp()
                camera.videoZoomFactor = target
            }
        }
    }

    /// Fokus dhe ekspozim te pika (koordinata të pajisjes 0...1).
    func focus(at point: CGPoint) {
        withDevice { camera in
            if camera.isFocusPointOfInterestSupported {
                camera.focusPointOfInterest = point
                if camera.isFocusModeSupported(.continuousAutoFocus) {
                    camera.focusMode = .continuousAutoFocus
                } else if camera.isFocusModeSupported(.autoFocus) {
                    camera.focusMode = .autoFocus
                }
            }
            if camera.isExposurePointOfInterestSupported {
                camera.exposurePointOfInterest = point
                if camera.isExposureModeSupported(.continuousAutoExposure) {
                    camera.exposureMode = .continuousAutoExposure
                }
            }
        }
    }

    /// Kyç/zhbllokim i fokusit dhe ekspozimit (AE/AF lock).
    func setFocusExposureLocked(_ locked: Bool) {
        withDevice { camera in
            if locked {
                if camera.isFocusModeSupported(.locked) { camera.focusMode = .locked }
                if camera.isExposureModeSupported(.locked) { camera.exposureMode = .locked }
            } else {
                let center = CGPoint(x: 0.5, y: 0.5)
                if camera.isFocusPointOfInterestSupported { camera.focusPointOfInterest = center }
                if camera.isFocusModeSupported(.continuousAutoFocus) { camera.focusMode = .continuousAutoFocus }
                if camera.isExposurePointOfInterestSupported { camera.exposurePointOfInterest = center }
                if camera.isExposureModeSupported(.continuousAutoExposure) { camera.exposureMode = .continuousAutoExposure }
            }
        }
    }

    func setTorch(_ on: Bool) {
        withDevice { camera in
            guard camera.hasTorch, camera.isTorchModeSupported(on ? .on : .off) else { return }
            camera.torchMode = on ? .on : .off
        }
    }

    /// Kompensimi i ekspozimit në EV.
    func setExposureBias(_ value: Float) {
        withDevice { camera in
            let clamped = min(max(value, camera.minExposureTargetBias), camera.maxExposureTargetBias)
            camera.setExposureTargetBias(clamped, completionHandler: nil)
        }
    }

    // MARK: - Delegate

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        if output === videoOutput {
            onVideoSample?(sampleBuffer)
        } else if output === audioOutput {
            onAudioSample?(sampleBuffer)
        }
    }
}
