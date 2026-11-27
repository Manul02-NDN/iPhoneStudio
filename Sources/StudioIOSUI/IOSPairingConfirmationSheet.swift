import SwiftUI
import StudioCore

@MainActor
public struct IOSPairingConfirmationSheet: View {
    @Bindable public var controller: IOSCameraStudioController
    @Environment(\.dismiss) private var dismiss

    public init(controller: IOSCameraStudioController) {
        self.controller = controller
    }

    public var body: some View {
        let l10n = controller.l10n
        NavigationStack {
            VStack(spacing: 24) {
                Spacer(minLength: 8)

                ZStack {
                    Circle()
                        .fill(Color.cyan.opacity(0.16))
                        .frame(width: 76, height: 76)
                    Image(systemName: "laptopcomputer.and.iphone")
                        .font(.system(size: 32, weight: .semibold))
                        .foregroundStyle(.cyan)
                }

                if let prompt = controller.pendingPairingRequest {
                    VStack(spacing: 8) {
                        Text(l10n.tr(.pairingConfirmSheetTitle))
                            .font(.title2.weight(.bold))
                            .multilineTextAlignment(.center)

                        Text(prompt.requestingMacName)
                            .font(.headline)
                            .foregroundStyle(.secondary)
                    }

                    // Crisp 6-Digit PIN Display Tiles
                    HStack(spacing: 8) {
                        ForEach(Array(prompt.pinCode.enumerated()), id: \.offset) { _, digitChar in
                            Text(String(digitChar))
                                .font(.system(size: 30, weight: .bold, design: .monospaced))
                                .frame(width: 44, height: 58)
                                .background(
                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        .fill(Color.primary.opacity(0.08))
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        .strokeBorder(Color.cyan.opacity(0.55), lineWidth: 1.2)
                                )
                        }
                    }
                    .padding(.vertical, 6)

                    Text(l10n.tr(.pairingCodeOnIPhonePrompt))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 16)

                    VStack(spacing: 12) {
                        Button {
                            controller.acceptPendingPairingPrompt()
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: prompt.isConfirmedVisibleOnPhone ? "checkmark.seal.fill" : "checkmark.circle.fill")
                                Text(l10n.tr(.confirmButton))
                                    .fontWeight(.semibold)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 13)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(prompt.isConfirmedVisibleOnPhone ? .green : .cyan)

                        Button(role: .destructive) {
                            controller.rejectPendingPairingPrompt()
                            dismiss()
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: "xmark.octagon.fill")
                                Text(l10n.tr(.cancelButton))
                                    .fontWeight(.medium)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 11)
                        }
                        .buttonStyle(.bordered)
                    }
                    .padding(.horizontal, 20)
                } else {
                    Text(l10n.tr(.pairingTrustedMacLabel))
                        .font(.headline)
                        .foregroundStyle(.green)
                }

                Spacer()
            }
            .padding(20)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(l10n.tr(.closeButton)) {
                        controller.isPairingModalPresented = false
                        dismiss()
                    }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}
