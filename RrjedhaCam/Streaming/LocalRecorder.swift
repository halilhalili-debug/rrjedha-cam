import Foundation
import AVFoundation

/// Regjistrim lokal në cilësi të plotë (i pavarur nga bitrate-i adaptiv i transmetimit).
///
/// Kuadrot e papërpunuara të kamerës dhe audio PCM i jepen AVAssetWriter-it, i cili i enkodon
/// vetë me hardware. Skedari .mov ruhet në Documents/Recordings (i dukshëm në aplikacionin Files).
final class LocalRecorder {
    struct Settings {
        var codec: VideoCodec
        var bitrate: Int
        var fps: Double
        var audioSampleRate: Double
        var audioChannels: Int
    }

    private let queue = DispatchQueue(label: "rrjedha.recorder")
    private let active = Locked(false)
    private var writer: AVAssetWriter?
    private var videoInput: AVAssetWriterInput?
    private var audioInput: AVAssetWriterInput?
    private var sessionStarted = false
    private var settings: Settings?
    private var fileURL: URL?
    private var failed = false

    var onFailure: ((String) -> Void)?

    var isActive: Bool { active.get() }

    static var directory: URL {
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let folder = documents.appendingPathComponent("Recordings", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    static func newFileURL() -> URL {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd_HH-mm-ss"
        return directory.appendingPathComponent("Rrjedha_\(formatter.string(from: Date())).mov")
    }

    func start(_ settings: Settings) {
        queue.async {
            guard !self.active.get() else { return }
            self.settings = settings
            self.fileURL = Self.newFileURL()
            self.writer = nil
            self.videoInput = nil
            self.audioInput = nil
            self.sessionStarted = false
            self.failed = false
            self.active.set(true)
        }
    }

    func stop(completion: @escaping (URL?) -> Void) {
        queue.async {
            self.active.set(false)
            guard let writer = self.writer, writer.status == .writing, self.sessionStarted else {
                self.writer?.cancelWriting()
                self.reset()
                completion(nil)
                return
            }
            self.videoInput?.markAsFinished()
            self.audioInput?.markAsFinished()
            let url = writer.outputURL
            writer.finishWriting {
                completion(writer.status == .completed ? url : nil)
            }
            self.reset()
        }
    }

    private func reset() {
        writer = nil
        videoInput = nil
        audioInput = nil
        sessionStarted = false
    }

    func appendVideo(_ sampleBuffer: CMSampleBuffer) {
        guard active.get() else { return }
        queue.async {
            guard self.active.get(), !self.failed else { return }
            if self.writer == nil {
                guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
                let width = CVPixelBufferGetWidth(pixelBuffer)
                let height = CVPixelBufferGetHeight(pixelBuffer)
                if !self.makeWriter(width: width, height: height) {
                    self.failed = true
                    self.onFailure?("Regjistrimi lokal nuk mund të niste.")
                    return
                }
            }
            guard let writer = self.writer, writer.status == .writing, let input = self.videoInput else {
                if self.writer?.status == .failed {
                    self.failed = true
                    self.onFailure?("Regjistrimi lokal dështoi: \(self.writer?.error?.localizedDescription ?? "gabim i panjohur")")
                }
                return
            }
            if !self.sessionStarted {
                writer.startSession(atSourceTime: CMSampleBufferGetPresentationTimeStamp(sampleBuffer))
                self.sessionStarted = true
            }
            if input.isReadyForMoreMediaData {
                _ = input.append(sampleBuffer)
            }
        }
    }

    func appendAudio(_ sampleBuffer: CMSampleBuffer) {
        guard active.get() else { return }
        queue.async {
            guard self.active.get(), self.sessionStarted, let writer = self.writer, writer.status == .writing,
                  let input = self.audioInput, input.isReadyForMoreMediaData else { return }
            _ = input.append(sampleBuffer)
        }
    }

    private func makeWriter(width: Int, height: Int) -> Bool {
        guard let settings, let url = fileURL else { return false }
        do {
            let newWriter = try AVAssetWriter(outputURL: url, fileType: .mov)
            // Fragmente çdo 5 s: skedari mbetet i lexueshëm edhe nëse aplikacioni mbyllet papritur.
            newWriter.movieFragmentInterval = CMTime(seconds: 5, preferredTimescale: 600)

            let compression: [String: Any] = [
                AVVideoAverageBitRateKey: settings.bitrate,
                AVVideoExpectedSourceFrameRateKey: settings.fps,
                AVVideoMaxKeyFrameIntervalKey: Int(settings.fps * 2)
            ]
            let codec: AVVideoCodecType = settings.codec == .hevc ? .hevc : .h264
            let videoSettings: [String: Any] = [
                AVVideoCodecKey: codec,
                AVVideoWidthKey: width,
                AVVideoHeightKey: height,
                AVVideoCompressionPropertiesKey: compression
            ]
            guard newWriter.canApply(outputSettings: videoSettings, forMediaType: .video) else { return false }
            let video = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
            video.expectsMediaDataInRealTime = true
            guard newWriter.canAdd(video) else { return false }
            newWriter.add(video)

            let channels = max(1, min(settings.audioChannels, 2))
            let audioSettings: [String: Any] = [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: settings.audioSampleRate,
                AVNumberOfChannelsKey: channels,
                AVEncoderBitRateKey: channels == 1 ? 96_000 : 160_000
            ]
            if newWriter.canApply(outputSettings: audioSettings, forMediaType: .audio) {
                let audio = AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings)
                audio.expectsMediaDataInRealTime = true
                if newWriter.canAdd(audio) {
                    newWriter.add(audio)
                    audioInput = audio
                }
            }
            guard newWriter.startWriting() else { return false }
            writer = newWriter
            videoInput = video
            return true
        } catch {
            return false
        }
    }

    // MARK: - Lista e regjistrimeve

    struct RecordingFile: Identifiable, Equatable {
        var id: URL { url }
        let url: URL
        let size: Int64
        let date: Date
    }

    static func listRecordings() -> [RecordingFile] {
        let keys: [URLResourceKey] = [.fileSizeKey, .creationDateKey]
        let urls = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: keys)) ?? []
        return urls
            .filter { ["mov", "mp4"].contains($0.pathExtension.lowercased()) }
            .map { url -> RecordingFile in
                let values = try? url.resourceValues(forKeys: Set(keys))
                return RecordingFile(url: url, size: Int64(values?.fileSize ?? 0), date: values?.creationDate ?? .distantPast)
            }
            .sorted { $0.date > $1.date }
    }
}
