import SwiftUI

/// Asks the user to keep a copy of the key that encrypts secret values: without it they are lost on
/// another Mac or after the Keychain is reset. Shown until this key is copied or saved, or put off
/// until the next launch.
struct SecretKeyReminder: View {
    @Environment(AppState.self) private var appState

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "key.fill")
                .font(.title3)
                .foregroundStyle(.orange)
                .padding(.top, 2)

            VStack(alignment: .leading, spacing: 4) {
                Text("Save your secret key")
                    .font(.callout.weight(.semibold))
                Text("Secret values are encrypted with a key kept in this Mac’s Keychain. Keep a copy somewhere safe, such as a password manager: without it they can’t be recovered on another Mac or after the Keychain is reset.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                HStack(spacing: 8) {
                    Button("Save to File…") { appState.saveSecretKeyToFile() }
                        .liquidGlassButton(prominent: true)
                    Button("Copy Key") { appState.copySecretKey() }
                        .liquidGlassButton()
                    Button("Not Now") { appState.snoozeSecretKeyReminder() }
                        .buttonStyle(.borderless)
                        .foregroundStyle(.secondary)
                }
                .controlSize(.small)
                .padding(.top, 4)
            }
        }
        .padding(14)
        .frame(width: 400, alignment: .leading)
        .liquidGlass(interactive: false, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}
