import SwiftUI

/// Menu bar tile: a click opens the converter window; files dropped on it convert right away.
struct ConverterTileView: View {
    let module: ConverterModule
    @Environment(\.closePanel) private var dismiss
    @State private var isTargeted = false

    var body: some View {
        let descriptor = ConverterModule.descriptor

        ModuleTile(
            title: descriptor.title,
            subtitle: module.status,
            systemImage: descriptor.systemImage,
            tint: descriptor.tint,
            action: open
        )
        .overlay {
            if isTargeted {
                RoundedRectangle(cornerRadius: Design.Panel.tileRadius)
                    .strokeBorder(Color.accentColor, lineWidth: 2)
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            module.convert(urls)
            // Photos to compress wait in the window with their sizes — show it.
            if module.settings.mode == .compress { open() }
            return true
        } isTargeted: { isTargeted = $0 }
        .help(Text("Open the converter or drop files here"))
    }

    private func open() {
        // Close the panel so it doesn't cover the window.
        dismiss()
        module.showWindow()
    }
}
