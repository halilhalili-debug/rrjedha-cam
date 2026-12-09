import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                destinationSection
                videoSection
                bitrateSection
                adaptiveSection
                audioSection
                reconnectSection
                recordingSection
                aboutSection
            }
            .navigationTitle("Cilësimet")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Mbyll") { dismiss() }
                }
            }
        }
    }

    private var locked: Bool { model.isStreaming }

    // MARK: Seksionet

    private var destinationSection: some View {
        Section {
            NavigationLink {
                ProfilesView()
            } label: {
                HStack {
                    Label("Destinacioni", systemImage: model.activeProfile?.platform.symbol ?? "server.rack")
                    Spacer()
                    Text(model.activeProfile?.name ?? "asnjë")
                        .foregroundStyle(.secondary)
                }
            }
            .disabled(locked)
        } footer: {
            if locked { Text("Disa cilësime nuk ndryshohen gjatë transmetimit.") }
        }
    }

    private var videoSection: some View {
        Section {
            Picker("Rezolucioni", selection: $model.settings.resolution) {
                ForEach(VideoResolution.allCases) { Text($0.title).tag($0) }
            }
            Picker("Kuadro në sekondë", selection: $model.settings.fps) {
                ForEach(StreamSettings.fpsOptions, id: \.self) { Text("\($0) fps").tag($0) }
            }
            Picker("Kodeku", selection: $model.settings.codec) {
                ForEach(VideoCodec.allCases) { Text($0.title).tag($0) }
            }
            Stepper(value: $model.settings.keyframeIntervalSec, in: 1...10) {
                LabeledValue(title: "Keyframe çdo", value: "\(model.settings.keyframeIntervalSec) s")
            }
            Picker("Orientimi", selection: $model.settings.orientation) {
                ForEach(StreamOrientation.allCases) { Text($0.title).tag($0) }
            }
            Picker("Stabilizimi", selection: $model.settings.stabilization) {
                ForEach(StabilizationMode.allCases) { Text($0.title).tag($0) }
            }
            Toggle("Pasqyro kamerën e përparme në transmetim", isOn: $model.settings.mirrorFrontCamera)
        } header: {
            Text("Video")
        } footer: {
            Text("HEVC dërgohet me \"Enhanced RTMP\" dhe kërkon server që e mbështet (p.sh. YouTube, MediaMTX). Për Twitch dhe Facebook përdor H.264. Keyframe 2 s është vlera që kërkojnë shumica e platformave.")
        }
        .disabled(locked)
    }

    private var bitrateSection: some View {
        Section {
            BitrateRow(title: "Fillestar", value: model.settings.initialBitrateKbps) { model.settings.setInitialBitrate($0) }
            BitrateRow(title: "Minimal", value: model.settings.minBitrateKbps) { model.settings.setMinBitrate($0) }
            BitrateRow(title: "Maksimal", value: model.settings.maxBitrateKbps) { model.settings.setMaxBitrate($0) }
        } header: {
            Text("Bitrate i videos (kbps)")
        } footer: {
            Text("Udhëzim: 720p30 ≈ 1500–3000, 1080p30 ≈ 3000–6000, 1080p60 ≈ 4500–9000 kbps. Twitch pranon deri 6000.")
        }
        .disabled(locked)
    }

    private var adaptiveSection: some View {
        Section {
            Toggle("Adaptive bitrate", isOn: $model.settings.adaptiveBitrate)
            Toggle("Lejo uljen e fps-së", isOn: $model.settings.abrAllowFpsReduction)
                .disabled(!model.settings.adaptiveBitrate)
            Toggle("Lejo uljen e rezolucionit", isOn: $model.settings.abrAllowResolutionReduction)
                .disabled(!model.settings.adaptiveBitrate)
        } header: {
            Text("Përshtatja me rrjetin")
        } footer: {
            Text("Bitrate-i ulet shpejt kur rritet buffer-i i dërgimit ose RTT, dhe ngrihet ngadalë kur rrjeti qetësohet, gjithmonë brenda kufijve min/maks. Kur bitrate-i bie shumë, mund të ulen edhe fps-ja dhe rezolucioni. Disa platforma (p.sh. YouTube) nuk e duan ndryshimin e rezolucionit gjatë transmetimit.")
        }
        .disabled(locked)
    }

    private var audioSection: some View {
        Section("Audio (AAC-LC)") {
            Picker("Bitrate i audios", selection: $model.settings.audioBitrateKbps) {
                ForEach(StreamSettings.audioBitrateOptions, id: \.self) { Text("\($0) kbps").tag($0) }
            }
        }
        .disabled(locked)
    }

    private var reconnectSection: some View {
        Section {
            Toggle("Rilidhje automatike", isOn: $model.settings.autoReconnect)
            Stepper(value: $model.settings.reconnectDelaySec, in: 1...60) {
                LabeledValue(title: "Vonesa fillestare", value: "\(model.settings.reconnectDelaySec) s")
            }
            .disabled(!model.settings.autoReconnect)
            Stepper(value: $model.settings.maxReconnectAttempts, in: 0...100) {
                LabeledValue(title: "Përpjekje maksimale",
                             value: model.settings.maxReconnectAttempts == 0 ? "pa kufi" : "\(model.settings.maxReconnectAttempts)")
            }
            .disabled(!model.settings.autoReconnect)
        } header: {
            Text("Lidhja")
        } footer: {
            Text("Pas shkëputjes, aplikacioni riprovon me vonesë që rritet gradualisht (deri 30 s) dhe menjëherë kur rrjeti kthehet.")
        }
    }

    private var recordingSection: some View {
        Section {
            Toggle("Regjistro automatikisht kur nis transmetimi", isOn: $model.settings.recordWhileStreaming)
            NavigationLink {
                RecordingsView()
            } label: {
                Label("Regjistrimet", systemImage: "film.stack")
            }
            Toggle("Shfaq statistikat në ekran", isOn: $model.settings.showStats)
        } header: {
            Text("Regjistrimi lokal")
        } footer: {
            Text("Regjistrimi ruhet në telefon në cilësi të plotë (bitrate-i maksimal), i pavarur nga rrjeti. Gjendet edhe te aplikacioni Files → On My iPhone → Rrjedha Cam.")
        }
    }

    private var aboutSection: some View {
        Section {
            LabeledValue(title: "Versioni", value: appVersion)
            Button("Rivendos cilësimet fillestare", role: .destructive) {
                model.resetSettings()
            }
            .disabled(locked)
        } footer: {
            Text("Rrjedha Cam — transmetim RTMP/RTMPS nga iPhone, me enkodim hardware dhe adaptive bitrate.")
        }
    }

    private var appVersion: String {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
        return "\(version) (\(build))"
    }
}

/// Rresht me titull majtas dhe vlerë djathtas (si LabeledContent, por për iOS 16).
struct LabeledValue: View {
    let title: String
    let value: String

    var body: some View {
        HStack {
            Text(title)
            Spacer()
            Text(value)
                .foregroundStyle(.secondary)
                .monospacedDigit()
        }
    }
}

/// Bitrate me fushë teksti (shkruaj vlerën) dhe hapa +/−.
struct BitrateRow: View {
    let title: String
    let value: Int
    let onChange: (Int) -> Void

    var body: some View {
        HStack {
            Text(title)
            Spacer()
            TextField("kbps", value: Binding(get: { value }, set: { onChange($0) }), format: .number)
                .keyboardType(.numberPad)
                .multilineTextAlignment(.trailing)
                .monospacedDigit()
                .frame(width: 72)
            Text("kbps")
                .foregroundStyle(.secondary)
            Stepper("", onIncrement: { onChange(value + step(for: value)) },
                    onDecrement: { onChange(value - step(for: value - 1)) })
                .labelsHidden()
        }
    }

    private func step(for current: Int) -> Int {
        if current < 1000 { return 100 }
        if current < 5000 { return 250 }
        return 500
    }
}
