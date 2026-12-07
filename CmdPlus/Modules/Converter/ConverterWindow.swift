import AppKit
import SwiftUI

/// Small floating window: drop files, pick a format, see results.
/// Floats so it stays visible while files are dragged from Finder.
final class ConverterWindowController: NSObject, NSWindowDelegate {
    private let window: NSWindow
    private let onClose: () -> Void

    init(module: ConverterModule, onClose: @escaping () -> Void) {
        self.onClose = onClose
        let hosting = NSHostingController(rootView: ConverterView(module: module))
        hosting.sizingOptions = [.preferredContentSize]
        window = NSWindow(contentViewController: hosting)
        super.init()
        window.title = String(localized: "Converter")
        window.styleMask = [.titled, .closable, .fullSizeContentView]
        window.titlebarAppearsTransparent = true
        window.level = .floating
        window.isReleasedWhenClosed = false
        window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        window.delegate = self
        window.center()
    }

    func show() {
        // No Dock icon: bring CmdPlus forward or the window opens behind the current app.
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }

    func close() {
        window.close()
    }

    func windowWillClose(_ notification: Notification) {
        onClose()
    }
}

struct ConverterView: View {
    let module: ConverterModule

    var body: some View {
        Form {
            Section {
                DropZone(module: module)
            }

            Section {
                ConverterOptionRows(settings: module.settings)
            }

            if !module.results.isEmpty {
                Section {
                    ForEach(module.results) { ResultRow(result: $0) }
                } header: {
                    HStack {
                        Text(verbatim: module.status)
                        Spacer()
                        if !module.outputs.isEmpty {
                            Button("Show in Finder") { module.revealOutputs() }
                                .controlSize(.small)
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 420)
        .frame(minHeight: 400, idealHeight: module.results.isEmpty ? 400 : 560, maxHeight: 560)
    }
}

/// Dashed area that takes files; shows progress while converting.
private struct DropZone: View {
    let module: ConverterModule
    @State private var isTargeted = false

    var body: some View {
        VStack(spacing: 10) {
            if module.isConverting {
                ProgressView(value: Double(module.done), total: Double(max(module.total, 1)))
                    .frame(maxWidth: 220)
                Text(verbatim: module.status)
                    .foregroundStyle(.secondary)
            } else {
                Image(systemName: "arrow.down.document")
                    .font(.system(size: 30, weight: .light))
                    .foregroundStyle(isTargeted ? Color.accentColor : .secondary)
                Text("Drop images or PDFs here")
                    .font(.headline)
                Button("Choose Files…") { module.chooseFiles() }
            }
        }
        .frame(maxWidth: .infinity, minHeight: 130)
        .background {
            RoundedRectangle(cornerRadius: 12)
                .fill(isTargeted ? Color.accentColor.opacity(0.08) : .clear)
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(
                    isTargeted ? Color.accentColor : Color.secondary.opacity(0.4),
                    style: StrokeStyle(lineWidth: 1.5, dash: [6, 4])
                )
        }
        .contentShape(.rect)
        .dropDestination(for: URL.self) { urls, _ in
            module.convert(urls)
            return true
        } isTargeted: { isTargeted = $0 }
        .animation(.easeOut(duration: 0.15), value: isTargeted)
    }
}

/// Format, size, quality and PDF options — shared by the window and Settings.
struct ConverterOptionRows: View {
    @Bindable var settings: ConverterSettings

    var body: some View {
        Picker("Format", selection: $settings.format) {
            ForEach(ConvertFormat.allCases) { Text(verbatim: $0.name).tag($0) }
        }
        .pickerStyle(.segmented)

        Picker("Size", selection: $settings.size) {
            ForEach(ConvertSize.allCases) { Text($0.title).tag($0) }
        }

        if settings.format.isLossy {
            qualityRow
        }

        if settings.format == .pdf {
            Toggle("Combine images into one PDF", isOn: $settings.combineIntoOnePDF)
        }
    }

    /// Only JPEG, HEIC and PDF have a quality setting; PNG and TIFF are lossless.
    private var qualityRow: some View {
        LabeledContent {
            HStack {
                Slider(value: $settings.quality, in: 0.1...1)
                Text(verbatim: "\(Int((settings.quality * 100).rounded())) %")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .frame(width: 44, alignment: .trailing)
            }
        } label: {
            Text("Quality")
        }
    }
}

private struct ResultRow: View {
    let result: ConversionResult

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: result.succeeded ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(result.succeeded ? .green : .orange)
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: title)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(verbatim: detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
        .help(Text(verbatim: result.inputs.map(\.path).joined(separator: "\n")))
    }

    private var title: String {
        let names = result.inputs.map(\.lastPathComponent)
        guard let first = names.first else { return "" }
        return names.count > 1 ? String(localized: "\(first) and \(names.count - 1) more") : first
    }

    private var detail: String {
        if let error = result.error { return error.message }
        let outputs = result.outputs
        if outputs.count > 1 {
            return String(localized: "\(outputs.count) pages → \(outputs[0].deletingLastPathComponent().lastPathComponent)")
        }
        return "→ " + (outputs.first?.lastPathComponent ?? "")
    }
}
