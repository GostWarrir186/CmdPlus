import Foundation
import UniformTypeIdentifiers

/// A format files can be converted to.
nonisolated enum ConvertFormat: String, CaseIterable, Identifiable, Sendable {
    case jpeg, png, heic, tiff, pdf

    var id: String { rawValue }

    /// Short name shown in pickers. Format names aren't translated.
    var name: String {
        switch self {
        case .jpeg: "JPEG"
        case .png: "PNG"
        case .heic: "HEIC"
        case .tiff: "TIFF"
        case .pdf: "PDF"
        }
    }

    var type: UTType {
        switch self {
        case .jpeg: .jpeg
        case .png: .png
        case .heic: .heic
        case .tiff: .tiff
        case .pdf: .pdf
        }
    }

    var fileExtension: String {
        switch self {
        case .jpeg: "jpg"
        default: type.preferredFilenameExtension ?? rawValue
        }
    }

    /// Formats where the quality setting changes the result.
    var isLossy: Bool {
        self == .jpeg || self == .heic || self == .pdf
    }

    var supportsTransparency: Bool {
        self != .jpeg
    }
}

/// Largest side of the result, in pixels. Images are never enlarged.
nonisolated enum ConvertSize: Int, CaseIterable, Identifiable, Sendable {
    case original = 0
    case px3840 = 3840
    case px2560 = 2560
    case px1920 = 1920
    case px1280 = 1280
    case px640 = 640

    var id: Int { rawValue }

    var maxPixels: Int? {
        self == .original ? nil : rawValue
    }

    var title: LocalizedStringResource {
        switch self {
        case .original: "Original Size"
        case .px3840: "3840 px (4K)"
        case .px2560: "2560 px"
        case .px1920: "1920 px (Full HD)"
        case .px1280: "1280 px"
        case .px640: "640 px"
        }
    }
}

/// Where converted files go.
nonisolated enum ConvertDestination: String, CaseIterable, Identifiable, Sendable {
    case sameFolder, downloads

    var id: String { rawValue }

    var title: LocalizedStringResource {
        switch self {
        case .sameFolder: "Next to the Original"
        case .downloads: "Downloads Folder"
        }
    }
}

nonisolated struct ConversionOptions: Sendable, Equatable {
    var format: ConvertFormat = .jpeg
    /// 0...1, used by lossy formats.
    var quality: Double = 0.85
    var size: ConvertSize = .original
    var removeMetadata = false
    /// Several images converted to PDF become one document.
    var combineIntoOnePDF = true
    /// nil — next to each original.
    var outputFolder: URL?
}
