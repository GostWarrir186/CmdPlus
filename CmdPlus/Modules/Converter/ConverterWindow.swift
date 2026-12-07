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

            if module.settings.mode == .compress, !module.pending.isEmpty {
                PendingSection(module: module)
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
        // New quality or size: work the sizes out again.
        .onChange(of: module.settings.options(mode: .compress)) { module.refreshEstimates() }
        .frame(width: 420)
        .frame(minHeight: 400, idealHeight: module.results.isEmpty ? 400 : 560, maxHeight: 560)
    }
}

/// Photos waiting to be compressed: size now → size after, and a total.
private struct PendingSection: View {
    let module: ConverterModule

    var body: some View {
        Section {
            ForEach(module.pending) { file in
                HStack(spacing: 8) {
                    Image(systemName: "photo")
                        .foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(verbatim: file.url.lastPathComponent)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Text(verbatim: Self.sizes(original: file.originalBytes,
                                                  estimate: file.isEstimating ? nil : file.estimatedBytes,
                                                  isEstimating: file.isEstimating))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                    Spacer()
                    Button("Remove", systemImage: "xmark.circle.fill") { module.removePending(file.id) }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.plain)
                        .foregroundStyle(.tertiary)
                        .help(Text("Remove"))
                }
            }
        } header: {
            Text("Ready to Compress")
        } footer: {
            HStack {
                Text(verbatim: Self.sizes(original: module.pendingOriginalBytes,
                                          estimate: module.pendingEstimatedBytes,
                                          isEstimating: module.pendingEstimatedBytes == nil))
                    .monospacedDigit()
                Spacer()
                Button("Clear") { module.clearPending() }
                Button("Compress") { module.compressPending() }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
            }
        }
    }

    /// "4,2 MB → ≈ 1,1 MB (−74 %)", "4,2 MB → …" while working it out.
    static func sizes(original: Int64, estimate: Int64?, isEstimating: Bool) -> String {
        let before = ConverterModule.bytes(original)
        if isEstimating { return "\(before) → …" }
        guard let estimate else { return before }
        guard estimate < original else {
            return "\(before) · " + String(localized: "won't get smaller")
        }
        let percent = Int((Double(original - estimate) / Double(max(original, 1)) * 100).rounded())
        return "\(before) → ≈ \(ConverterModule.bytes(estimate)) (−\(percent) %)"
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
        let compressing = settings.mode == .compress

        LabeledContent("Action") {
            SlidingSegments(options: ConverterMode.allCases, selection: $settings.mode) { Text($0.title) }
        }

        if !compressing {
            LabeledContent("Format") {
                SlidingSegments(options: ConvertFormat.allCases, selection: $settings.format) { Text(verbatim: $0.name) }
            }
        }

        Picker("Size", selection: $settings.size) {
            ForEach(ConvertSize.allCases) { Text($0.title).tag($0) }
        }

        if compressing || settings.format.isLossy {
            qualityRow
        }

        if !compressing && settings.format == .pdf {
            Toggle("Combine images into one PDF", isOn: $settings.combineIntoOnePDF)
        }
    }

    /// JPEG, HEIC and PDF have a quality setting; PNG and TIFF are lossless.
    /// Compressing keeps the original format, so quality applies to JPEG and HEIC there.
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
        var text = "→ " + (outputs.first?.lastPathComponent ?? "")
        if result.inputBytes > 0, result.outputBytes > 0 {
            text += " · " + ConverterModule.bytes(result.inputBytes) + " → " + ConverterModule.bytes(result.outputBytes)
            let percent = Int((Double(result.savedBytes) / Double(result.inputBytes) * 100).rounded())
            if percent > 0 { text += " (−\(percent) %)" }
        }
        return text
    }
}
