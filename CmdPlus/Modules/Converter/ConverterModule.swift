import AppKit
import Observation
import SwiftUI
import UniformTypeIdentifiers

/// File converter: images ⇄ JPEG/PNG/HEIC/TIFF/PDF and PDF pages → images.
/// Costs nothing while idle: the window and the work exist only on demand.
@Observable
final class ConverterModule: AppModule {
    static let descriptor = ModuleDescriptor(
        id: "converter",
        title: "Converter",
        summary: "Convert images and PDFs: HEIC, JPEG, PNG, TIFF, PDF.",
        systemImage: "arrow.left.arrow.right",
        tint: .orange,
        make: { ConverterModule() }
    )

    let settings: ConverterSettings
    /// Results of the current or last batch.
    private(set) var results: [ConversionResult] = []
    private(set) var total = 0
    private(set) var done = 0

    @ObservationIgnored private var queue: [(job: ConversionJob, options: ConversionOptions)] = []
    @ObservationIgnored private var worker: Task<Void, Never>?
    @ObservationIgnored private var window: ConverterWindowController?

    init(settings: ConverterSettings = ConverterSettings()) {
        self.settings = settings
    }

    func start() {}

    func stop() {
        queue.removeAll()
        worker?.cancel()
        window?.close()
        window = nil
    }

    func makeTile() -> AnyView {
        AnyView(ConverterTileView(module: self))
    }

    func makeSettingsView() -> AnyView {
        AnyView(ConverterSettingsView(module: self))
    }

    // MARK: - Converting

    var isConverting: Bool { done < total }
    var succeededCount: Int { results.count(where: \.succeeded) }
    var failedCount: Int { results.count - succeededCount }
    var outputs: [URL] { results.flatMap(\.outputs) }

    /// Queues files with the current settings. `format` overrides the saved format.
    func convert(_ urls: [URL], format: ConvertFormat? = nil) {
        let options = settings.options(format: format)
        let plan = ConversionJob.plan(urls, options: options)
        if !isConverting {
            // A new batch replaces the last one's results.
            results = []
            total = 0
            done = 0
        }
        results += plan.unsupported.map { ConversionResult(inputs: [$0], outputs: [], error: .unsupported) }
        queue += plan.jobs.map { ($0, options) }
        total += plan.jobs.count
        if plan.jobs.isEmpty {
            finished()
        } else if worker == nil {
            worker = Task { [weak self] in await self?.drain() }
        }
    }

    /// Converts one job at a time off the main thread, so the UI stays smooth
    /// and memory holds a single image.
    private func drain() async {
        while !queue.isEmpty, !Task.isCancelled {
            let (job, options) = queue.removeFirst()
            let result = await Task.detached(priority: .userInitiated) {
                FileConverter.run(job, options: options)
            }.value
            results.append(result)
            done += 1
        }
        worker = nil
        finished()
    }

    /// Problems shouldn't go unnoticed when files came from Finder: show them.
    private func finished() {
        if failedCount > 0 { showWindow() }
    }

    // MARK: - Window

    func showWindow() {
        if window == nil {
            window = ConverterWindowController(module: self) { [weak self] in
                // Free the window and its views once closed.
                self?.window = nil
            }
        }
        window?.show()
    }

    func chooseFiles() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image, .pdf]
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.prompt = String(localized: "Convert")
        NSApp.activate()
        guard panel.runModal() == .OK else { return }
        convert(panel.urls)
    }

    func revealOutputs() {
        NSWorkspace.shared.activateFileViewerSelecting(outputs)
    }

    /// "Converting 3 of 10…", "Converted: 5, failed: 1" or the chosen format.
    var status: String {
        if isConverting {
            return String(localized: "Converting \(done + 1) of \(total)…")
        }
        if results.isEmpty {
            return String(localized: "To \(settings.format.name) · drop files here")
        }
        if failedCount == 0 {
            return String(localized: "Converted: \(succeededCount)")
        }
        return String(localized: "Converted: \(succeededCount), failed: \(failedCount)")
    }
}
