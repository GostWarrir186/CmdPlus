import SwiftUI

struct GeneralSettingsView: View {
    @State private var launchAtLogin = LaunchAtLogin()
    @AppStorage(AppTheme.storageKey) private var theme: AppTheme = .system
    @State private var language = AppLanguage.saved()
    @Bindable private var notch = NotchSettings.shared

    var body: some View {
        Form {
            Section("Startup") {
                Toggle("Open at Login", isOn: Binding(
                    get: { launchAtLogin.isEnabled },
                    set: { launchAtLogin.setEnabled($0) }
                ))
                Text("CmdPlus starts silently: only the menu bar icon appears, no windows.")
                    .font(.callout)
                    .foregroundStyle(.secondary)

                if launchAtLogin.requiresApproval {
                    LabeledContent("Allow CmdPlus in System Settings → Login Items.") {
                        Button("Open Login Items") {
                            launchAtLogin.openSystemSettings()
                        }
                    }
                }

                if let error = launchAtLogin.errorMessage {
                    Text(error)
                        .font(.callout)
                        .foregroundStyle(.red)
                }
            }

            Section {
                Toggle("Open From the Notch", isOn: $notch.isEnabled)
                Toggle("Also Open by Holding the Pointer", isOn: $notch.opensOnHold)
                    .disabled(!notch.isEnabled)
                LabeledContent("Hold the Pointer For") {
                    HStack(spacing: 6) {
                        TextField(value: $notch.holdSeconds, format: .number.precision(.fractionLength(0...1))) {
                            Text("Hold the Pointer For")
                        }
                        .labelsHidden()
                        .multilineTextAlignment(.trailing)
                        .frame(width: 52)
                        Text("s")
                            .foregroundStyle(.secondary)
                        Stepper("Hold the Pointer For", value: $notch.holdSeconds,
                                in: NotchSettings.holdRange, step: 0.1)
                            .labelsHidden()
                    }
                }
                .disabled(!notch.isEnabled || !notch.opensOnHold)
                LabeledContent("Outline Color") {
                    HStack(spacing: 8) {
                        ForEach(NotchSettings.swatches, id: \.self) { hex in
                            ColorSwatch(color: NotchSettings.color(hex: hex), isSelected: notch.colorHex == hex) {
                                notch.colorHex = hex
                            }
                        }
                        ColorPicker("Custom Color", selection: notch.colorBinding, supportsOpacity: false)
                            .labelsHidden()
                            .help(Text("Custom Color"))
                    }
                }
                .disabled(!notch.isEnabled)
            } header: {
                Text("Notch")
            } footer: {
                Text("Click the notch — or the top center of a screen without one — and the CmdPlus panel slides out of it. You can also just rest the pointer there.")
            }

            Section("Appearance") {
                LabeledContent("Theme") {
                    SlidingSegments(options: AppTheme.allCases, selection: $theme) { Text($0.title) }
                }
            }

            Section {
                Picker("Language", selection: $language) {
                    ForEach(AppLanguage.allCases) { language in
                        if let name = language.nativeName {
                            Text(verbatim: name).tag(language)
                        } else {
                            Text("System").tag(language)
                        }
                    }
                }
                if language.needsRelaunch {
                    LabeledContent("CmdPlus needs to restart to change the language.") {
                        Button("Restart Now") { AppLanguage.relaunch() }
                    }
                }
            } header: {
                Text("Language")
            }

            Section("About") {
                LabeledContent("Version", value: appVersion)
                Text("All data stays on this Mac. CmdPlus does not use any servers.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .navigationTitle(Text("General"))
        .onAppear { launchAtLogin.refresh() }
        .onChange(of: theme) { _, newTheme in newTheme.apply() }
        .onChange(of: language) { _, newLanguage in newLanguage.save() }
    }

    private var appVersion: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "1.0"
        let build = info?["CFBundleVersion"] as? String ?? "1"
        return "\(version) (\(build))"
    }
}

/// A round color sample; the chosen one gets a ring like in System Settings.
private struct ColorSwatch: View {
    let color: Color
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Circle()
                .fill(color.gradient)
                .overlay(Circle().strokeBorder(.primary.opacity(0.15)))
                .frame(width: 18, height: 18)
                .padding(3)
                .overlay {
                    if isSelected {
                        Circle().strokeBorder(Color.primary.opacity(0.6), lineWidth: 2)
                    }
                }
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .animation(.easeOut(duration: 0.15), value: isSelected)
    }
}
