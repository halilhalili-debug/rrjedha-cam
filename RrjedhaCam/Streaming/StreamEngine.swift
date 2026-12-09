import Foundation
import AVFoundation
import Network

enum ConnectionStatus: Equatable {
    case idle
    case connecting
    case live
    case reconnecting(attempt: Int, delay: Double)
    case failed(String)
    case stopping

    var label: String {
        switch self {
        case .idle: return "Gati"
        case .connecting: return "Duke u lidhur…"
        case .live: return "LIVE"
        case .reconnecting(let attempt, _): return "Rilidhje (\(attempt))…"
        case .failed: return "Dështoi"
        case .stopping: return "Duke ndaluar…"
        }
    }

    /// Transmetimi është "i ndezur" (përdoruesi e ka nisur dhe s'e ka ndalur).
    var isActive: Bool {
        switch self {
        case .connecting, .live, .reconnecting, .stopping: return true
        case .idle, .failed: return false
        }
    }
}

struct StreamStats: Equatable {
    var status: ConnectionStatus = .idle
    var sendBitrateKbps: Double = 0
    var targetVideoKbps = 0
    var audioKbps = 0
    var outputFps: Double = 0
    var targetFps: Double = 0
    var captureFps: Double = 0
    var resolution = "–"
    var codec = "H.264"
    var rttMs: Double?
    var bufferMs = 0
    var queuedPackets = 0
    var droppedFrames = 0
    var duration: TimeInterval = 0
    var reconnects = 0
    var sentMegabytes: Double = 0
    var network = "–"
    var lastError: String?
    var destination = ""
}

/// Lidh kamerën → enkoderët → RTMP; menaxhon adaptive bitrate, rilidhjen dhe statistikat.
///
/// Gjendja e brendshme ndryshohet vetëm në `queue`.
final class StreamEngine {
    let queue = DispatchQueue(label: "rrjedha.engine", qos: .userInitiated)
    let capture: CaptureManager
    let recorder = LocalRecorder()
    private let videoEncoder: VideoEncoder
    private let audioEncoder = AudioEncoder()
    private let pathMonitor = NWPathMonitor()

    var onStats: ((StreamStats) -> Void)?
    var onAudioLevel: ((Float) -> Void)?
    var onMessage: ((String) -> Void)?

    // Vlera që lexohen nga radhët e kamerës
    private let muted = Locked(false)
    private let capturedFrames = Locked(0)
    private let lastAudioFormat = Locked<(rate: Double, channels: Int)>((48000, 1))
    private let lastLevelReport = Locked(0.0)

    // Gjendja (vetëm në `queue`)
    private var settings = StreamSettings()
    private var endpoint: RTMPEndpoint?
    private var wantsStreaming = false
    private var connection: RTMPConnection?
    private var status: ConnectionStatus = .idle
    private var streamStart: Double = 0
    private var hasPublishedOnce = false
    private var reconnectAttempt = 0
    private var reconnectCount = 0
    private var lastError: String?
    private var abr: AdaptiveBitrateController?
    private var ladder: QualityLadder?
    private var currentLevel = QualityLevel(shortSide: 1080, fps: 30)
    private var videoCodecInUse: VideoCodec = .h264
    private var timer: DispatchSourceTimer?
    private var networkName = "–"

    // Për lidhjen aktuale
    private var baseTime = CMTime.invalid
    private var sentVideoFormat: CMFormatDescription?
    private var sentAudioConfig = false
    private var audioInfo: AudioStreamInfo?

    // Matjet
    private var lastTickTime: Double = 0
    private var lastBytesCompleted: UInt64 = 0
    private var lastAcked: UInt64 = 0
    private var smoothedThroughput: Double = 0
    private var framesSent = 0
    private var droppedPreviousConnections = 0
    private var totalBytesPreviousConnections: UInt64 = 0
    private var rttMs: Double?
    private var minRttMs: Double?
    private var lastStats = StreamStats()

    init(capture: CaptureManager) {
        self.capture = capture
        self.videoEncoder = VideoEncoder(queue: capture.videoQueue)

        capture.onVideoSample = { [weak self] sample in self?.handleVideoSample(sample) }
        capture.onAudioSample = { [weak self] sample in self?.handleAudioSample(sample) }

        videoEncoder.onFrame = { [weak self] frame in
            self?.queue.async { self?.sendVideo(frame) }
        }
        videoEncoder.onMessage = { [weak self] text in self?.onMessage?(text) }
        audioEncoder.onPacket = { [weak self] packet in
            self?.queue.async { self?.sendAudio(packet) }
        }
        audioEncoder.onFormat = { [weak self] info in
            self?.queue.async {
                self?.audioInfo = info
                self?.sentAudioConfig = false
            }
        }
        recorder.onFailure = { [weak self] text in self?.onMessage?(text) }

        pathMonitor.pathUpdateHandler = { [weak self] path in self?.pathChanged(path) }
        pathMonitor.start(queue: queue)
    }

    // MARK: - Kamera → enkoderë (radhët e kamerës)

    private func handleVideoSample(_ sample: CMSampleBuffer) {
        capturedFrames.mutate { $0 += 1 }
        if recorder.isActive { recorder.appendVideo(sample) }
        videoEncoder.encode(sample)
    }

    private func handleAudioSample(_ sample: CMSampleBuffer) {
        if let description = CMSampleBufferGetFormatDescription(sample),
           let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(description)?.pointee {
            lastAudioFormat.set((asbd.mSampleRate, Int(asbd.mChannelsPerFrame)))
        }
        if muted.get() { AudioUtil.silence(sample) }

        let now = MonoClock.now
        if now - lastLevelReport.get() > 0.1 {
            lastLevelReport.set(now)
            onAudioLevel?(AudioUtil.peakLevel(sample))
        }
        if recorder.isActive { recorder.appendAudio(sample) }
        audioEncoder.encode(sample)
    }

    // MARK: - Kontrolli publik

    func setMuted(_ value: Bool) {
        muted.set(value)
    }

    func startStreaming(endpoint: RTMPEndpoint, settings newSettings: StreamSettings) {
        queue.async {
            guard !self.wantsStreaming else { return }
            let s = newSettings.normalized()
            self.settings = s
            self.endpoint = endpoint
            self.wantsStreaming = true
            self.hasPublishedOnce = false
            self.streamStart = MonoClock.now
            self.reconnectAttempt = 0
            self.reconnectCount = 0
            self.droppedPreviousConnections = 0
            self.totalBytesPreviousConnections = 0
            self.lastError = nil
            self.rttMs = nil
            self.minRttMs = nil
            self.smoothedThroughput = 0
            self.videoCodecInUse = s.codec

            let audioBitrate = s.audioBitrateKbps * 1000
            self.abr = AdaptiveBitrateController(config: .init(minBitrate: s.minBitrateKbps * 1000,
                                                               maxBitrate: s.maxBitrateKbps * 1000,
                                                               initialBitrate: s.initialBitrateKbps * 1000,
                                                               audioBitrate: audioBitrate))
            let ladder = QualityLadder(maxShortSide: s.resolution.shortSide,
                                       fps: Double(s.fps),
                                       codec: s.codec,
                                       maxBitrate: s.maxBitrateKbps * 1000,
                                       allowFps: s.abrAllowFpsReduction,
                                       allowResolution: s.abrAllowResolutionReduction)
            self.ladder = ladder
            self.currentLevel = ladder.current

            let dims = StreamSettings.dimensions(shortSide: ladder.current.shortSide, orientation: s.orientation)
            self.videoEncoder.start(.init(width: dims.width, height: dims.height,
                                          fps: ladder.current.fps,
                                          bitrate: s.initialBitrateKbps * 1000,
                                          keyframeInterval: Double(s.keyframeIntervalSec),
                                          codec: s.codec))
            self.capture.audioQueue.async {
                self.audioEncoder.start(bitrate: audioBitrate)
            }
            self.startTimer()
            self.setStatus(.connecting)
            self.connect()
        }
    }

    func stopStreaming() {
        queue.async {
            guard self.wantsStreaming || self.connection != nil else { return }
            self.wantsStreaming = false
            self.stopTimer()
            self.videoEncoder.stop()
            self.capture.audioQueue.async { self.audioEncoder.stop() }
            if let connection = self.connection {
                self.connection = nil
                self.setStatus(.stopping)
                connection.close(graceful: true) { [weak self] in
                    guard let self, !self.wantsStreaming else { return }
                    self.setStatus(.idle)
                }
            } else {
                self.setStatus(.idle)
            }
        }
    }

    func startRecording(settings s: StreamSettings) {
        let format = lastAudioFormat.get()
        recorder.start(.init(codec: s.codec,
                             bitrate: max(s.maxBitrateKbps, 6000) * 1000,
                             fps: Double(s.fps),
                             audioSampleRate: format.rate,
                             audioChannels: format.channels))
    }

    func stopRecording(completion: @escaping (URL?) -> Void) {
        recorder.stop(completion: completion)
    }

    // MARK: - Lidhja dhe rilidhja

    private func connect() {
        guard wantsStreaming, let endpoint else { return }
        var options = RTMPConnection.Options()
        options.codec = videoCodecInUse
        let newConnection = RTMPConnection(endpoint: endpoint, queue: queue, options: options)
        newConnection.onPublished = { [weak self, weak newConnection] in
            guard let self, let newConnection else { return }
            self.didPublish(newConnection)
        }
        newConnection.onFailure = { [weak self, weak newConnection] error in
            guard let self, let newConnection else { return }
            self.didFail(newConnection, error)
        }
        newConnection.onKeyframeNeeded = { [weak self] in
            self?.videoEncoder.requestKeyframe()
        }
        connection = newConnection
        newConnection.start()
    }

    private func didPublish(_ published: RTMPConnection) {
        guard published === connection else { return }
        if hasPublishedOnce { reconnectCount += 1 }
        hasPublishedOnce = true
        reconnectAttempt = 0
        lastError = nil
        baseTime = .invalid
        sentVideoFormat = nil
        sentAudioConfig = false
        lastBytesCompleted = 0
        lastAcked = 0
        framesSent = 0

        let dims = StreamSettings.dimensions(shortSide: currentLevel.shortSide, orientation: settings.orientation)
        published.sendMetadata(FLV.metadata(width: Int(dims.width), height: Int(dims.height),
                                            fps: currentLevel.fps,
                                            videoBitrateKbps: (abr?.currentBitrate ?? settings.initialBitrateKbps * 1000) / 1000,
                                            codec: videoCodecInUse,
                                            audio: audioInfo))
        videoEncoder.requestKeyframe()
        setStatus(.live)
    }

    private func didFail(_ failed: RTMPConnection, _ error: RTMPError) {
        guard failed === connection else { return }
        let metrics = failed.metrics()
        droppedPreviousConnections += metrics.droppedVideoFrames
        totalBytesPreviousConnections += metrics.bytesCompleted
        connection = nil
        lastError = error.localizedDescription
        guard wantsStreaming else {
            setStatus(.idle)
            return
        }

        let s = settings
        // Pa rilidhje nëse serveri e refuzoi që në fillim (p.sh. çelës i gabuar).
        let permanent = error.isPermanent && !hasPublishedOnce
        let attemptsLeft = s.maxReconnectAttempts == 0 || reconnectAttempt < s.maxReconnectAttempts
        if s.autoReconnect && !permanent && attemptsLeft {
            reconnectAttempt += 1
            let delay = min(Double(s.reconnectDelaySec) * pow(1.5, Double(reconnectAttempt - 1)), 30)
            setStatus(.reconnecting(attempt: reconnectAttempt, delay: delay))
            let attempt = reconnectAttempt
            queue.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self, self.wantsStreaming, self.connection == nil, self.reconnectAttempt == attempt else { return }
                self.connect()
            }
        } else {
            wantsStreaming = false
            stopTimer()
            videoEncoder.stop()
            capture.audioQueue.async { self.audioEncoder.stop() }
            setStatus(.failed(error.localizedDescription))
        }
    }

    private func pathChanged(_ path: NWPath) {
        if path.status != .satisfied {
            networkName = "Pa rrjet"
        } else if path.usesInterfaceType(.wifi) {
            networkName = "Wi-Fi"
        } else if path.usesInterfaceType(.cellular) {
            networkName = "Celular"
        } else if path.usesInterfaceType(.wiredEthernet) {
            networkName = "Ethernet"
        } else {
            networkName = "Tjetër"
        }
        // Rrjeti u kthye gjatë pritjes për rilidhje: provo menjëherë.
        if path.status == .satisfied, wantsStreaming, connection == nil, case .reconnecting = status {
            connect()
        }
    }

    // MARK: - Media → RTMP (në `queue`)

    private func timestamp(for pts: CMTime) -> UInt32? {
        guard baseTime.isValid else { return nil }
        let seconds = CMTimeGetSeconds(CMTimeSubtract(pts, baseTime))
        guard seconds.isFinite, seconds >= -0.001 else { return nil }
        return UInt32(min(max(0, seconds * 1000), Double(UInt32.max - 1)).rounded())
    }

    private func sendVideo(_ frame: EncodedVideoFrame) {
        guard let connection, connection.isPublishing else { return }
        if frame.codec != videoCodecInUse {
            // Enkoderi kaloi në H.264 (HEVC i pambështetur): metadata dhe headers të rinj.
            videoCodecInUse = frame.codec
            sentVideoFormat = nil
        }
        if !baseTime.isValid {
            guard frame.isKeyframe else { return } // transmetimi nis gjithmonë me keyframe
            baseTime = frame.pts
        }
        guard let ts = timestamp(for: frame.pts) else { return }

        let formatChanged: Bool
        if let sent = sentVideoFormat {
            formatChanged = !CMFormatDescriptionEqual(sent, otherFormatDescription: frame.formatDescription)
        } else {
            formatChanged = true
        }
        if formatChanged {
            guard frame.isKeyframe else {
                videoEncoder.requestKeyframe()
                return
            }
            guard let record = FLV.decoderConfigurationRecord(from: frame.formatDescription, codec: frame.codec) else { return }
            let header = frame.codec == .hevc ? FLV.hevcSequenceHeader(record) : FLV.avcSequenceHeader(record)
            connection.sendVideoConfig(header, timestamp: ts)
            sentVideoFormat = frame.formatDescription
        }
        if !sentAudioConfig, let info = audioInfo {
            connection.sendAudioConfig(FLV.aacSequenceHeader(info.audioSpecificConfig), timestamp: ts)
            sentAudioConfig = true
        }
        let payload = frame.codec == .hevc
            ? FLV.hevcFrame(frame.data, keyframe: frame.isKeyframe)
            : FLV.avcFrame(frame.data, keyframe: frame.isKeyframe)
        connection.sendVideo(payload, timestamp: ts, keyframe: frame.isKeyframe)
        framesSent += 1
    }

    private func sendAudio(_ packet: EncodedAudioPacket) {
        guard let connection, connection.isPublishing, baseTime.isValid,
              let ts = timestamp(for: packet.pts) else { return }
        if !sentAudioConfig {
            guard let info = audioInfo else { return }
            connection.sendAudioConfig(FLV.aacSequenceHeader(info.audioSpecificConfig), timestamp: ts)
            sentAudioConfig = true
        }
        connection.sendAudio(FLV.aacRawFrame(packet.data), timestamp: ts)
    }

    // MARK: - Matjet dhe adaptive bitrate (një herë në sekondë)

    private func startTimer() {
        timer?.cancel()
        let source = DispatchSource.makeTimerSource(queue: queue)
        source.schedule(deadline: .now() + 1, repeating: 1)
        source.setEventHandler { [weak self] in self?.tick() }
        source.resume()
        timer = source
        lastTickTime = MonoClock.now
        capturedFrames.set(0)
    }

    private func stopTimer() {
        timer?.cancel()
        timer = nil
    }

    private func tick() {
        let now = MonoClock.now
        let elapsed = max(0.001, now - lastTickTime)
        lastTickTime = now

        var stats = StreamStats()
        stats.status = status
        let frameCount = capturedFrames.mutate { (value: inout Int) -> Int in
            let count = value
            value = 0
            return count
        }
        stats.captureFps = Double(frameCount) / elapsed
        stats.network = networkName
        stats.duration = wantsStreaming ? now - streamStart : 0
        stats.reconnects = reconnectCount
        stats.lastError = lastError
        stats.codec = videoCodecInUse.shortName
        stats.audioKbps = (audioInfo?.bitrate ?? settings.audioBitrateKbps * 1000) / 1000
        stats.destination = endpoint?.displayAddress ?? ""
        let dims = StreamSettings.dimensions(shortSide: currentLevel.shortSide, orientation: settings.orientation)
        stats.resolution = "\(dims.width)×\(dims.height)"
        stats.targetFps = currentLevel.fps
        stats.targetVideoKbps = (abr?.currentBitrate ?? settings.initialBitrateKbps * 1000) / 1000
        stats.droppedFrames = droppedPreviousConnections
        stats.sentMegabytes = Double(totalBytesPreviousConnections) / 1_000_000

        if let connection, connection.isPublishing {
            let m = connection.metrics()
            let completedDelta = m.bytesCompleted >= lastBytesCompleted ? m.bytesCompleted - lastBytesCompleted : 0
            lastBytesCompleted = m.bytesCompleted
            let sendBps = Double(completedDelta) * 8 / elapsed

            var throughput = sendBps
            if m.ackUsable {
                let ackDelta = m.ackedBytes >= lastAcked ? m.ackedBytes - lastAcked : 0
                throughput = Double(ackDelta) * 8 / elapsed
            }
            lastAcked = m.ackedBytes
            smoothedThroughput = smoothedThroughput == 0 ? throughput : smoothedThroughput * 0.6 + throughput * 0.4

            let unackedExcess = max(0, m.unackedBytes - max(m.ackStepEstimate, Int(64 * 1024)))
            let backlogBytes = m.queuedBytes + (m.ackUsable ? unackedExcess : m.inFlightBytes)
            let totalBitrate = Double((abr?.currentBitrate ?? 1_000_000) + stats.audioKbps * 1000)
            let backlogSeconds = Double(backlogBytes) * 8 / max(totalBitrate, 1)

            stats.sendBitrateKbps = sendBps / 1000
            stats.outputFps = Double(framesSent) / elapsed
            framesSent = 0
            stats.bufferMs = Int(backlogSeconds * 1000)
            stats.queuedPackets = m.queuedPackets
            stats.droppedFrames += m.droppedVideoFrames
            stats.sentMegabytes += Double(m.bytesCompleted) / 1_000_000
            stats.rttMs = rttMs

            connection.collectTransportReport { [weak self] report in
                guard let self, let report, report.smoothedRttMs > 0 else { return }
                self.rttMs = report.smoothedRttMs
                if report.minimumRttMs > 0 {
                    self.minRttMs = min(self.minRttMs ?? report.minimumRttMs, report.minimumRttMs)
                }
            }

            // Lidhje e ngecur: asnjë progres për 10 s ndërkohë që ka të dhëna në pritje.
            if m.secondsSinceProgress > 10 && (m.queuedBytes + m.inFlightBytes) > 0 {
                connection.fail(.stalled)
                publish(stats)
                return
            }

            if settings.adaptiveBitrate, let abr {
                let sample = ABRSample(time: now, backlogSeconds: backlogSeconds,
                                       throughputBps: smoothedThroughput, rttMs: rttMs, minRttMs: minRttMs)
                if let newBitrate = abr.update(sample) {
                    videoEncoder.setBitrate(newBitrate)
                    stats.targetVideoKbps = newBitrate / 1000
                }
                if let level = ladder?.evaluate(bitrate: abr.currentBitrate, now: now) {
                    applyLevel(level)
                    let newDims = StreamSettings.dimensions(shortSide: level.shortSide, orientation: settings.orientation)
                    stats.resolution = "\(newDims.width)×\(newDims.height)"
                    stats.targetFps = level.fps
                }
            }
        }
        publish(stats)
    }

    private func applyLevel(_ level: QualityLevel) {
        currentLevel = level
        let dims = StreamSettings.dimensions(shortSide: level.shortSide, orientation: settings.orientation)
        videoEncoder.setLevel(width: dims.width, height: dims.height, fps: level.fps)
        onMessage?("Cilësia u përshtat: \(dims.width)×\(dims.height) @ \(Int(level.fps)) fps")
    }

    private func setStatus(_ newStatus: ConnectionStatus) {
        status = newStatus
        var stats = lastStats
        stats.status = newStatus
        stats.lastError = lastError
        if !newStatus.isActive {
            stats.sendBitrateKbps = 0
            stats.outputFps = 0
            stats.bufferMs = 0
            stats.queuedPackets = 0
            stats.rttMs = nil
        }
        publish(stats)
    }

    private func publish(_ stats: StreamStats) {
        lastStats = stats
        onStats?(stats)
    }
}
