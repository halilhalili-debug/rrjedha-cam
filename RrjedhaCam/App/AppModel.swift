import SwiftUI
import AVFoundation
import UIKit

struct AppAlert: Identifiable {
    let id = UUID()
    let title: String
    let message: String
}

struct FocusMarker: Equatable {
    let id = UUID()
    let point: CGPoint
}

/// Gjendja e aplikacionit për ndërfaqen (SwiftUI). Punët e rënda bëhen te StreamEngine/CaptureManager.
@MainActor
final class AppModel: ObservableObject {
    enum PermissionState {
        case unknown, granted, denied
    }

    @Published var settings: StreamSettings {
        didSet {
            guard settings != oldValue else { return }
            settings.save()
            settingsDidChange(from: oldValue)
        }
    }
    @Published var profiles: [StreamProfile] {
        didSet { ProfileStore.save(profiles) }
    }
    @Published var activeProfileID: UUID? {
        didSet { ProfileStore.saveActiveID(activeProfileID) }
    }

    @Published private(set) var stats = StreamStats()
    @Published private(set) var bitrateHistory: [Double] = []
    @Published private(set) var audioLevel: Float = 0
    @Published private(set) var cameraInfo = CameraInfo()
    @Published private(set) var zoom: CGFloat = 1
    @Published private(set) var torchOn = false
    @Published private(set) var isMuted = false
    @Published private(set) var focusLocked = false
    @Published var exposureBias: Float = 0 {
        didSet { capture.setExposureBias(exposureBias) }
    }
    @Published private(set) var isRecording = false
    @Published private(set) var recordingStartedAt: Date?
    @Published private(set) var permissionState: PermissionState = .unknown
    @Published private(set) var previewToken = 0
    @Published var focusMarker: FocusMarker?
    @Published var alert: AppAlert?
    @Published var toast: String?

    let capture: CaptureManager
    let engine: StreamEngine
    private var cameraPosition: AVCaptureDevice.Position = .back
    private var pinchStartZoom: CGFloat = 1
    private var didStart = false
    private var recordingFollowsStream = false

    init() {
        let loadedSettings = StreamSettings.load()
        let loadedProfiles = ProfileStore.load()
        var activeID = ProfileStore.loadActiveID()
        if activeID == nil || !loadedProfiles.contains(where: { $0.id == activeID }) {
            activeID = loadedProfiles.first?.id
        }
        let captureManager = CaptureManager()
        settings = loadedSettings
        profiles = loadedProfiles
        activeProfileID = activeID
        capture = captureManager
        engine = StreamEngine(capture: captureManager)
        AppDelegate.orientationMask = loadedSettings.orientation.interfaceMask
        wireCallbacks()
    }

    private func wireCallbacks() {
        engine.onStats = { [weak self] newStats in
            Task { @MainActor in self?.apply(newStats) }
        }
        engine.onAudioLevel = { [weak self] level in
            Task { @MainActor in self?.audioLevel = level }
        }
        engine.onMessage = { [weak self] text in
            Task { @MainActor in self?.showToast(text) }
        }
        capture.onCameraInfo = { [weak self] info in
            Task { @MainActor in self?.cameraInfoChanged(info) }
        }
        capture.onError = { [weak self] text in
            Task { @MainActor in self?.showToast(text) }
        }
        capture.onConfigured = { [weak self] in
            Task { @MainActor in self?.previewToken += 1 }
        }
    }

    // MARK: - Fillimi dhe lejet

    func onAppear() async {
        guard !didStart else { return }
        didStart = true
        let videoAllowed = await AVCaptureDevice.requestAccess(for: .video)
        let audioAllowed = await AVCaptureDevice.requestAccess(for: .audio)
        permissionState = videoAllowed ? .granted : .denied
        guard videoAllowed else { return }
        if !audioAllowed {
            showToast("Pa leje për mikrofonin: transmetimi do të jetë pa zë.")
        }
        OrientationLock.apply(settings.orientation)
        capture.configure(captureConfig())
        capture.startRunning()
    }

    func scenePhaseChanged(_ phase: ScenePhase) {
        switch phase {
        case .active:
            if permissionState == .granted { capture.startRunning() }
        case .background:
            if isRecording { stopRecording() }
            if !stats.status.isActive { capture.stopRunning() }
        default:
            break
        }
    }

    private func captureConfig() -> CaptureManager.Config {
        var config = CaptureManager.Config()
        config.position = cameraPosition
        let dims = StreamSettings.dimensions(shortSide: settings.resolution.shortSide, orientation: .landscapeRight)
        config.width = dims.width
        config.height = dims.height
        config.fps = Double(settings.fps)
        config.stabilization = settings.stabilization.avMode
        config.orientation = settings.orientation.captureOrientation
        config.mirrorFront = settings.mirrorFrontCamera
        return config
    }

    private func settingsDidChange(from old: StreamSettings) {
        if old.orientation != settings.orientation {
            OrientationLock.apply(settings.orientation)
        }
        let captureChanged = old.resolution != settings.resolution
            || old.fps != settings.fps
            || old.stabilization != settings.stabilization
            || old.orientation != settings.orientation
            || old.mirrorFrontCamera != settings.mirrorFrontCamera
        if captureChanged && permissionState == .granted {
            capture.configure(captureConfig())
        }
    }

    // MARK: - Transmetimi

    var activeProfile: StreamProfile? {
        profiles.first(where: { $0.id == activeProfileID })
    }

    var isStreaming: Bool { stats.status.isActive }

    func toggleStreaming() {
        if stats.status.isActive {
            engine.stopStreaming()
            if recordingFollowsStream && isRecording { stopRecording() }
            return
        }
        guard permissionState == .granted else {
            alert = AppAlert(title: "Mungon leja e kamerës",
                             message: "Lejo kamerën dhe mikrofonin te Settings → Rrjedha Cam.")
            return
        }
        guard let profile = activeProfile else {
            alert = AppAlert(title: "Nuk ka destinacion",
                             message: "Shto një profil me URL dhe stream key te Destinacionet (butoni lart djathtas).")
            return
        }
        do {
            let endpoint = try RTMPEndpoint.parse(url: profile.url, streamKey: profile.streamKey)
            bitrateHistory.removeAll()
            stats.status = .connecting
            engine.startStreaming(endpoint: endpoint, settings: settings)
            if settings.recordWhileStreaming && !isRecording {
                startRecording()
                recordingFollowsStream = true
            }
            updateIdleTimer()
        } catch {
            alert = AppAlert(title: "Destinacion i pavlefshëm", message: error.localizedDescription)
        }
    }

    private func apply(_ newStats: StreamStats) {
        let wasActive = stats.status.isActive
        stats = newStats
        if newStats.status.isActive {
            bitrateHistory.append(newStats.sendBitrateKbps)
            if bitrateHistory.count > 90 {
                bitrateHistory.removeFirst(bitrateHistory.count - 90)
            }
        }
        if wasActive && !newStats.status.isActive {
            if case .failed(let message) = newStats.status {
                alert = AppAlert(title: "Transmetimi u ndal", message: message)
            }
            if recordingFollowsStream && isRecording { stopRecording() }
        }
        updateIdleTimer()
    }

    private func updateIdleTimer() {
        UIApplication.shared.isIdleTimerDisabled = stats.status.isActive || isRecording
    }

    // MARK: - Regjistrimi lokal

    func toggleRecording() {
        if isRecording { stopRecording() } else { startRecording() }
    }

    func startRecording() {
        guard permissionState == .granted, !isRecording else { return }
        engine.startRecording(settings: settings)
        isRecording = true
        recordingStartedAt = Date()
        recordingFollowsStream = false
        updateIdleTimer()
    }

    func stopRecording() {
        guard isRecording else { return }
        isRecording = false
        recordingStartedAt = nil
        recordingFollowsStream = false
        engine.stopRecording { [weak self] url in
            Task { @MainActor in
                self?.showToast(url != nil ? "Regjistrimi u ruajt (Cilësimet → Regjistrimet)." : "Regjistrimi nuk u ruajt.")
            }
        }
        updateIdleTimer()
    }

    // MARK: - Kamera

    func switchCamera() {
        cameraPosition = cameraPosition == .back ? .front : .back
        torchOn = false
        focusLocked = false
        zoom = 1
        capture.configure(captureConfig())
    }

    func setZoom(_ value: CGFloat, animated: Bool) {
        let clamped = min(max(value, cameraInfo.minZoom), cameraInfo.maxZoom)
        zoom = clamped
        capture.setZoom(clamped, animated: animated)
    }

    func pinchChanged(scale: CGFloat, state: UIGestureRecognizer.State) {
        switch state {
        case .began:
            pinchStartZoom = zoom
            setZoom(pinchStartZoom * scale, animated: false)
        case .changed:
            setZoom(pinchStartZoom * scale, animated: false)
        default:
            break
        }
    }

    func focus(devicePoint: CGPoint, viewPoint: CGPoint) {
        if focusLocked {
            focusLocked = false
        }
        capture.focus(at: devicePoint)
        focusMarker = FocusMarker(point: viewPoint)
    }

    func toggleFocusLock() {
        focusLocked.toggle()
        capture.setFocusExposureLocked(focusLocked)
        showToast(focusLocked ? "Fokusi dhe ekspozimi u kyçën (AE/AF)" : "Fokus dhe ekspozim automatik")
    }

    func toggleTorch() {
        guard cameraInfo.hasTorch else { return }
        torchOn.toggle()
        capture.setTorch(torchOn)
    }

    func toggleMute() {
        isMuted.toggle()
        engine.setMuted(isMuted)
    }

    private func cameraInfoChanged(_ info: CameraInfo) {
        cameraInfo = info
        zoom = 1
        if exposureBias != 0 { capture.setExposureBias(exposureBias) }
    }

    // MARK: - Profilet

    func saveProfile(_ profile: StreamProfile) {
        if let index = profiles.firstIndex(where: { $0.id == profile.id }) {
            profiles[index] = profile
        } else {
            profiles.append(profile)
        }
        if activeProfile == nil { activeProfileID = profile.id }
    }

    func deleteProfiles(at offsets: IndexSet) {
        for index in offsets {
            ProfileStore.deleteKey(for: profiles[index])
        }
        profiles.remove(atOffsets: offsets)
        if activeProfile == nil { activeProfileID = profiles.first?.id }
    }

    // MARK: - Njoftime të shkurtra

    func showToast(_ text: String) {
        toast = text
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            if self?.toast == text { self?.toast = nil }
        }
    }

    func resetSettings() {
        settings = StreamSettings()
    }
}
