import SwiftUI
import UIKit

/// Ekrani kryesor: kamera në sfond, kontrollet sipër saj.
struct MainView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.scenePhase) private var scenePhase
    @State private var showSettings = false
    @State private var showProfiles = false
    @State private var showExposure = false

    var body: some View {
        GeometryReader { geometry in
            let landscape = geometry.size.width > geometry.size.height
            ZStack {
                Color.black.ignoresSafeArea()

                if model.permissionState == .denied {
                    PermissionView()
                } else {
                    CameraPreviewView(session: model.capture.session,
                                      orientation: model.settings.orientation,
                                      refreshToken: model.previewToken,
                                      onTap: { devicePoint, viewPoint in
                                          model.focus(devicePoint: devicePoint, viewPoint: viewPoint)
                                      },
                                      onPinch: { scale, state in
                                          model.pinchChanged(scale: scale, state: state)
                                      })
                    .ignoresSafeArea()

                    FocusMarkerView(marker: model.focusMarker)
                        .ignoresSafeArea()

                    if landscape {
                        landscapeOverlay
                    } else {
                        portraitOverlay
                    }
                }

                if let toast = model.toast {
                    VStack {
                        Spacer()
                        Text(toast)
                            .font(.footnote.weight(.medium))
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .panel(cornerRadius: 12)
                            .padding(.bottom, landscape ? 70 : 140)
                    }
                    .transition(.opacity)
                    .allowsHitTesting(false)
                }
            }
            .animation(.easeInOut(duration: 0.2), value: model.toast)
        }
        .statusBarHidden(true)
        .persistentSystemOverlays(.hidden)
        .sheet(isPresented: $showSettings) {
            SettingsView()
                .environmentObject(model)
        }
        .sheet(isPresented: $showProfiles) {
            NavigationStack {
                ProfilesView()
            }
            .environmentObject(model)
        }
        .alert(item: $model.alert) { item in
            Alert(title: Text(item.title), message: Text(item.message), dismissButton: .default(Text("OK")))
        }
        .task {
            await model.onAppear()
        }
        .onChange(of: scenePhase) { phase in
            model.scenePhaseChanged(phase)
        }
    }

    // MARK: Paraqitjet

    private var landscapeOverlay: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 10) {
                topBar
                if model.settings.showStats {
                    StatsPanel(stats: model.stats, history: model.bitrateHistory,
                               settings: model.settings, profile: model.activeProfile)
                }
                Spacer(minLength: 0)
                if showExposure { exposurePanel }
                ZoomBar(presets: model.cameraInfo.zoomPresets, zoom: model.zoom) { value in
                    model.setZoom(value, animated: true)
                }
                .frame(maxWidth: .infinity)
            }
            VStack(spacing: 12) {
                ControlColumn(showExposure: $showExposure)
                Spacer(minLength: 0)
                GoLiveButton(status: model.stats.status) { model.toggleStreaming() }
                RecordButton(isRecording: model.isRecording) { model.toggleRecording() }
                Spacer(minLength: 0)
            }
            .frame(width: 80)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private var portraitOverlay: some View {
        VStack(spacing: 10) {
            topBar
            HStack(alignment: .top) {
                if model.settings.showStats {
                    StatsPanel(stats: model.stats, history: model.bitrateHistory,
                               settings: model.settings, profile: model.activeProfile)
                }
                Spacer(minLength: 0)
                ControlColumn(showExposure: $showExposure)
            }
            Spacer(minLength: 0)
            if showExposure { exposurePanel }
            ZoomBar(presets: model.cameraInfo.zoomPresets, zoom: model.zoom) { value in
                model.setZoom(value, animated: true)
            }
            HStack {
                RecordButton(isRecording: model.isRecording) { model.toggleRecording() }
                    .frame(width: 64)
                Spacer()
                GoLiveButton(status: model.stats.status) { model.toggleStreaming() }
                Spacer()
                Color.clear.frame(width: 64, height: 1)
            }
            .padding(.horizontal, 20)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private var topBar: some View {
        HStack(spacing: 8) {
            StatusPill(stats: model.stats)
            if model.isRecording, let start = model.recordingStartedAt {
                RecordingPill(start: start)
            }
            Spacer(minLength: 4)
            Button {
                showProfiles = true
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: model.activeProfile?.platform.symbol ?? "plus.circle")
                    Text(model.activeProfile?.name ?? "Shto destinacion")
                        .lineLimit(1)
                }
                .font(.footnote.weight(.semibold))
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .panel(cornerRadius: 18)
            }
            .buttonStyle(.plain)
            .disabled(model.isStreaming)

            Button {
                showSettings = true
            } label: {
                Image(systemName: "gearshape.fill")
                    .font(.system(size: 16, weight: .semibold))
                    .frame(width: 36, height: 36)
                    .panel(cornerRadius: 18)
            }
            .buttonStyle(.plain)
        }
        .foregroundStyle(.white)
    }

    private var exposurePanel: some View {
        let info = model.cameraInfo
        return HStack(spacing: 10) {
            Image(systemName: "sun.min")
            if info.maxExposureBias > info.minExposureBias {
                Slider(value: $model.exposureBias, in: info.minExposureBias...info.maxExposureBias, step: 0.1)
                    .frame(maxWidth: 260)
            }
            Image(systemName: "sun.max.fill")
            Text(String(format: "%+.1f EV", Double(model.exposureBias)))
                .font(.caption.monospacedDigit())
                .frame(width: 58)
            Button("0") { model.exposureBias = 0 }
                .font(.caption.weight(.bold))
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .panel(cornerRadius: 16)
    }
}

// MARK: - Komponentët

struct StatusPill: View {
    let stats: StreamStats

    var body: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(Theme.statusColor(stats.status))
                .frame(width: 10, height: 10)
            Text(stats.status.label)
                .font(.footnote.weight(.bold))
            if stats.status.isActive {
                Text(DisplayFormat.duration(stats.duration))
                    .font(.footnote.monospacedDigit())
            }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .panel(cornerRadius: 18)
    }
}

struct RecordingPill: View {
    let start: Date

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            HStack(spacing: 6) {
                Circle().fill(Theme.live).frame(width: 8, height: 8)
                Text("REC \(DisplayFormat.duration(context.date.timeIntervalSince(start)))")
                    .font(.caption.monospacedDigit().weight(.semibold))
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .panel(cornerRadius: 16)
        }
    }
}

struct StatsPanel: View {
    let stats: StreamStats
    let history: [Double]
    let settings: StreamSettings
    let profile: StreamProfile?

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            if stats.status.isActive {
                activeRows
            } else {
                idleRows
            }
        }
        .font(.system(size: 11, weight: .medium, design: .monospaced))
        .padding(10)
        .frame(width: 236, alignment: .leading)
        .panel()
    }

    // Grupet mbajnë ≤ 10 pamje për bllok (kufiri i ViewBuilder në iOS 16).
    @ViewBuilder
    private var activeRows: some View {
        Group {
            row("Dalja", DisplayFormat.kbps(stats.sendBitrateKbps),
                color: stats.bufferMs > 1000 ? Theme.warning : Theme.accent)
            row("Synimi", "\(stats.targetVideoKbps) + \(stats.audioKbps) kbps")
            row("Video", "\(stats.resolution) \(stats.codec)")
            row("FPS", String(format: "%.0f / %.0f · kam. %.0f", stats.outputFps, stats.targetFps, stats.captureFps))
            row("Buffer", "\(stats.bufferMs) ms · \(stats.queuedPackets) pak.",
                color: stats.bufferMs > 1000 ? Theme.warning : .white)
        }
        Group {
            row("RTT", stats.rttMs.map { String(format: "%.0f ms", $0) } ?? "–")
            row("Humbur", "\(stats.droppedFrames) kuadro")
            row("Rilidhje", "\(stats.reconnects)")
            row("Rrjeti", stats.network)
            row("Dërguar", String(format: "%.1f MB", stats.sentMegabytes))
        }
        if case .reconnecting = stats.status, let error = stats.lastError {
            Text(error)
                .foregroundStyle(Theme.warning)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
        }
        Sparkline(values: history)
            .frame(height: 26)
            .padding(.top, 2)
    }

    @ViewBuilder
    private var idleRows: some View {
        row("Destin.", profile?.name ?? "asnjë")
        row("Video", "\(settings.resolution.shortSide)p\(settings.fps) \(settings.codec.shortName)")
        row("Bitrate", "\(settings.initialBitrateKbps) (\(settings.minBitrateKbps)–\(settings.maxBitrateKbps))")
        row("ABR", settings.adaptiveBitrate ? "aktiv" : "joaktiv")
        row("Audio", "AAC \(settings.audioBitrateKbps) kbps")
        if case .failed(let message) = stats.status {
            Text(message)
                .foregroundStyle(Color.red)
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func row(_ title: String, _ value: String, color: Color = .white) -> some View {
        HStack(spacing: 6) {
            Text(title)
                .foregroundStyle(Color.white.opacity(0.6))
                .frame(width: 58, alignment: .leading)
            Text(value)
                .foregroundStyle(color)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
    }
}

struct Sparkline: View {
    let values: [Double]

    var body: some View {
        GeometryReader { geometry in
            let maximum = max(values.max() ?? 1, 1)
            let count = values.count
            Path { path in
                for (index, value) in values.enumerated() {
                    let x = geometry.size.width * CGFloat(index) / CGFloat(max(count - 1, 1))
                    let y = geometry.size.height * (1 - CGFloat(value / maximum))
                    if index == 0 {
                        path.move(to: CGPoint(x: x, y: y))
                    } else {
                        path.addLine(to: CGPoint(x: x, y: y))
                    }
                }
            }
            .stroke(Theme.accent, style: StrokeStyle(lineWidth: 1.5, lineJoin: .round))
        }
    }
}

struct ControlColumn: View {
    @EnvironmentObject var model: AppModel
    @Binding var showExposure: Bool

    var body: some View {
        VStack(spacing: 10) {
            ControlButton(symbol: "arrow.triangle.2.circlepath.camera", active: false) {
                model.switchCamera()
            }
            .accessibilityLabel("Ndrysho kamerën")

            ControlButton(symbol: model.torchOn ? "flashlight.on.fill" : "flashlight.off.fill",
                          active: model.torchOn) {
                model.toggleTorch()
            }
            .disabled(!model.cameraInfo.hasTorch)
            .opacity(model.cameraInfo.hasTorch ? 1 : 0.4)
            .accessibilityLabel("Drita")

            HStack(spacing: 4) {
                AudioMeter(level: model.audioLevel, muted: model.isMuted)
                ControlButton(symbol: model.isMuted ? "mic.slash.fill" : "mic.fill",
                              active: model.isMuted, activeColor: Theme.live) {
                    model.toggleMute()
                }
                .accessibilityLabel(model.isMuted ? "Ndiz mikrofonin" : "Hiq zërin")
            }

            ControlButton(symbol: model.focusLocked ? "lock.fill" : "lock.open.fill",
                          active: model.focusLocked, activeColor: Theme.warning) {
                model.toggleFocusLock()
            }
            .accessibilityLabel("Kyç fokusin dhe ekspozimin")

            ControlButton(symbol: "plusminus.circle", active: showExposure) {
                showExposure.toggle()
            }
            .accessibilityLabel("Ekspozimi")

            ControlButton(symbol: "chart.bar.xaxis", active: model.settings.showStats) {
                model.settings.showStats.toggle()
            }
            .accessibilityLabel("Statistikat")
        }
    }
}

struct ControlButton: View {
    let symbol: String
    let active: Bool
    var activeColor: Color = Theme.accent
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(active ? activeColor : Color.white)
                .frame(width: 44, height: 44)
                .panel(cornerRadius: 22)
        }
        .buttonStyle(.plain)
    }
}

struct AudioMeter: View {
    let level: Float
    let muted: Bool

    var body: some View {
        GeometryReader { geometry in
            let fraction = CGFloat(muted ? 0 : min(max(level, 0), 1))
            ZStack(alignment: .bottom) {
                Capsule().fill(Color.white.opacity(0.15))
                Capsule()
                    .fill(fraction > 0.9 ? Theme.live : (fraction > 0.6 ? Theme.warning : Theme.accent))
                    .frame(height: geometry.size.height * fraction)
            }
        }
        .frame(width: 5, height: 40)
        .animation(.linear(duration: 0.1), value: level)
    }
}

struct ZoomBar: View {
    let presets: [CGFloat]
    let zoom: CGFloat
    let onSelect: (CGFloat) -> Void

    var body: some View {
        HStack(spacing: 6) {
            ForEach(presets, id: \.self) { preset in
                let selected = isSelected(preset)
                Button {
                    onSelect(preset)
                } label: {
                    Text(selected && abs(zoom - preset) > 0.05 ? DisplayFormat.zoom(zoom) : DisplayFormat.zoom(preset))
                        .font(.caption.weight(.bold))
                        .foregroundStyle(selected ? Theme.accent : Color.white)
                        .frame(minWidth: 38, minHeight: 32)
                        .padding(.horizontal, 2)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(4)
        .panel(cornerRadius: 20)
    }

    /// Butoni "aktiv" është preseti më i afërt poshtë zoom-it aktual.
    private func isSelected(_ preset: CGFloat) -> Bool {
        let candidates = presets.filter { $0 <= zoom + 0.01 }
        return (candidates.max() ?? presets.first) == preset
    }
}

struct GoLiveButton: View {
    let status: ConnectionStatus
    let action: () -> Void

    private var isBusy: Bool {
        switch status {
        case .connecting, .reconnecting, .stopping: return true
        default: return false
        }
    }

    var body: some View {
        Button(action: action) {
            ZStack {
                Circle()
                    .stroke(status.isActive ? Theme.live : Color.white.opacity(0.9), lineWidth: 4)
                    .frame(width: 76, height: 76)
                if status.isActive {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Theme.live)
                        .frame(width: 30, height: 30)
                } else {
                    Circle()
                        .fill(LinearGradient(colors: [Theme.accent, Theme.accentDeep],
                                             startPoint: .topLeading, endPoint: .bottomTrailing))
                        .frame(width: 62, height: 62)
                    Image(systemName: "dot.radiowaves.left.and.right")
                        .font(.system(size: 24, weight: .bold))
                        .foregroundStyle(.white)
                }
                if isBusy {
                    ProgressView()
                        .tint(.white)
                        .offset(y: 50)
                }
            }
            .frame(width: 80, height: 80)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(status.isActive ? "Ndalo transmetimin" : "Nis transmetimin")
    }
}

struct RecordButton: View {
    let isRecording: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack {
                Circle()
                    .stroke(Color.white.opacity(0.85), lineWidth: 2)
                    .frame(width: 44, height: 44)
                if isRecording {
                    RoundedRectangle(cornerRadius: 4).fill(Theme.live).frame(width: 16, height: 16)
                } else {
                    Circle().fill(Theme.live).frame(width: 32, height: 32)
                }
            }
            .frame(width: 52, height: 52)
            .panel(cornerRadius: 26)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(isRecording ? "Ndalo regjistrimin lokal" : "Regjistro lokalisht")
    }
}

struct PermissionView: View {
    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "video.slash.fill")
                .font(.system(size: 44))
                .foregroundStyle(Theme.accent)
            Text("Rrjedha Cam ka nevojë për kamerën dhe mikrofonin")
                .font(.headline)
                .multilineTextAlignment(.center)
            Text("Hap Settings → Rrjedha Cam dhe lejo Kamerën dhe Mikrofonin.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button("Hap Settings") {
                if let url = URL(string: UIApplication.openSettingsURLString) {
                    UIApplication.shared.open(url)
                }
            }
            .buttonStyle(.borderedProminent)
        }
        .padding(32)
    }
}
