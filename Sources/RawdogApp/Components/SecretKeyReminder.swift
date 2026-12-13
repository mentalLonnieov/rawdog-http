import SwiftUI

/// Asks the user to keep a copy of the key that encrypts secret values: without it they are lost on
/// another Mac or after the Keychain is reset. Shown until this key is copied or saved, or put off
/// until the next launch.
struct SecretKeyReminder: View {
    @Environment(AppState.self) private var appState
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: "key.fill")
                .font(.title2)
                .foregroundStyle(.orange)
                .padding(.top, 1)

            VStack(alignment: .leading, spacing: 6) {
                Text("Save your secret key")
                    .font(.title3.weight(.semibold))
                Text("Secret values are encrypted with a key kept in this Mac’s Keychain. Keep a copy somewhere safe, such as a password manager: without it they can’t be recovered on another Mac or after the Keychain is reset.")
                    .font(.body)
                    // Secondary text gets lost on glass over a dark window; near-primary stays readable.
                    .foregroundStyle(.primary.opacity(colorScheme == .dark ? 0.85 : 0.75))
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)

                HStack(spacing: 10) {
                    Button("Save to File…") { appState.saveSecretKeyToFile() }
                        .liquidGlassButton(prominent: true)
                    Button("Copy Key") { appState.copySecretKey() }
                        .liquidGlassButton()
                    Button("Not Now") { appState.snoozeSecretKeyReminder() }
                        .buttonStyle(.borderless)
                        .foregroundStyle(.primary.opacity(0.7))
                }
                .controlSize(.regular)
                .padding(.top, 6)
            }
        }
        .padding(18)
        .frame(width: 500, alignment: .leading)
        .liquidGlass(interactive: false, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}
