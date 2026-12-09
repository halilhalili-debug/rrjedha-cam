import SwiftUI
import Photos

/// Regjistrimet lokale: ndaj, ruaj në Foto ose fshi.
struct RecordingsView: View {
    @State private var files: [LocalRecorder.RecordingFile] = []
    @State private var message: String?

    var body: some View {
        List {
            if files.isEmpty {
                Text("Ende s'ka regjistrime. Shtyp butonin e kuq të regjistrimit në ekranin kryesor.")
                    .foregroundStyle(.secondary)
            }
            ForEach(files) { file in
                RecordingRow(file: file) {
                    saveToPhotos(file.url)
                }
            }
            .onDelete(perform: delete)
        }
        .navigationTitle("Regjistrimet")
        .onAppear(perform: reload)
        .refreshable { reload() }
        .alert(isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
            Alert(title: Text(message ?? ""), dismissButton: .default(Text("OK")))
        }
    }

    private func reload() {
        files = LocalRecorder.listRecordings()
    }

    private func delete(at offsets: IndexSet) {
        for index in offsets {
            try? FileManager.default.removeItem(at: files[index].url)
        }
        reload()
    }

    private func saveToPhotos(_ url: URL) {
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
            guard status == .authorized || status == .limited else {
                Task { @MainActor in
                    message = "Pa leje për Fotot. Lejoje te Settings → Rrjedha Cam → Photos."
                }
                return
            }
            PHPhotoLibrary.shared().performChanges({
                _ = PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: url)
            }, completionHandler: { success, error in
                let text = success ? "U ruajt në Foto." : "Nuk u ruajt: \(error?.localizedDescription ?? "gabim i panjohur")"
                Task { @MainActor in
                    message = text
                }
            })
        }
    }
}

struct RecordingRow: View {
    let file: LocalRecorder.RecordingFile
    let onSaveToPhotos: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(file.url.lastPathComponent)
                .font(.subheadline.weight(.semibold))
                .lineLimit(1)
            HStack {
                Text(file.date, style: .date)
                Text(file.date, style: .time)
                Spacer()
                Text(DisplayFormat.megabytes(file.size))
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            HStack(spacing: 18) {
                ShareLink(item: file.url) {
                    Label("Ndaj", systemImage: "square.and.arrow.up")
                }
                Button(action: onSaveToPhotos) {
                    Label("Ruaj në Foto", systemImage: "photo.on.rectangle")
                }
            }
            .buttonStyle(.borderless)
            .font(.caption.weight(.semibold))
        }
        .padding(.vertical, 4)
    }
}
