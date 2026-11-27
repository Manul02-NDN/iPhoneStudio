import SwiftUI
import StudioCore
import StudioLANVid
import StudioMedia
import StudioIOSUI
#if canImport(UIKit)
import UIKit
#endif

@main
struct iPhoneStudioCameraApp: App {
    @Environment(\.scenePhase) private var scenePhase
    @State private var controller = IOSCameraStudioController(
        autoStartNetworkServices: true,
        autoStartHardwareCapture: false
    )

    var body: some Scene {
        WindowGroup {
            StudioIOSRootView(controller: controller, startHardwareOnAppear: true)
                .onChange(of: scenePhase) { _, newPhase in
                    switch newPhase {
                    case .active:
                        #if os(iOS)
                        UIApplication.shared.isIdleTimerDisabled = true
                        #endif
                        Task {
                            await controller.refreshNetworkAndHardwareOnForeground()
                        }
                    case .inactive, .background:
                        break
                    @unknown default:
                        break
                    }
                }
        }
    }
}
