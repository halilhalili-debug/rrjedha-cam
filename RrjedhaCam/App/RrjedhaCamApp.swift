import SwiftUI
import UIKit

@main
struct RrjedhaCamApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var model = AppModel()

    var body: some Scene {
        WindowGroup {
            MainView()
                .environmentObject(model)
                .preferredColorScheme(.dark)
                .tint(Theme.accent)
        }
    }
}

/// Përdoret vetëm për të kyçur orientimin e ndërfaqes sipas orientimit të transmetimit.
final class AppDelegate: NSObject, UIApplicationDelegate {
    static var orientationMask: UIInterfaceOrientationMask = .landscapeRight

    func application(_ application: UIApplication,
                     supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        AppDelegate.orientationMask
    }
}

@MainActor
enum OrientationLock {
    /// Rrotullon ndërfaqen që pamja në ekran të përputhet me orientimin e transmetimit.
    static func apply(_ orientation: StreamOrientation) {
        AppDelegate.orientationMask = orientation.interfaceMask
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        for scene in scenes {
            for window in scene.windows {
                window.rootViewController?.setNeedsUpdateOfSupportedInterfaceOrientations()
            }
            scene.requestGeometryUpdate(.iOS(interfaceOrientations: orientation.interfaceMask)) { _ in }
        }
    }
}
