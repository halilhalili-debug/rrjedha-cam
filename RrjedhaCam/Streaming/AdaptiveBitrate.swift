import Foundation

/// Një matje e gjendjes së rrjetit (bëhet një herë në sekondë).
struct ABRSample {
    var time: Double
    /// Sa sekonda media janë "në pritje" (radha jonë + bajtët e pakonfirmuar nga serveri).
    var backlogSeconds: Double
    /// Ritmi i matur i dërgimit (bit/s) i të gjithë stream-it (video + audio + overhead).
    var throughputBps: Double
    var rttMs: Double?
    var minRttMs: Double?
}

/// Kontrollues i bitrate-it të videos (AIMD: ulje e shpejtë, ngritje e kujdesshme).
///
/// - Mbingarkesë e rëndë (buffer > 2 s): bitrate × 0.6, por jo mbi 80% të ritmit të matur.
/// - Mbingarkesë (buffer në rritje > 0.5 s, ose > 1 s, ose RTT shumë i lartë): bitrate × 0.8.
/// - Rrjet i qetë (buffer < 0.25 s) për një periudhë stabiliteti: +7% (së paku +100 kbps).
/// - Nëse ngritja shkakton menjëherë mbingarkesë, periudha e stabilitetit dyfishohet (deri 60 s).
final class AdaptiveBitrateController {
    struct Config {
        var minBitrate: Int
        var maxBitrate: Int
        var initialBitrate: Int
        var audioBitrate: Int
    }

    let config: Config
    private(set) var currentBitrate: Int
    private var lastDecrease = -Double.infinity
    private var lastIncrease = -Double.infinity
    private var previousBacklog: Double = 0
    private var stableWindow: Double = 6

    static let baseStableWindow: Double = 6
    static let maxStableWindow: Double = 60

    init(config: Config) {
        self.config = config
        let lower = min(config.minBitrate, config.maxBitrate)
        currentBitrate = min(max(config.initialBitrate, lower), config.maxBitrate)
    }

    /// Përditëson gjendjen; kthen bitrate-in e ri nëse ka ndryshuar.
    @discardableResult
    func update(_ sample: ABRSample) -> Int? {
        let old = currentBitrate
        let now = sample.time
        let backlog = max(0, sample.backlogSeconds)
        let growing = backlog > previousBacklog + 0.05
        previousBacklog = backlog

        var rttInflated = false
        if let rtt = sample.rttMs, let minimum = sample.minRttMs, minimum > 0 {
            rttInflated = rtt > max(minimum * 3, minimum + 250)
        }
        // Pjesa e ritmit që i takon videos (pa audion dhe ~10% overhead RTMP/TCP).
        let videoThroughput = max(0, sample.throughputBps - Double(config.audioBitrate)) * 0.9

        if backlog > 2.0 {
            if now - lastDecrease >= 1.0 {
                var target = Double(currentBitrate) * 0.6
                if videoThroughput > 0 { target = min(target, videoThroughput * 0.8) }
                decrease(to: target, at: now)
            }
        } else if (backlog > 0.5 && growing) || backlog > 1.0 || rttInflated {
            if now - lastDecrease >= 2.0 {
                var target = Double(currentBitrate) * 0.8
                if videoThroughput > 0 && backlog > 0.5 {
                    target = min(target, max(videoThroughput * 0.9, Double(currentBitrate) * 0.5))
                }
                decrease(to: target, at: now)
            }
        } else if backlog < 0.25 {
            if now - lastDecrease > 60 { stableWindow = Self.baseStableWindow }
            if now - lastDecrease >= stableWindow, now - lastIncrease >= 2.0, currentBitrate < config.maxBitrate {
                let step = max(Double(currentBitrate) * 0.07, 100_000)
                currentBitrate = clamp(Double(currentBitrate) + step)
                lastIncrease = now
            }
        }
        return currentBitrate != old ? currentBitrate : nil
    }

    private func decrease(to target: Double, at now: Double) {
        // Ngritja e fundit dështoi shpejt → prit më gjatë para ngritjes tjetër.
        if now - lastIncrease < 10 {
            stableWindow = min(stableWindow * 2, Self.maxStableWindow)
        }
        currentBitrate = clamp(target)
        lastDecrease = now
    }

    private func clamp(_ value: Double) -> Int {
        let lower = Double(min(config.minBitrate, config.maxBitrate))
        let upper = Double(config.maxBitrate)
        return Int(min(max(value, lower), upper).rounded())
    }
}

/// Niveli i cilësisë: ana e shkurtër e figurës dhe fps.
struct QualityLevel: Equatable {
    var shortSide: Int
    var fps: Double
}

/// "Shkallët" e rezolucionit/fps-së që përdoren kur bitrate-i bie shumë.
///
/// Kërkesa për bitrate vlerësohet me bit-për-piksel (H.264 ≈ 0.05, HEVC ≈ 0.035).
/// Ulet një nivel kur bitrate-i < 60% e kërkesës së nivelit aktual; ngrihet kur ≥ 90% e
/// kërkesës së nivelit më të lartë. Ndërmjet dy ndryshimeve duhet të kalojnë të paktën 8 s.
struct QualityLadder {
    let levels: [QualityLevel]
    private(set) var index = 0
    private var lastChange = -Double.infinity
    private let bitsPerPixel: Double
    private let scale: Double

    init(maxShortSide: Int, fps: Double, codec: VideoCodec, maxBitrate: Int, allowFps: Bool, allowResolution: Bool) {
        var list = [QualityLevel(shortSide: maxShortSide, fps: fps)]
        var currentFps = fps
        if allowFps && fps > 30 {
            currentFps = fps / 2
            list.append(QualityLevel(shortSide: maxShortSide, fps: currentFps))
        }
        if allowResolution {
            for side in [720, 540, 360] where side < maxShortSide {
                list.append(QualityLevel(shortSide: side, fps: currentFps))
            }
        }
        if allowFps && currentFps >= 24, let last = list.last {
            list.append(QualityLevel(shortSide: last.shortSide, fps: currentFps / 2))
        }
        levels = list
        bitsPerPixel = codec == .hevc ? 0.035 : 0.05
        // Nëse maksimumi i përdoruesit është nën kërkesën e nivelit të parë, shkallëzohen pragjet.
        let top = Self.required(list[0], bitsPerPixel: bitsPerPixel)
        scale = top > 0 ? min(1, Double(maxBitrate) / top) : 1
    }

    var current: QualityLevel { levels[index] }

    static func required(_ level: QualityLevel, bitsPerPixel: Double) -> Double {
        let longSide = Double(level.shortSide) * 16 / 9
        return longSide * Double(level.shortSide) * level.fps * bitsPerPixel
    }

    func threshold(_ i: Int) -> Double {
        Self.required(levels[i], bitsPerPixel: bitsPerPixel) * scale
    }

    /// Kthen nivelin e ri nëse duhet ndryshuar.
    mutating func evaluate(bitrate: Int, now: Double, cooldown: Double = 8) -> QualityLevel? {
        guard levels.count > 1, now - lastChange >= cooldown else { return nil }
        let value = Double(bitrate)
        var target = index
        while target < levels.count - 1 && value < 0.6 * threshold(target) {
            target += 1
        }
        if target == index && index > 0 && value >= 0.9 * threshold(index - 1) {
            target = index - 1
        }
        guard target != index else { return nil }
        index = target
        lastChange = now
        return levels[index]
    }
}
