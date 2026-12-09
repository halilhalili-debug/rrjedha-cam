import SwiftUI
import AVFoundation
import UIKit

final class PreviewUIView: UIView {
    override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }

    var previewLayer: AVCaptureVideoPreviewLayer {
        // swiftlint:disable:next force_cast
        layer as! AVCaptureVideoPreviewLayer
    }
}

/// Pamja live e kamerës. Prek = fokus/ekspozim te pika; dy gishta = zoom.
struct CameraPreviewView: UIViewRepresentable {
    let session: AVCaptureSession
    let orientation: StreamOrientation
    /// Ndryshon pas çdo rikonfigurimi të kamerës, që të rivendoset orientimi i pamjes.
    let refreshToken: Int
    var onTap: (CGPoint, CGPoint) -> Void
    var onPinch: (CGFloat, UIGestureRecognizer.State) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeUIView(context: Context) -> PreviewUIView {
        let view = PreviewUIView()
        view.backgroundColor = .black
        view.previewLayer.session = session
        view.previewLayer.videoGravity = .resizeAspect
        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleTap(_:)))
        let pinch = UIPinchGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handlePinch(_:)))
        view.addGestureRecognizer(tap)
        view.addGestureRecognizer(pinch)
        context.coordinator.view = view
        applyOrientation(view)
        return view
    }

    func updateUIView(_ uiView: PreviewUIView, context: Context) {
        context.coordinator.parent = self
        applyOrientation(uiView)
    }

    private func applyOrientation(_ view: PreviewUIView) {
        guard let connection = view.previewLayer.connection, connection.isVideoOrientationSupported else { return }
        let wanted = orientation.captureOrientation
        if connection.videoOrientation != wanted {
            connection.videoOrientation = wanted
        }
    }

    @MainActor
    final class Coordinator: NSObject {
        var parent: CameraPreviewView
        weak var view: PreviewUIView?

        init(parent: CameraPreviewView) {
            self.parent = parent
        }

        @objc func handleTap(_ gesture: UITapGestureRecognizer) {
            guard let view else { return }
            let point = gesture.location(in: view)
            let devicePoint = view.previewLayer.captureDevicePointConverted(fromLayerPoint: point)
            parent.onTap(devicePoint, point)
        }

        @objc func handlePinch(_ gesture: UIPinchGestureRecognizer) {
            parent.onPinch(gesture.scale, gesture.state)
        }
    }
}

/// Katror i vogël që tregon ku u vendos fokusi.
struct FocusMarkerView: View {
    let marker: FocusMarker?
    // Pa `private`: përndryshe init-i i gjeneruar bëhet fileprivate dhe MainView s'e thërret dot.
    @State var visible = false
    @State var shownID: UUID?

    var body: some View {
        GeometryReader { _ in
            if let marker, visible {
                RoundedRectangle(cornerRadius: 6)
                    .stroke(Theme.warning, lineWidth: 1.5)
                    .frame(width: 70, height: 70)
                    .position(marker.point)
                    .transition(.opacity)
            }
        }
        .allowsHitTesting(false)
        .onChange(of: marker) { newMarker in
            let current = newMarker?.id
            shownID = current
            withAnimation(.easeOut(duration: 0.15)) { visible = true }
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 1_200_000_000)
                if shownID == current {
                    withAnimation(.easeIn(duration: 0.3)) { visible = false }
                }
            }
        }
    }
}
