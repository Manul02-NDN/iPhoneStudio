import SwiftUI
import StudioCore
import StudioLANVid
import StudioMedia

#if os(macOS)
import AppKit

public struct StudioMacRootView: View {
    @Bindable private var controller: MacStudioController
    @State private var escapeKeyMonitor: Any?

    @MainActor
    public init(controller: MacStudioController? = nil) {
        self.controller = controller ?? .shared
    }

    public var body: some View {
        ZStack {
            VStack(spacing: 0) {
                if !controller.isMonitorFullScreen {
                    MacTopToolbarView(controller: controller)
                    Divider()
                }

                HStack(spacing: 0) {
                    MacMonitorAndMinimapView(controller: controller)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)

                    if controller.isInspectorVisible && !controller.isMonitorFullScreen {
                        Divider()
                        MacInspectorView(controller: controller)
                            .transition(.move(edge: .trailing))
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                if !controller.isMonitorFullScreen {
                    Divider()
                    MacBottomDeckView(controller: controller)
                }
            }

            // Built-in Multi-Track Mac NLE Editor Workspace Overlay (Section 8)
            if let nleVM = controller.activeNLEViewModel {
                StudioNLEEditorView(
                    viewModel: nleVM,
                    l10n: controller.l10n,
                    defaultExportDirectoryURL: URL(fileURLWithPath: controller.saveOptions.macSaveFolderPath, isDirectory: true),
                    onClose: {
                        controller.closeNLEEditor()
                    }
                )
                .transition(.opacity)
                .zIndex(10)
            }
        }
        .frame(minWidth: 1080, minHeight: 680)
        .preferredColorScheme(.dark)
        .onExitCommand {
            handleEscapePressed()
        }
        .onAppear {
            installEscapeKeyMonitorIfNeeded()
        }
        .onDisappear {
            if let monitor = escapeKeyMonitor {
                NSEvent.removeMonitor(monitor)
                escapeKeyMonitor = nil
            }
        }
        // 6-Digit PIN Pairing Sheet
        .sheet(isPresented: $controller.isShowingPINPairingSheet) {
            MacPINPairingSheetView(controller: controller)
        }
        // Save / Rename Setup Sheet
        .sheet(isPresented: $controller.isShowingSaveSetupSheet) {
            MacSaveSetupSheetView(controller: controller)
        }
        // 1. Cancel Recording Confirmation Alert (Section 5.2 & 9.12)
        .alert(
            controller.tr(.recordCancelConfirmTitle),
            isPresented: $controller.isShowingCancelTakeConfirmation
        ) {
            Button(controller.tr(.recordCancelConfirmDestructive), role: .destructive) {
                controller.confirmCancelRecording()
            }
            Button(controller.tr(.recordKeepRecordingButton), role: .cancel) {
                controller.dismissCancelRecording()
            }
        } message: {
            Text(controller.tr(.recordCancelConfirmMessage))
        }
        // 2. Move Take to Trash Confirmation Alert (Section 8.4 & 9.12)
        .alert(
            controller.tr(.takeMoveToTrashConfirmTitle),
            isPresented: Binding(
                get: { controller.takePendingTrashConfirmation != nil },
                set: { if !$0 { controller.dismissMoveTakeToTrash() } }
            )
        ) {
            Button(controller.tr(.takeMoveToTrashButton), role: .destructive) {
                controller.confirmMoveTakeToTrash()
            }
            Button(controller.tr(.cancelButton), role: .cancel) {
                controller.dismissMoveTakeToTrash()
            }
        } message: {
            Text(controller.tr(.takeMoveToTrashConfirmMessage))
        }
        // 3. Delete Incomplete Take Confirmation Alert (Section 5.12 & 9.12)
        .alert(
            controller.tr(.incompleteTakeDeleteConfirmTitle),
            isPresented: Binding(
                get: { controller.incompleteTakePendingDeleteConfirmation != nil },
                set: { if !$0 { controller.dismissDeleteIncompleteTake() } }
            )
        ) {
            Button(controller.tr(.deleteButton), role: .destructive) {
                controller.confirmDeleteIncompleteTake()
            }
            Button(controller.tr(.cancelButton), role: .cancel) {
                controller.dismissDeleteIncompleteTake()
            }
        } message: {
            Text(controller.tr(.incompleteTakeDeleteConfirmMessage))
        }
        // 4. Delete Setup Confirmation Alert (Section 9.12)
        .alert(
            controller.tr(.setupDeleteButton),
            isPresented: Binding(
                get: { controller.setupPendingDeleteConfirmation != nil },
                set: { if !$0 { controller.setupPendingDeleteConfirmation = nil } }
            )
        ) {
            Button(controller.tr(.deleteButton), role: .destructive) {
                controller.confirmDeleteSetup()
            }
            Button(controller.tr(.cancelButton), role: .cancel) {
                controller.setupPendingDeleteConfirmation = nil
            }
        }
    }

    private func handleEscapePressed() {
        if controller.cropRect.isCropped {
            controller.resetCrop()
        } else if controller.isMonitorFullScreen {
            controller.isMonitorFullScreen = false
        }
    }

    private func installEscapeKeyMonitorIfNeeded() {
        guard escapeKeyMonitor == nil else { return }
        escapeKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            // KeyCode 53 == Escape
            guard event.keyCode == 53 else { return event }
            if let responder = event.window?.firstResponder, responder is NSTextView {
                return event
            }
            if controller.activeNLEViewModel != nil
                || controller.isShowingPINPairingSheet
                || controller.isShowingSaveSetupSheet
                || controller.isShowingTakesPopover
                || controller.isShowingMetronomePopover {
                return event
            }
            if controller.cropRect.isCropped {
                controller.resetCrop()
                return nil
            } else if controller.isMonitorFullScreen {
                controller.isMonitorFullScreen = false
                return nil
            }
            return event
        }
    }
}

#else

public struct StudioMacRootView: View {
    public init() {}

    public var body: some View {
        EmptyView()
    }
}

#endif
