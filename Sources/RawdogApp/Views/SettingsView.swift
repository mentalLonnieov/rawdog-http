import SwiftUI

/// The app's Settings window (⌘,).
struct SettingsView: View {
    @Environment(AppState.self) private var appState
    @AppStorage(LiquidGlassSetting.key) private var liquidGlass = true

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center, spacing: 14) {
                Image(systemName: "sparkles")
                    .font(.system(size: 17, weight: .medium))
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 38, height: 38)
                    .background(
                        Color.accentColor.opacity(0.14),
                        in: RoundedRectangle(cornerRadius: 9, style: .continuous)
                    )
                VStack(alignment: .leading, spacing: 3) {
                    Text("Liquid Glass")
                        .font(.system(size: 15, weight: .medium))
                    Text("See-through, glass-like controls and panels.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }

            HStack {
                Text("Controls, bars and panels")
                Spacer()
                Toggle("Controls, bars and panels", isOn: $liquidGlass)
                    .labelsHidden()
                    .toggleStyle(.switch)
            }
            .padding(.leading, 52)
            .disabled(!LiquidGlassSetting.isSupported)

            if !LiquidGlassSetting.isSupported {
                Text(LiquidGlassSetting.isCompiledIn
                     ? "Liquid Glass needs macOS 26 or later."
                     : "This build was made without Liquid Glass: it needs Xcode 26 or later.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .padding(.leading, 52)
            }
        }
        .padding(24)
        .frame(width: 480, alignment: .leading)
        .preferredColorScheme(appState.themePreference.colorScheme)
    }
}
