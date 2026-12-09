import Foundation
import Network
import Security

enum RTMPError: LocalizedError, Equatable {
    case network(String)
    case timeout
    case handshakeFailed
    case rejected(String)
    case closedByServer
    case protocolError(String)
    case stalled

    var errorDescription: String? {
        switch self {
        case .network(let detail): return "Gabim rrjeti: \(detail)"
        case .timeout: return "Serveri nuk u përgjigj në kohë."
        case .handshakeFailed: return "Handshake RTMP dështoi (a është vërtet server RTMP në këtë adresë/portë?)."
        case .rejected(let detail): return "Serveri e refuzoi transmetimin: \(detail)"
        case .closedByServer: return "Serveri e mbylli lidhjen."
        case .protocolError(let detail): return "Gabim protokolli RTMP: \(detail)"
        case .stalled: return "Lidhja ngeci (nuk po dërgohen të dhëna)."
        }
    }

    /// Gabimet që nuk ka kuptim t'i riprovojmë automatikisht (p.sh. çelës i gabuar).
    var isPermanent: Bool {
        if case .rejected = self { return true }
        return false
    }

    static func describe(_ error: NWError) -> String {
        switch error {
        case .posix(let code):
            switch code {
            case .ECONNREFUSED: return "lidhja u refuzua (serveri nuk dëgjon në këtë portë?)"
            case .ETIMEDOUT: return "koha mbaroi pa përgjigje nga serveri"
            case .ENETUNREACH, .EHOSTUNREACH: return "serveri nuk arrihet nga ky rrjet"
            case .ECONNRESET: return "lidhja u rivendos nga serveri"
            case .ENOTCONN, .EPIPE: return "lidhja u ndërpre"
            default: return "POSIX \(code.rawValue)"
            }
        case .dns:
            return "emri i serverit nuk u gjet (DNS)"
        case .tls(let status):
            return "gabim TLS/RTMPS (\(status))"
        default:
            return error.debugDescription
        }
    }
}

/// Lloji i një pakete në radhën e dërgimit.
enum RTMPPacketKind {
    case control
    case metadata
    case config
    case audio
    case video(keyframe: Bool)

    var isVideoFrame: Bool {
        if case .video = self { return true }
        return false
    }

    var isAudioFrame: Bool {
        if case .audio = self { return true }
        return false
    }

    var isControl: Bool {
        if case .control = self { return true }
        return false
    }
}

/// Gjendja e matjeve të rrjetit që përdor adaptive bitrate dhe ekrani i statistikave.
struct RTMPMetrics {
    var bytesHanded: UInt64 = 0          // bajtë të dhënë Network.framework-ut
    var bytesCompleted: UInt64 = 0       // bajtë që Network.framework i ka përpunuar
    var queuedBytes = 0                  // në radhën tonë (ende pa i dhënë rrjetit)
    var inFlightBytes = 0                // dhënë rrjetit, ende pa përfunduar
    var queuedPackets = 0
    var queuedDurationMs = 0
    var ackedBytes: UInt64 = 0           // sipas mesazheve Acknowledgement të serverit
    var ackUsable = false
    var unackedBytes = 0
    var ackStepEstimate = 0
    var secondsSinceProgress: Double = 0
    var droppedVideoFrames = 0
    var droppedAudioFrames = 0
}

struct TransportReport {
    var smoothedRttMs: Double
    var minimumRttMs: Double
    var retransmittedBytes: UInt64
    var sentBytes: UInt64
}

/// Klient RTMP/RTMPS për publikim (push) i shkruar mbi Network.framework.
///
/// Rrjedha: TCP/TLS → handshake (C0/C1/C2) → SetChunkSize → connect → releaseStream/FCPublish →
/// createStream → publish → (NetStream.Publish.Start) → metadata + audio/video.
///
/// Të gjitha metodat duhet të thirren në `queue` (e njëjta radhë që përdor edhe NWConnection).
final class RTMPConnection {
    struct Options {
        var codec: VideoCodec = .h264
        var chunkSize = 4096
        var ackWindow: UInt32 = 64 * 1024
        var maxInFlightBytes = 256 * 1024
        /// Mbi këtë vonesë në radhë hidhen kuadrot video (pritet keyframe i ri).
        var maxQueueMs = 2500
        var connectTimeout: Double = 15
        /// Vetëm provë lidhjeje: ndalet pas `connect` të suksesshëm (nuk publikon).
        var testOnly = false
    }

    enum Phase {
        case idle, connecting, handshake, connectingApp, creatingStream, publishing, live, closed
    }

    let endpoint: RTMPEndpoint
    let queue: DispatchQueue
    private let options: Options

    var onPublished: (() -> Void)?
    var onFailure: ((RTMPError) -> Void)?
    var onKeyframeNeeded: (() -> Void)?
    var onTestSucceeded: (() -> Void)?

    private(set) var phase: Phase = .idle
    var isPublishing: Bool { phase == .live }

    private var nw: NWConnection?
    private let reader = RTMPChunkReader()
    private var writer = RTMPChunkWriter()
    private var transactionId: Double = 0
    private var pendingCommands: [Int: String] = [:]
    private var streamId: UInt32 = 0

    // Radha e dërgimit
    private struct OutgoingPacket {
        let data: Data
        let kind: RTMPPacketKind
        let timestampMs: UInt32?
    }
    private var sendQueue: [OutgoingPacket] = []
    private var queuedBytes = 0
    private var inFlightBytes = 0
    private var waitingForKeyframe = false
    private var closing = false
    private var closeCompletion: (() -> Void)?

    // Numëruesit
    private var bytesHanded: UInt64 = 0
    private var bytesCompleted: UInt64 = 0
    private var bytesReceived: UInt64 = 0
    private var lastAckSentAt: UInt64 = 0
    private var peerWindow: UInt32 = 2_500_000
    private var ackedTotal: UInt64 = 0
    private var lastAckSequence: UInt32 = 0
    private var ackCount = 0
    private var ackStepEstimate: Double = 0
    private var lastAckTime: Double = 0
    private var lastProgress: Double = MonoClock.now
    private var droppedVideoFrames = 0
    private var droppedAudioFrames = 0
    private var pendingReport: NWConnection.PendingDataTransferReport?

    init(endpoint: RTMPEndpoint, queue: DispatchQueue, options: Options) {
        self.endpoint = endpoint
        self.queue = queue
        self.options = options
    }

    // MARK: - Fillimi / mbyllja

    func start() {
        guard phase == .idle else { return }
        phase = .connecting

        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.connectionTimeout = Int(options.connectTimeout)
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 10
        let parameters = endpoint.isSecure
            ? NWParameters(tls: NWProtocolTLS.Options(), tcp: tcp)
            : NWParameters(tls: nil, tcp: tcp)
        parameters.serviceClass = .responsiveData

        guard let port = NWEndpoint.Port(rawValue: UInt16(clamping: endpoint.port)) else {
            fail(.network("porta e pavlefshme"))
            return
        }
        let connection = NWConnection(host: NWEndpoint.Host(endpoint.host), port: port, using: parameters)
        nw = connection
        connection.stateUpdateHandler = { [weak self] state in
            self?.handleState(state)
        }
        connection.start(queue: queue)

        queue.asyncAfter(deadline: .now() + options.connectTimeout) { [weak self] in
            guard let self else { return }
            switch self.phase {
            case .live, .closed: break
            default: self.fail(.timeout)
            }
        }
    }

    /// Mbyll lidhjen. Nëse `graceful`, dërgon FCUnpublish/deleteStream para mbylljes.
    func close(graceful: Bool, completion: (() -> Void)? = nil) {
        guard phase != .closed else {
            completion?()
            return
        }
        let wasLive = phase == .live
        phase = .closed
        onPublished = nil
        onFailure = nil
        onTestSucceeded = nil
        sendQueue.removeAll(where: { !$0.kind.isControl })
        queuedBytes = sendQueue.reduce(0) { $0 + $1.data.count }

        guard graceful, wasLive, nw != nil else {
            finishClose()
            completion?()
            return
        }
        closing = true
        closeCompletion = completion
        enqueueCommand("FCUnpublish", [.null, .string(endpoint.streamName)], track: false)
        enqueueCommand("deleteStream", [.null, .number(Double(streamId))], track: false)
        queue.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            self?.finishClose()
        }
    }

    private func finishClose() {
        closing = false
        if let connection = nw {
            connection.stateUpdateHandler = nil
            connection.cancel()
        }
        nw = nil
        sendQueue.removeAll()
        queuedBytes = 0
        let completion = closeCompletion
        closeCompletion = nil
        completion?()
    }

    /// Dështim: mbyll gjithçka dhe njofton një herë të vetme.
    func fail(_ error: RTMPError) {
        guard phase != .closed else { return }
        phase = .closed
        let callback = onFailure
        onFailure = nil
        onPublished = nil
        onTestSucceeded = nil
        finishClose()
        callback?(error)
    }

    private func handleState(_ state: NWConnection.State) {
        switch state {
        case .ready:
            if phase == .connecting { beginHandshake() }
        case .waiting(let error):
            // Pa rrugë drejt serverit (p.sh. pa internet): e trajtojmë si dështim që rilidhja ta riprovojë.
            if phase == .connecting { fail(.network(RTMPError.describe(error))) }
        case .failed(let error):
            fail(.network(RTMPError.describe(error)))
        case .cancelled:
            if phase != .closed { fail(.closedByServer) }
        default:
            break
        }
    }

    // MARK: - Handshake

    private func beginHandshake() {
        phase = .handshake
        var c0c1 = Data(capacity: 1537)
        c0c1.append(0x03)                                   // C0: versioni RTMP
        c0c1.append(contentsOf: [UInt8](repeating: 0, count: 8)) // C1: koha + zero
        var random = [UInt8](repeating: 0, count: 1528)
        if SecRandomCopyBytes(kSecRandomDefault, random.count, &random) != errSecSuccess {
            for i in random.indices { random[i] = UInt8.random(in: 0...255) }
        }
        c0c1.append(contentsOf: random)
        rawSend(c0c1)

        readExactly(1537) { [weak self] s0s1 in
            guard let self else { return }
            guard s0s1.first == 0x03 else {
                self.fail(.handshakeFailed)
                return
            }
            let s1 = s0s1.subdata(in: 1..<1537)
            self.rawSend(s1) // C2 = jehona e S1
            self.readExactly(1536) { [weak self] _ in
                self?.handshakeCompleted()
            }
        }
    }

    private func rawSend(_ data: Data) {
        nw?.send(content: data, completion: .contentProcessed { [weak self] error in
            if let error { self?.fail(.network(RTMPError.describe(error))) }
        })
    }

    private func readExactly(_ count: Int, completion: @escaping (Data) -> Void) {
        var collected = Data()
        func step() {
            guard let connection = nw, phase != .closed else { return }
            connection.receive(minimumIncompleteLength: 1, maximumLength: count - collected.count) { [weak self] content, _, isComplete, error in
                guard let self, self.phase != .closed else { return }
                if let content { collected.append(content) }
                if let error {
                    self.fail(.network(RTMPError.describe(error)))
                    return
                }
                if collected.count >= count {
                    completion(collected)
                } else if isComplete {
                    self.fail(.handshakeFailed)
                } else {
                    step()
                }
            }
        }
        step()
    }

    private func handshakeCompleted() {
        guard phase == .handshake else { return }
        phase = .connectingApp
        lastProgress = MonoClock.now
        startReceiving()
        sendSetChunkSize(options.chunkSize)
        sendConnect()
    }

    // MARK: - Leximi

    private func startReceiving() {
        nw?.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] content, _, isComplete, error in
            guard let self, self.phase != .closed else { return }
            if let content, !content.isEmpty {
                self.bytesReceived += UInt64(content.count)
                self.process(content)
                if self.phase == .closed { return }
            }
            if let error {
                self.fail(.network(RTMPError.describe(error)))
                return
            }
            if isComplete {
                self.fail(.closedByServer)
                return
            }
            self.startReceiving()
        }
    }

    private func process(_ data: Data) {
        reader.append(data)
        do {
            while let message = try reader.nextMessage() {
                handle(message)
                if phase == .closed { return }
            }
        } catch {
            fail(.protocolError("të dhëna të pavlefshme nga serveri"))
            return
        }
        if peerWindow > 0, bytesReceived - lastAckSentAt >= UInt64(peerWindow) {
            sendAcknowledgement()
        }
    }

    private func handle(_ message: RTMPMessage) {
        let payload = [UInt8](message.payload)
        switch message.typeId {
        case RTMPMessageType.acknowledgement:
            guard payload.count >= 4 else { return }
            handleAck(readU32(payload, 0))
        case RTMPMessageType.userControl:
            guard payload.count >= 2 else { return }
            let event = UInt16(payload[0]) << 8 | UInt16(payload[1])
            if event == 6, payload.count >= 6 { // PingRequest -> PingResponse
                var w = ByteWriter(capacity: 6)
                w.writeUInt16(7)
                w.write(Array(payload[2..<6]))
                enqueueControlMessage(typeId: RTMPMessageType.userControl, payload: w.data)
            }
        case RTMPMessageType.windowAckSize:
            guard payload.count >= 4 else { return }
            peerWindow = readU32(payload, 0)
        case RTMPMessageType.setPeerBandwidth:
            sendWindowAckSize(options.ackWindow)
        case RTMPMessageType.commandAMF0:
            handleCommand(message.payload)
        case RTMPMessageType.commandAMF3:
            if message.payload.count > 1 { handleCommand(message.payload.dropFirst()) }
        default:
            break
        }
    }

    private func readU32(_ bytes: [UInt8], _ offset: Int) -> UInt32 {
        UInt32(bytes[offset]) << 24 | UInt32(bytes[offset + 1]) << 16 | UInt32(bytes[offset + 2]) << 8 | UInt32(bytes[offset + 3])
    }

    private func handleAck(_ sequence: UInt32) {
        let delta = UInt64(sequence &- lastAckSequence)
        lastAckSequence = sequence
        ackedTotal += delta
        if ackCount > 0 {
            ackStepEstimate = ackStepEstimate == 0 ? Double(delta) : ackStepEstimate * 0.8 + Double(delta) * 0.2
        }
        ackCount += 1
        lastAckTime = MonoClock.now
        lastProgress = lastAckTime
    }

    private func handleCommand(_ payload: Data) {
        guard let values = try? AMF0.decodeAll(Data(payload)), let name = values.first?.stringValue else { return }
        let transaction = values.count > 1 ? Int(values[1].numberValue ?? 0) : 0
        let info: AMFValue? = values.count > 3 ? values[3] : nil

        switch name {
        case "_result":
            let command = pendingCommands.removeValue(forKey: transaction)
            if command == "connect" {
                connectSucceeded(info: info)
            } else if command == "createStream" {
                guard let id = info?.numberValue else {
                    fail(.protocolError("createStream pa ID"))
                    return
                }
                streamCreated(UInt32(id))
            }
        case "_error":
            let command = pendingCommands.removeValue(forKey: transaction)
            let description = Self.statusText(info)
            if command == "connect" || command == "createStream" || command == "publish" {
                fail(.rejected(description))
            }
        case "onStatus":
            let code = info?["code"]?.stringValue ?? ""
            let level = info?["level"]?.stringValue ?? ""
            if code == "NetStream.Publish.Start" {
                publishStarted()
            } else if level == "error" || code.hasSuffix(".BadName") || code.hasSuffix(".Failed")
                        || code.hasSuffix(".Rejected") || code.hasSuffix(".Denied") {
                fail(.rejected(Self.statusText(info)))
            }
        case "close":
            fail(.closedByServer)
        default:
            break // onBWDone, onFCPublish, ...
        }
    }

    private static func statusText(_ info: AMFValue?) -> String {
        let code = info?["code"]?.stringValue ?? ""
        let description = info?["description"]?.stringValue ?? ""
        if !code.isEmpty && !description.isEmpty { return "\(code) – \(description)" }
        if !code.isEmpty { return code }
        if !description.isEmpty { return description }
        return "pa përshkrim"
    }

    // MARK: - Komandat

    private func sendConnect() {
        var properties: [AMFEntry] = [
            AMFEntry("app", .string(endpoint.app)),
            AMFEntry("type", .string("nonprivate")),
            AMFEntry("flashVer", .string("FMLE/3.0 (compatible; RrjedhaCam/1.0)")),
            AMFEntry("tcUrl", .string(endpoint.tcUrl))
        ]
        if options.codec == .hevc {
            properties.append(AMFEntry("fourCcList", .strictArray([.string("hvc1")])))
        }
        enqueueCommand("connect", [.object(properties)])
    }

    private func connectSucceeded(info: AMFValue?) {
        if let code = info?["code"]?.stringValue, code != "NetConnection.Connect.Success" {
            fail(.rejected(Self.statusText(info)))
            return
        }
        if options.testOnly {
            let success = onTestSucceeded
            close(graceful: false)
            success?()
            return
        }
        phase = .creatingStream
        sendWindowAckSize(options.ackWindow)
        enqueueCommand("releaseStream", [.null, .string(endpoint.streamName)], track: false)
        enqueueCommand("FCPublish", [.null, .string(endpoint.streamName)], track: false)
        enqueueCommand("createStream", [.null])
    }

    private func streamCreated(_ id: UInt32) {
        guard phase == .creatingStream else { return }
        streamId = id
        phase = .publishing
        enqueueCommand("publish", [.null, .string(endpoint.streamName), .string("live")], streamId: id)
    }

    private func publishStarted() {
        guard phase == .publishing else { return }
        phase = .live
        lastProgress = MonoClock.now
        waitingForKeyframe = false
        onPublished?()
    }

    private func enqueueCommand(_ name: String, _ arguments: [AMFValue], streamId: UInt32 = 0, track: Bool = true) {
        transactionId += 1
        if track { pendingCommands[Int(transactionId)] = name }
        var values: [AMFValue] = [.string(name), .number(transactionId)]
        values.append(contentsOf: arguments)
        let message = RTMPMessage(typeId: RTMPMessageType.commandAMF0, streamId: streamId, timestamp: 0, payload: AMF0.encode(values))
        enqueue(writer.encode(message, chunkStreamId: RTMPChunkStream.command), kind: .control, timestampMs: nil)
    }

    private func sendSetChunkSize(_ size: Int) {
        var w = ByteWriter(capacity: 4)
        w.writeUInt32(UInt32(size) & 0x7FFF_FFFF)
        enqueueControlMessage(typeId: RTMPMessageType.setChunkSize, payload: w.data)
        writer.chunkSize = size // mesazhet e mëvonshme përdorin madhësinë e re
    }

    private func sendWindowAckSize(_ size: UInt32) {
        var w = ByteWriter(capacity: 4)
        w.writeUInt32(size)
        enqueueControlMessage(typeId: RTMPMessageType.windowAckSize, payload: w.data)
    }

    private func sendAcknowledgement() {
        lastAckSentAt = bytesReceived
        var w = ByteWriter(capacity: 4)
        w.writeUInt32(UInt32(truncatingIfNeeded: bytesReceived))
        enqueueControlMessage(typeId: RTMPMessageType.acknowledgement, payload: w.data)
    }

    private func enqueueControlMessage(typeId: UInt8, payload: Data) {
        let message = RTMPMessage(typeId: typeId, streamId: 0, timestamp: 0, payload: payload)
        enqueue(writer.encode(message, chunkStreamId: RTMPChunkStream.control), kind: .control, timestampMs: nil)
    }

    // MARK: - Media

    func sendMetadata(_ payload: Data) {
        enqueueMedia(.metadata, typeId: RTMPMessageType.dataAMF0, csid: RTMPChunkStream.data, timestamp: 0, payload: payload)
    }

    func sendVideoConfig(_ payload: Data, timestamp: UInt32) {
        enqueueMedia(.config, typeId: RTMPMessageType.video, csid: RTMPChunkStream.video, timestamp: timestamp, payload: payload)
    }

    func sendAudioConfig(_ payload: Data, timestamp: UInt32) {
        enqueueMedia(.config, typeId: RTMPMessageType.audio, csid: RTMPChunkStream.audio, timestamp: timestamp, payload: payload)
    }

    func sendVideo(_ payload: Data, timestamp: UInt32, keyframe: Bool) {
        enqueueMedia(.video(keyframe: keyframe), typeId: RTMPMessageType.video, csid: RTMPChunkStream.video, timestamp: timestamp, payload: payload)
    }

    func sendAudio(_ payload: Data, timestamp: UInt32) {
        enqueueMedia(.audio, typeId: RTMPMessageType.audio, csid: RTMPChunkStream.audio, timestamp: timestamp, payload: payload)
    }

    /// A pret lidhja një keyframe (pas hedhjes së kuadrove për shkak të mbingarkesës)?
    var isWaitingForKeyframe: Bool { waitingForKeyframe }

    private func enqueueMedia(_ kind: RTMPPacketKind, typeId: UInt8, csid: UInt32, timestamp: UInt32, payload: Data) {
        guard phase == .live else { return }
        if case .video(let keyframe) = kind, waitingForKeyframe {
            if !keyframe {
                droppedVideoFrames += 1
                return
            }
            waitingForKeyframe = false
        }
        let message = RTMPMessage(typeId: typeId, streamId: streamId, timestamp: timestamp, payload: payload)
        let isFrame = kind.isVideoFrame || kind.isAudioFrame
        enqueue(writer.encode(message, chunkStreamId: csid), kind: kind, timestampMs: isFrame ? timestamp : nil)
        enforceQueueLimits()
    }

    private func enqueue(_ data: Data, kind: RTMPPacketKind, timestampMs: UInt32?) {
        let packet = OutgoingPacket(data: data, kind: kind, timestampMs: timestampMs)
        if kind.isControl {
            // Mesazhet e kontrollit (ack, ping) kalojnë para mediave në pritje.
            let index = sendQueue.firstIndex(where: { !$0.kind.isControl }) ?? sendQueue.endIndex
            sendQueue.insert(packet, at: index)
        } else {
            sendQueue.append(packet)
        }
        queuedBytes += data.count
        pump()
    }

    private func queuedMediaDurationMs() -> Int {
        var minimum = UInt32.max
        var maximum: UInt32 = 0
        for packet in sendQueue {
            guard let ts = packet.timestampMs else { continue }
            minimum = min(minimum, ts)
            maximum = max(maximum, ts)
        }
        return minimum == UInt32.max ? 0 : Int(maximum) - Int(minimum)
    }

    private func enforceQueueLimits() {
        guard queuedMediaDurationMs() > options.maxQueueMs else { return }
        // Rrjeti nuk po mban ritmin: hidh videon në pritje dhe nis sërish nga një keyframe.
        let videoBefore = sendQueue.filter { $0.kind.isVideoFrame }.count
        sendQueue.removeAll(where: { $0.kind.isVideoFrame })
        if videoBefore > 0 {
            droppedVideoFrames += videoBefore
            waitingForKeyframe = true
            onKeyframeNeeded?()
        }
        if queuedMediaDurationMs() > options.maxQueueMs * 3 {
            let audioBefore = sendQueue.filter { $0.kind.isAudioFrame }.count
            sendQueue.removeAll(where: { $0.kind.isAudioFrame })
            droppedAudioFrames += audioBefore
        }
        queuedBytes = sendQueue.reduce(0) { $0 + $1.data.count }
    }

    private func pump() {
        guard let connection = nw else { return }
        while inFlightBytes < options.maxInFlightBytes, !sendQueue.isEmpty {
            let packet = sendQueue.removeFirst()
            let size = packet.data.count
            queuedBytes -= size
            inFlightBytes += size
            bytesHanded += UInt64(size)
            connection.send(content: packet.data, completion: .contentProcessed { [weak self] error in
                guard let self else { return }
                self.inFlightBytes -= size
                self.bytesCompleted += UInt64(size)
                self.lastProgress = MonoClock.now
                if let error {
                    self.fail(.network(RTMPError.describe(error)))
                    return
                }
                if self.closing {
                    if self.sendQueue.isEmpty && self.inFlightBytes == 0 {
                        self.finishClose()
                    } else {
                        self.pump()
                    }
                } else if self.phase != .closed {
                    self.pump()
                }
            })
        }
    }

    // MARK: - Matjet

    func metrics() -> RTMPMetrics {
        let now = MonoClock.now
        var m = RTMPMetrics()
        m.bytesHanded = bytesHanded
        m.bytesCompleted = bytesCompleted
        m.queuedBytes = queuedBytes
        m.inFlightBytes = inFlightBytes
        m.queuedPackets = sendQueue.count
        m.queuedDurationMs = queuedMediaDurationMs()
        m.ackedBytes = ackedTotal
        m.ackStepEstimate = Int(ackStepEstimate)
        // Ack-et janë të dobishme vetëm nëse serveri i dërgon shpesh (dritare e vogël).
        m.ackUsable = ackCount >= 2 && ackStepEstimate > 0 && ackStepEstimate <= 512 * 1024 && now - lastAckTime < 3
        m.unackedBytes = bytesHanded > ackedTotal ? Int(bytesHanded - ackedTotal) : 0
        m.secondsSinceProgress = now - lastProgress
        m.droppedVideoFrames = droppedVideoFrames
        m.droppedAudioFrames = droppedAudioFrames
        return m
    }

    /// Mbledh raportin e transportit (RTT, ritransmetime) që nga thirrja e mëparshme.
    func collectTransportReport(_ completion: @escaping (TransportReport?) -> Void) {
        guard let connection = nw, phase == .live else {
            completion(nil)
            return
        }
        if let pending = pendingReport {
            pending.collect(queue: queue) { report in
                guard let path = report.pathReports.first else {
                    completion(nil)
                    return
                }
                completion(TransportReport(smoothedRttMs: path.transportSmoothedRTT * 1000,
                                           minimumRttMs: path.transportMinimumRTT * 1000,
                                           retransmittedBytes: path.retransmittedTransportByteCount,
                                           sentBytes: path.sentTransportByteCount))
            }
        } else {
            completion(nil)
        }
        pendingReport = connection.startDataTransferReport()
    }

    // MARK: - Prova e lidhjes

    /// Provon lidhjen deri te `connect` (pa publikuar). Rezultati kthehet në radhën kryesore.
    static func test(endpoint: RTMPEndpoint, completion: @escaping (Result<Void, RTMPError>) -> Void) {
        let queue = DispatchQueue(label: "rrjedha.rtmp.test")
        var options = Options()
        options.testOnly = true
        options.connectTimeout = 10
        let connection = RTMPConnection(endpoint: endpoint, queue: queue, options: options)
        queue.async {
            // Lidhja mbahet gjallë nga mbyllja (closure) derisa të vijë rezultati.
            connection.onTestSucceeded = {
                _ = connection
                DispatchQueue.main.async { completion(.success(())) }
            }
            connection.onFailure = { error in
                _ = connection
                DispatchQueue.main.async { completion(.failure(error)) }
            }
            connection.start()
        }
    }
}
