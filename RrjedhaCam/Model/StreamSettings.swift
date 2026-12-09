import Foundation
import AVFoundation
import UIKit

enum VideoCodec: String, Codable, CaseIterable, Identifiable {
    case h264
    case hevc

    var id: String { rawValue }

    var title: String {
        switch self {
        case .h264: return "H.264 (AVC)"
        case .hevc: return "HEVC (H.265)"
        }
    }

    var shortName: String {
        switch self {
        case .h264: return "H.264"
        case .hevc: return "HEVC"
        }
    }
}

enum VideoResolution: String, Codable, CaseIterable, Identifiable {
    case p720
    case p1080

    var id: String { rawValue }

    /// Ana e shkurtër e figurës (720 ose 1080).
    var shortSide: Int {
        switch self {
        case .p720: return 720
        case .p1080: return 1080
        }
    }

    var title: String {
        switch self {
        case .p720: return "720p (1280×720)"
        case .p1080: return "1080p (1920×1080)"
        }
    }
}

enum StreamOrientation: String, Codable, CaseIterable, Identifiable {
    case landscapeRight
    case landscapeLeft
    case portrait

    var id: String { rawValue }

    var title: String {
        switch self {
        case .landscapeRight: return "Horizontal (kamera majtas)"
        case .landscapeLeft: return "Horizontal (kamera djathtas)"
        case .portrait: return "Vertikal"
        }
    }

    var isPortrait: Bool { self == .portrait }

    var captureOrientation: AVCaptureVideoOrientation {
        switch self {
        case .landscapeRight: return .landscapeRight
        case .landscapeLeft: return .landscapeLeft
        case .portrait: return .portrait
        }
    }

    var interfaceMask: UIInterfaceOrientationMask {
        switch self {
        case .landscapeRight: return .landscapeRight
        case .landscapeLeft: return .landscapeLeft
        case .portrait: return .portrait
        }
    }
}

enum StabilizationMode: String, Codable, CaseIterable, Identifiable {
    case off
    case standard
    case cinematic
    case auto

    var id: String { rawValue }

    var title: String {
        switch self {
        case .off: return "Joaktiv"
        case .standard: return "Standard"
        case .cinematic: return "Kinematografik (më shumë vonesë)"
        case .auto: return "Automatik"
        }
    }

    var avMode: AVCaptureVideoStabilizationMode {
        switch self {
        case .off: return .off
        case .standard: return .standard
        case .cinematic: return .cinematic
        case .auto: return .auto
        }
    }
}

/// Të gjitha cilësimet e transmetimit (ruhen në UserDefaults si JSON).
struct StreamSettings: Codable, Equatable {
    var resolution: VideoResolution = .p1080
    var fps: Int = 30
    var codec: VideoCodec = .h264
    var initialBitrateKbps: Int = 4000
    var minBitrateKbps: Int = 500
    var maxBitrateKbps: Int = 6000
    var keyframeIntervalSec: Int = 2
    var orientation: StreamOrientation = .landscapeRight
    var stabilization: StabilizationMode = .off
    var mirrorFrontCamera: Bool = false

    var adaptiveBitrate: Bool = true
    var abrAllowFpsReduction: Bool = true
    var abrAllowResolutionReduction: Bool = false

    var audioBitrateKbps: Int = 128

    var autoReconnect: Bool = true
    var reconnectDelaySec: Int = 3
    /// 0 = pa kufi
    var maxReconnectAttempts: Int = 0

    var recordWhileStreaming: Bool = false
    var showStats: Bool = true

    static let fpsOptions = [25, 30, 60]
    static let audioBitrateOptions = [64, 96, 128, 160]
    static let bitrateRange = 200...20000

    /// Kthen një kopje me vlera të qëndrueshme (min ≤ fillestar ≤ maks, etj.).
    func normalized() -> StreamSettings {
        var s = self
        if !Self.fpsOptions.contains(s.fps) { s.fps = 30 }
        s.minBitrateKbps = clampInt(s.minBitrateKbps, Self.bitrateRange)
        s.maxBitrateKbps = clampInt(s.maxBitrateKbps, Self.bitrateRange)
        if s.maxBitrateKbps < s.minBitrateKbps { s.maxBitrateKbps = s.minBitrateKbps }
        s.initialBitrateKbps = min(max(s.initialBitrateKbps, s.minBitrateKbps), s.maxBitrateKbps)
        s.keyframeIntervalSec = clampInt(s.keyframeIntervalSec, 1...10)
        if !Self.audioBitrateOptions.contains(s.audioBitrateKbps) { s.audioBitrateKbps = 128 }
        s.reconnectDelaySec = clampInt(s.reconnectDelaySec, 1...60)
        s.maxReconnectAttempts = clampInt(s.maxReconnectAttempts, 0...100)
        return s
    }

    // Ndryshime që ruajnë rregullin min ≤ fillestar ≤ maks
    mutating func setMinBitrate(_ value: Int) {
        minBitrateKbps = clampInt(value, Self.bitrateRange)
        if initialBitrateKbps < minBitrateKbps { initialBitrateKbps = minBitrateKbps }
        if maxBitrateKbps < minBitrateKbps { maxBitrateKbps = minBitrateKbps }
    }

    mutating func setMaxBitrate(_ value: Int) {
        maxBitrateKbps = clampInt(value, Self.bitrateRange)
        if initialBitrateKbps > maxBitrateKbps { initialBitrateKbps = maxBitrateKbps }
        if minBitrateKbps > maxBitrateKbps { minBitrateKbps = maxBitrateKbps }
    }

    mutating func setInitialBitrate(_ value: Int) {
        initialBitrateKbps = clampInt(value, Self.bitrateRange)
        if minBitrateKbps > initialBitrateKbps { minBitrateKbps = initialBitrateKbps }
        if maxBitrateKbps < initialBitrateKbps { maxBitrateKbps = initialBitrateKbps }
    }

    /// Përmasat e enkodimit për një anë të shkurtër (p.sh. 720) sipas orientimit (16:9, numra çift).
    static func dimensions(shortSide: Int, orientation: StreamOrientation) -> (width: Int32, height: Int32) {
        let long = Int32((Double(shortSide) * 16 / 9 / 2).rounded()) * 2
        let short = Int32(shortSide)
        return orientation.isPortrait ? (short, long) : (long, short)
    }

    // MARK: Ruajtja

    private static let storageKey = "rrjedha.settings.v1"

    static func load() -> StreamSettings {
        guard let data = UserDefaults.standard.data(forKey: storageKey),
              let settings = try? JSONDecoder().decode(StreamSettings.self, from: data) else {
            return StreamSettings()
        }
        return settings.normalized()
    }

    func save() {
        if let data = try? JSONEncoder().encode(self) {
            UserDefaults.standard.set(data, forKey: Self.storageKey)
        }
    }
}

func clampInt(_ value: Int, _ range: ClosedRange<Int>) -> Int {
    min(max(value, range.lowerBound), range.upperBound)
}
