import AppKit

/// Finder's Quick Actions / Services menu: "Convert to JPEG", "Convert to PNG",
/// "Convert to PDF" and "Compress Images".
/// The items are declared in Config/CmdPlus-Info.plist (NSServices); `userData` is the format.
final class ConverterService: NSObject {
    static let shared = ConverterService()

    @objc func convertFiles(_ pasteboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        let urls = pasteboard.readObjects(
            forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]
        ) as? [URL] ?? []
        guard !urls.isEmpty else { return }
        // "compress" keeps each file's format; otherwise userData names the format.
        let mode: ConverterMode = userData == "compress" ? .compress : .convert
        let format = userData.flatMap(ConvertFormat.init)

        let manager = ModuleManager.shared
        let id = ConverterModule.descriptor.id
        if manager.module(for: id) == nil {
            // The module is off — ask before turning it on.
            NSApp.activate()
            let alert = NSAlert()
            alert.messageText = String(localized: "Converter is turned off")
            alert.informativeText = String(localized: "Turn it on to convert files from Finder. You can turn it off again in CmdPlus Settings.")
            alert.addButton(withTitle: String(localized: "Turn On and Convert"))
            alert.addButton(withTitle: String(localized: "Cancel"))
            guard alert.runModal() == .alertFirstButtonReturn else { return }
            manager.setEnabled(true, for: id)
        }
        (manager.module(for: id) as? ConverterModule)?.convert(urls, mode: mode, format: format)
    }
}
