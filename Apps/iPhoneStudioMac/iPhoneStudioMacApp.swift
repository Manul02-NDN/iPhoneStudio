import SwiftUI
import StudioCore
import StudioLANVid
import StudioMedia
import StudioMacUI

@main
struct iPhoneStudioMacApp: App {
    @State private var controller = MacStudioController.shared

    var body: some Scene {
        WindowGroup("iPhone Studio") {
            StudioMacRootView(controller: controller)
        }
        .defaultSize(width: 1380, height: 860)
        .commands {
            CommandMenu("Studio") {
                Button(controller.tr(.recordStartButton)) {
                    Task { await controller.startRecording() }
                }
                .keyboardShortcut("r", modifiers: [.command])
                .disabled(!controller.lifecycleState.canStartRecording)

                Button(
                    controller.lifecycleState.canResume
                        ? controller.tr(.recordResumeButton)
                        : controller.tr(.recordPauseButton)
                ) {
                    controller.togglePauseResumeRecording()
                }
                .disabled(!controller.lifecycleState.canPause && !controller.lifecycleState.canResume)

                Button(controller.tr(.recordStopButton)) {
                    Task { await controller.stopRecording() }
                }
                .keyboardShortcut(".", modifiers: [.command])
                .disabled(!controller.lifecycleState.canStop)

                Divider()

                Button(controller.tr(.cropResetButton)) {
                    controller.resetCrop()
                }
                .keyboardShortcut(.escape, modifiers: [])
                .disabled(!controller.cropRect.isCropped)

                Button(
                    controller.isInspectorVisible
                        ? controller.tr(.toolbarHideInspector)
                        : controller.tr(.toolbarShowInspector)
                ) {
                    controller.isInspectorVisible.toggle()
                }
                .keyboardShortcut("i", modifiers: [.command, .option])

                Button(
                    controller.isMonitorFullScreen
                        ? controller.tr(.monitorExitFullScreen)
                        : controller.tr(.monitorEnterFullScreen)
                ) {
                    controller.isMonitorFullScreen.toggle()
                }
                .keyboardShortcut("f", modifiers: [.command, .control])
            }
        }
    }
}
