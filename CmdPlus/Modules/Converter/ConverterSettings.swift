import Foundation
import Observation

/// Converter settings, stored in UserDefaults.
@Observable
final class ConverterSettings {
    private enum Key {
        static let format = "converter.format"
        static let mode = "converter.mode"
        static let quality = "converter.quality"
        static let size = "converter.size"
        static let removeMetadata = "converter.removeMetadata"
        static let combineIntoOnePDF = "converter.combineIntoOnePDF"
        static let destination = "converter.destination"
    }

    var mode: ConverterMode {
        didSet { defaults.set(mode.rawValue, forKey: Key.mode) }
    }
    var format: ConvertFormat {
        didSet { defaults.set(format.rawValue, forKey: Key.format) }
    }
    var quality: Double {
        didSet { defaults.set(quality, forKey: Key.quality) }
    }
    var size: ConvertSize {
        didSet { defaults.set(size.rawValue, forKey: Key.size) }
    }
    var removeMetadata: Bool {
        didSet { defaults.set(removeMetadata, forKey: Key.removeMetadata) }
    }
    var combineIntoOnePDF: Bool {
        didSet { defaults.set(combineIntoOnePDF, forKey: Key.combineIntoOnePDF) }
    }
    var destination: ConvertDestination {
        didSet { defaults.set(destination.rawValue, forKey: Key.destination) }
    }

    @ObservationIgnored private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        mode = defaults.string(forKey: Key.mode).flatMap(ConverterMode.init) ?? .convert
        format = defaults.string(forKey: Key.format).flatMap(ConvertFormat.init) ?? .jpeg
        let savedQuality = defaults.object(forKey: Key.quality) as? Double ?? 0.85
        quality = min(max(savedQuality, 0.1), 1)
        size = ConvertSize(rawValue: defaults.integer(forKey: Key.size)) ?? .original
        removeMetadata = defaults.bool(forKey: Key.removeMetadata)
        combineIntoOnePDF = defaults.object(forKey: Key.combineIntoOnePDF) as? Bool ?? true
        destination = defaults.string(forKey: Key.destination).flatMap(ConvertDestination.init) ?? .sameFolder
    }

    /// A snapshot for one run. Finder menu items pass their own mode and format.
    func options(mode modeOverride: ConverterMode? = nil, format override: ConvertFormat? = nil) -> ConversionOptions {
        ConversionOptions(
            format: override ?? format,
            compress: (modeOverride ?? mode) == .compress,
            quality: quality,
            size: size,
            removeMetadata: removeMetadata,
            combineIntoOnePDF: combineIntoOnePDF,
            outputFolder: destination == .downloads
                ? FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
                : nil
        )
    }
}
