import SwiftUI

struct ConverterSettingsView: View {
    let module: ConverterModule

    var body: some View {
        @Bindable var settings = module.settings

        ModuleSettingsForm(descriptor: ConverterModule.descriptor) {
            Section {
                Label {
                    Text("Click the CmdPlus icon in the menu bar, open Converter and drop files into its window.")
                } icon: {
                    Image(systemName: "menubar.rectangle")
                }
                Label {
                    Text("Or Control-click files in Finder and choose Quick Actions → Convert to JPEG, PNG, PDF or Compress Images.")
                } icon: {
                    Image(systemName: "contextualmenu.and.cursorarrow")
                }
                Label {
                    Text("Originals are never changed: results are saved as new files.")
                } icon: {
                    Image(systemName: "checkmark.shield")
                }
            } header: {
                Text("How to Use")
            }
            .foregroundStyle(.secondary)

            Section {
                ConverterOptionRows(settings: settings)
            } header: {
                Text("Conversion")
            }

            Section {
                Picker("Save To", selection: $settings.destination) {
                    ForEach(ConvertDestination.allCases) { Text($0.title).tag($0) }
                }
                Toggle("Remove Location and Camera Info", isOn: $settings.removeMetadata)
            } footer: {
                Text("Reads HEIC, JPEG, PNG, WebP, TIFF, GIF, BMP, RAW and PDF. A PDF with several pages becomes a folder of images.")
            }

            Section {
                Button("Open Converter…") { module.showWindow() }
            }
        }
    }
}
