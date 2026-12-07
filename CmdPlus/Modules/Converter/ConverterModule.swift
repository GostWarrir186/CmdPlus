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
        summary: "Convert and compress images and PDFs: HEIC, JPEG, PNG, TIFF, PDF.",
        systemImage: "arrow.left.arrow.right",
        tint: .orange,
        make: { ConverterModule() }
    )

    let settings: ConverterSettings
    /// Results of the current or last batch.
    private(set) var results: [ConversionResult] = []
    private(set) var total = 0
    private(set) var done = 0

    /// Photos waiting to be compressed, with the size each would end up at.
    private(set) var pending: [PendingFile] = []

    struct PendingFile: Identifiable {
        let id = UUID()
        let url: URL
        let originalBytes: Int64
        /// Nil while it's being worked out (or if the file can't be read).
        var estimatedBytes: Int64?
        var isEstimating = true
    }

    @ObservationIgnored private var estimateTask: Task<Void, Never>?
    @ObservationIgnored private var queue: [(job: ConversionJob, options: ConversionOptions)] = []
    @ObservationIgnored private var worker: Task<Void, Never>?
    @ObservationIgnored private var window: ConverterWindowController?

    init(settings: ConverterSettings = ConverterSettings()) {
        self.settings = settings
    }

    func start() {}

    func stop() {
        estimateTask?.cancel()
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
    var savedBytes: Int64 { results.reduce(0) { $0 + max($1.savedBytes, 0) } }

    /// Queues files with the current settings. `mode`/`format` override the saved ones.
    func convert(_ urls: [URL], mode: ConverterMode? = nil, format: ConvertFormat? = nil) {
        // In Compress mode, files dropped in CmdPlus wait in a list with their future size.
        // Finder's "Compress Images" passes the mode itself and compresses right away.
        if mode == nil, settings.mode == .compress {
            addPending(urls)
            return
        }
        let options = settings.options(mode: mode, format: format)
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

    // MARK: - Compress preview

    private func addPending(_ urls: [URL]) {
        let known = Set(pending.map(\.url))
        var others: [URL] = []
        for url in urls where !known.contains(url) {
            if ConvertInputKind(url: url) == .image {
                pending.append(PendingFile(url: url, originalBytes: FileConverter.fileSize(url)))
            } else {
                others.append(url)
            }
        }
        // PDFs and other files go straight through, so they show up with their reason.
        if !others.isEmpty { convert(others, mode: .compress) }
        refreshEstimates()
    }

    /// Works out every pending file's compressed size with the current settings.
    /// Called again when quality or size change; a short pause lets a slider settle.
    func refreshEstimates() {
        estimateTask?.cancel()
        guard !pending.isEmpty else { return }
        for index in pending.indices { pending[index].isEstimating = true }
        let options = settings.options(mode: .compress)
        let files = pending.map { ($0.id, $0.url) }
        estimateTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(200))
            for (id, url) in files {
                guard !Task.isCancelled else { return }
                let size = await Task.detached(priority: .userInitiated) {
                    FileConverter.estimatedCompressedSize(url, options: options)
                }.value
                guard !Task.isCancelled, let self, let index = self.pending.firstIndex(where: { $0.id == id }) else { continue }
                self.pending[index].estimatedBytes = size
                self.pending[index].isEstimating = false
            }
        }
    }

    func removePending(_ id: PendingFile.ID) {
        pending.removeAll { $0.id == id }
    }

    func clearPending() {
        estimateTask?.cancel()
        pending = []
    }

    func compressPending() {
        let urls = pending.map(\.url)
        clearPending()
        convert(urls, mode: .compress)
    }

    var pendingOriginalBytes: Int64 { pending.reduce(0) { $0 + $1.originalBytes } }
    /// Total after compressing; files that wouldn't get smaller count at their own size.
    var pendingEstimatedBytes: Int64? {
        guard !pending.contains(where: \.isEstimating) else { return nil }
        return pending.reduce(0) { $0 + min($1.estimatedBytes ?? $1.originalBytes, $1.originalBytes) }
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
        if !pending.isEmpty {
            return String(localized: "Ready to compress: \(pending.count)")
        }
        if results.isEmpty {
            return settings.mode == .compress
                ? String(localized: "Compress · drop files here")
                : String(localized: "To \(settings.format.name) · drop files here")
        }
        var text = failedCount == 0
            ? String(localized: "Converted: \(succeededCount)")
            : String(localized: "Converted: \(succeededCount), failed: \(failedCount)")
        if savedBytes > 0 {
            text += " · " + String(localized: "saved \(Self.bytes(savedBytes))")
        }
        return text
    }

    static func bytes(_ count: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: count, countStyle: .file)
    }
}
