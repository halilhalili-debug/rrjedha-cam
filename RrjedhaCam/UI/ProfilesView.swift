import SwiftUI

/// Lista e destinacioneve të ruajtura. Prek një rresht për ta bërë aktiv.
struct ProfilesView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var editing: StreamProfile?
    @State private var editingIsNew = false
    @State private var showEditor = false

    var body: some View {
        List {
            if model.profiles.isEmpty {
                Section {
                    Text("Ende s'ka destinacione. Shto një për YouTube, Facebook, Twitch ose serverin tënd RTMP.")
                        .foregroundStyle(.secondary)
                }
            }
            Section {
                ForEach(model.profiles) { profile in
                    HStack(spacing: 12) {
                        Button {
                            model.activeProfileID = profile.id
                        } label: {
                            ProfileRow(profile: profile, isActive: profile.id == model.activeProfileID)
                        }
                        .buttonStyle(.borderless)
                        .foregroundStyle(.primary)

                        Button {
                            openEditor(profile, isNew: false)
                        } label: {
                            Image(systemName: "pencil.circle")
                                .font(.title3)
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Ndrysho")
                    }
                }
                .onDelete { offsets in
                    model.deleteProfiles(at: offsets)
                }
            } footer: {
                if !model.profiles.isEmpty {
                    Text("Prek një destinacion për ta zgjedhur. Rrëshqit majtas për ta fshirë. Çelësat ruhen në Keychain të iPhone-it.")
                }
            }
        }
        .navigationTitle("Destinacionet")
        .navigationDestination(isPresented: $showEditor) {
            if let editing {
                ProfileEditorView(profile: editing, isNew: editingIsNew)
                    .id(editing.id)
            }
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    openEditor(StreamProfile(name: StreamPlatform.youtube.title, platform: .youtube), isNew: true)
                } label: {
                    Label("Shto", systemImage: "plus")
                }
            }
            ToolbarItem(placement: .cancellationAction) {
                Button("Mbyll") { dismiss() }
            }
        }
    }

    private func openEditor(_ profile: StreamProfile, isNew: Bool) {
        editing = profile
        editingIsNew = isNew
        showEditor = true
    }
}

struct ProfileRow: View {
    let profile: StreamProfile
    let isActive: Bool

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: profile.platform.symbol)
                .font(.title3)
                .frame(width: 32)
                .foregroundStyle(Theme.accent)
            VStack(alignment: .leading, spacing: 2) {
                Text(profile.name)
                    .font(.body.weight(.semibold))
                Text(profile.url)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Text("Çelësi: \(profile.maskedKey)")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if isActive {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(Theme.accent)
            }
        }
        .contentShape(Rectangle())
    }
}

struct ProfileEditorView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var profile: StreamProfile
    @State private var showKey = false
    @State private var testState: TestState = .idle
    let isNew: Bool

    enum TestState: Equatable {
        case idle
        case running
        case success
        case failure(String)
    }

    init(profile: StreamProfile, isNew: Bool) {
        _profile = State(initialValue: profile)
        self.isNew = isNew
    }

    var body: some View {
        Form {
            Section("Emri") {
                TextField("p.sh. Kanali im", text: $profile.name)
            }

            Section {
                Picker("Platforma", selection: $profile.platform) {
                    ForEach(StreamPlatform.allCases) { platform in
                        Text(platform.title).tag(platform)
                    }
                }
                TextField("rtmp://server:1935/app", text: $profile.url)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .font(.callout.monospaced())
            } header: {
                Text("Serveri (URL)")
            } footer: {
                Text("Formati: rtmp://adresa[:porta]/app ose rtmps://… Për server lokal përdor IP-në e kompjuterit, p.sh. rtmp://192.168.1.10:1935/live")
            }

            Section {
                HStack {
                    Group {
                        if showKey {
                            TextField("Stream key", text: $profile.streamKey)
                        } else {
                            SecureField("Stream key", text: $profile.streamKey)
                        }
                    }
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    Button {
                        showKey.toggle()
                    } label: {
                        Image(systemName: showKey ? "eye.slash" : "eye")
                    }
                    .buttonStyle(.borderless)
                }
            } header: {
                Text("Çelësi i stream-it")
            } footer: {
                Text(profile.platform.keyHint)
            }

            Section {
                Button {
                    runTest()
                } label: {
                    HStack {
                        Label("Testo lidhjen", systemImage: "bolt.horizontal.circle")
                        Spacer()
                        if testState == .running { ProgressView() }
                    }
                }
                .disabled(testState == .running || validationError != nil)
                testResult
            } footer: {
                Text("Prova kontrollon që serveri RTMP përgjigjet (handshake + connect) pa nisur transmetim. Çelësi verifikohet vetëm kur nis transmetimi.")
            }

            if let validationError {
                Section {
                    Label(validationError, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(Theme.warning)
                }
            }
        }
        .navigationTitle(isNew ? "Destinacion i ri" : "Ndrysho destinacionin")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Ruaj") { save() }
                    .disabled(validationError != nil)
            }
        }
        .onChange(of: profile.platform) { platform in
            let isPresetURL = StreamPlatform.allCases.contains(where: { $0.defaultURL == profile.url })
            if profile.url.isEmpty || isPresetURL { profile.url = platform.defaultURL }
            let isPresetName = StreamPlatform.allCases.contains(where: { $0.title == profile.name })
            if profile.name.isEmpty || isPresetName { profile.name = platform.title }
            testState = .idle
        }
    }

    @ViewBuilder
    private var testResult: some View {
        switch testState {
        case .idle, .running:
            EmptyView()
        case .success:
            Label("Serveri u përgjigj: lidhja RTMP funksionon.", systemImage: "checkmark.circle.fill")
                .foregroundStyle(Theme.accent)
        case .failure(let message):
            Label(message, systemImage: "xmark.octagon.fill")
                .foregroundStyle(Color.red)
        }
    }

    private var validationError: String? {
        do {
            _ = try RTMPEndpoint.parse(url: profile.url, streamKey: profile.streamKey)
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    private func runTest() {
        do {
            let key = profile.streamKey.isEmpty ? "test" : profile.streamKey
            let endpoint = try RTMPEndpoint.parse(url: profile.url, streamKey: key)
            testState = .running
            RTMPConnection.test(endpoint: endpoint) { result in
                switch result {
                case .success:
                    testState = .success
                case .failure(let error):
                    testState = .failure(error.localizedDescription)
                }
            }
        } catch {
            testState = .failure(error.localizedDescription)
        }
    }

    private func save() {
        var cleaned = profile
        cleaned.name = cleaned.name.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.name.isEmpty { cleaned.name = cleaned.platform.title }
        cleaned.url = cleaned.url.trimmingCharacters(in: .whitespacesAndNewlines)
        cleaned.streamKey = cleaned.streamKey.trimmingCharacters(in: .whitespacesAndNewlines)
        model.saveProfile(cleaned)
        if isNew { model.activeProfileID = cleaned.id }
        dismiss()
    }
}
