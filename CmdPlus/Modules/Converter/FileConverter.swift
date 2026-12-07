import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// What kind of file an input is.
nonisolated enum ConvertInputKind: Sendable {
    case image, pdf

    init?(url: URL) {
        let type = (try? url.resourceValues(forKeys: [.contentTypeKey]))?.contentType
            ?? UTType(filenameExtension: url.pathExtension)
        guard let type else { return nil }
        if type.conforms(to: .pdf) {
            self = .pdf
        } else if type.conforms(to: .image) {
            self = .image
        } else {
            return nil
        }
    }
}

/// One unit of work: usually one file, or several images that become one PDF.
nonisolated struct ConversionJob: Sendable, Equatable {
    let inputs: [URL]
    let kind: ConvertInputKind

    /// Splits dropped files into jobs. Files that aren't images or PDFs are returned separately.
    static func plan(_ urls: [URL], options: ConversionOptions) -> (jobs: [ConversionJob], unsupported: [URL]) {
        var jobs: [ConversionJob] = []
        var images: [URL] = []
        var unsupported: [URL] = []
        let combine = !options.compress && options.format == .pdf && options.combineIntoOnePDF

        for url in urls {
            switch ConvertInputKind(url: url) {
            case .image where combine:
                images.append(url)
            case .image:
                jobs.append(ConversionJob(inputs: [url], kind: .image))
            case .pdf:
                jobs.append(ConversionJob(inputs: [url], kind: .pdf))
            case nil:
                unsupported.append(url)
            }
        }
        if !images.isEmpty {
            // Keep the combined PDF where the first image was in the list.
            jobs.insert(ConversionJob(inputs: images, kind: .image), at: 0)
        }
        return (jobs, unsupported)
    }
}

nonisolated enum ConversionError: Error, Sendable, Equatable {
    case unsupported
    case unreadable
    case passwordProtected
    case alreadyPDF
    case writeFailed
    case cantCompressPDF
    case notSmaller

    var message: String {
        switch self {
        case .unsupported: String(localized: "Not an image or PDF")
        case .unreadable: String(localized: "Can't read this file")
        case .passwordProtected: String(localized: "The PDF is password-protected")
        case .alreadyPDF: String(localized: "Already a PDF")
        case .writeFailed: String(localized: "Couldn't save the result")
        case .cantCompressPDF: String(localized: "PDFs can't be compressed yet")
        case .notSmaller: String(localized: "Already as small as it gets")
        }
    }
}

nonisolated struct ConversionResult: Sendable, Identifiable {
    let id = UUID()
    let inputs: [URL]
    let outputs: [URL]
    let error: ConversionError?
    /// File sizes before and after, in bytes.
    var inputBytes: Int64 = 0
    var outputBytes: Int64 = 0

    var succeeded: Bool { error == nil }

    /// Bytes saved; negative when the result is bigger.
    var savedBytes: Int64 { succeeded ? inputBytes - outputBytes : 0 }
}

/// Converts images and PDFs with system frameworks only (ImageIO, Core Graphics).
/// Never overwrites anything: results get Finder-style names like "Photo 2.jpg".
/// Runs off the main thread.
nonisolated enum FileConverter {
    /// PDF pages are rendered at 2× (144 dpi) unless a size is chosen.
    static let pdfRenderScale: CGFloat = 2
    /// Guard against giant posters eating memory.
    static let maxRenderedSide: CGFloat = 10_000

    static func run(_ job: ConversionJob, options: ConversionOptions) -> ConversionResult {
        let inputBytes = job.inputs.reduce(0) { $0 + fileSize($1) }
        do {
            let outputs = try options.compress ? compress(job, options: options) : convert(job, options: options)
            var result = ConversionResult(inputs: job.inputs, outputs: outputs, error: nil)
            result.inputBytes = inputBytes
            result.outputBytes = outputs.reduce(0) { $0 + fileSize($1) }
            return result
        } catch {
            var result = ConversionResult(inputs: job.inputs, outputs: [], error: error as? ConversionError ?? .writeFailed)
            result.inputBytes = inputBytes
            return result
        }
    }

    static func fileSize(_ url: URL) -> Int64 {
        Int64((try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
    }

    /// Same format, smaller file: "Photo compressed.jpg". A result that isn't
    /// smaller than the original is thrown away.
    private static func compress(_ job: ConversionJob, options: ConversionOptions) throws -> [URL] {
        guard let input = job.inputs.first else { return [] }
        guard job.kind == .image else { throw ConversionError.cantCompressPDF }
        let (data, format) = try compressedData(input, options: options)
        guard Int64(data.count) < fileSize(input) else { throw ConversionError.notSmaller }

        let folder = options.outputFolder ?? input.deletingLastPathComponent()
        let name = String(localized: "\(input.deletingPathExtension().lastPathComponent) compressed")
        let output = uniqueURL(in: folder, name: name, extension: format.fileExtension)
        do {
            try data.write(to: output, options: .atomic)
        } catch {
            throw ConversionError.writeFailed
        }
        return [output]
    }

    /// Size the compressed file would have — encoded in memory exactly as `compress` would
    /// write it, so the preview matches the result. Nil for files that can't be compressed.
    static func estimatedCompressedSize(_ input: URL, options: ConversionOptions) -> Int64? {
        guard ConvertInputKind(url: input) == .image,
              let (data, _) = try? compressedData(input, options: options) else { return nil }
        return Int64(data.count)
    }

    /// The image re-encoded in its own format with the chosen quality and size.
    private static func compressedData(_ input: URL, options: ConversionOptions) throws -> (Data, ConvertFormat) {
        let type = (try? input.resourceValues(forKeys: [.contentTypeKey]))?.contentType
            ?? UTType(filenameExtension: input.pathExtension)
        var settings = options
        settings.format = ConvertFormat.keeping(type)
        let loaded = try loadImage(input, maxPixels: options.size.maxPixels)
        let image = settings.format.supportsTransparency ? loaded.image : flattened(loaded.image)
        return (try encode(image, properties: loaded.properties, options: settings), settings.format)
    }

    private static func convert(_ job: ConversionJob, options: ConversionOptions) throws -> [URL] {
        guard let first = job.inputs.first else { return [] }
        let folder = options.outputFolder ?? first.deletingLastPathComponent()
        let name = first.deletingPathExtension().lastPathComponent

        switch (job.kind, options.format) {
        case (.pdf, .pdf):
            throw ConversionError.alreadyPDF
        case (.image, .pdf):
            let output = uniqueURL(in: folder, name: name, extension: "pdf")
            try makePDF(from: job.inputs, to: output, options: options)
            return [output]
        case (.image, _):
            let loaded = try loadImage(first, maxPixels: options.size.maxPixels)
            let output = uniqueURL(in: folder, name: name, extension: options.format.fileExtension)
            let image = options.format.supportsTransparency ? loaded.image : flattened(loaded.image)
            try write(image, properties: loaded.properties, to: output, options: options)
            return [output]
        case (.pdf, _):
            return try renderPDF(first, into: folder, name: name, options: options)
        }
    }

    // MARK: - Reading

    struct LoadedImage {
        let image: CGImage
        let properties: [CFString: Any]
        /// Size in points for a PDF page, from the image's own resolution.
        let pageSize: CGSize
    }

    /// Decodes an image upright (EXIF orientation applied), shrunk to `maxPixels` if needed.
    static func loadImage(_ url: URL, maxPixels: Int?) throws -> LoadedImage {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetCount(source) > 0 else {
            throw ConversionError.unreadable
        }
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] ?? [:]
        var width = properties[kCGImagePropertyPixelWidth] as? Int ?? 0
        var height = properties[kCGImagePropertyPixelHeight] as? Int ?? 0
        // Orientations 5–8 are rotated by 90°.
        if (properties[kCGImagePropertyOrientation] as? Int ?? 1) >= 5 {
            swap(&width, &height)
        }

        var thumbnailOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        let longSide = max(width, height)
        if let limit = maxPixels ?? (longSide > 0 ? longSide : nil) {
            thumbnailOptions[kCGImageSourceThumbnailMaxPixelSize] = longSide > 0 ? min(limit, longSide) : limit
        }
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbnailOptions as CFDictionary) else {
            throw ConversionError.unreadable
        }

        let dpi = (properties[kCGImagePropertyDPIWidth] as? Double).flatMap { $0 > 0 ? $0 : nil } ?? 72
        let pixels = longSide > 0
            ? CGSize(width: width, height: height)
            : CGSize(width: image.width, height: image.height)
        let pageSize = CGSize(width: pixels.width * 72 / dpi, height: pixels.height * 72 / dpi)
        return LoadedImage(image: image, properties: properties, pageSize: pageSize)
    }

    // MARK: - Writing images

    /// Metadata worth carrying over. Pixel size, orientation and color model come from the new image.
    private static let keptMetadata: [CFString] = [
        kCGImagePropertyExifDictionary, kCGImagePropertyGPSDictionary, kCGImagePropertyTIFFDictionary,
        kCGImagePropertyIPTCDictionary, kCGImagePropertyDPIWidth, kCGImagePropertyDPIHeight,
    ]
    /// Metadata that says nothing about the user — kept even when metadata is removed.
    private static let neutralMetadata: [CFString] = [kCGImagePropertyDPIWidth, kCGImagePropertyDPIHeight]

    static func write(_ image: CGImage, properties: [CFString: Any], to url: URL, options: ConversionOptions) throws {
        let data = try encode(image, properties: properties, options: options)
        do {
            try data.write(to: url, options: .atomic)
        } catch {
            throw ConversionError.writeFailed
        }
    }

    /// Encodes an image in `options.format`, in memory.
    static func encode(_ image: CGImage, properties: [CFString: Any], options: ConversionOptions) throws -> Data {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            data, options.format.type.identifier as CFString, 1, nil
        ) else {
            throw ConversionError.writeFailed
        }
        let keys = options.removeMetadata ? neutralMetadata : keptMetadata
        var output = properties.filter { keys.contains($0.key) }
        // The pixels are already upright.
        output[kCGImagePropertyOrientation] = 1
        if var tiff = output[kCGImagePropertyTIFFDictionary] as? [CFString: Any] {
            tiff[kCGImagePropertyTIFFOrientation] = 1
            output[kCGImagePropertyTIFFDictionary] = tiff
        }
        if options.format.isLossy {
            output[kCGImageDestinationLossyCompressionQuality] = options.quality
        }
        CGImageDestinationAddImage(destination, image, output as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw ConversionError.writeFailed }
        return data as Data
    }

    static func hasAlpha(_ image: CGImage) -> Bool {
        switch image.alphaInfo {
        case .none, .noneSkipFirst, .noneSkipLast: false
        default: true
        }
    }

    /// Puts a transparent image on white — JPEG would turn transparency black.
    static func flattened(_ image: CGImage) -> CGImage {
        guard hasAlpha(image),
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
              ) else {
            return image
        }
        let rect = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(rect)
        context.draw(image, in: rect)
        return context.makeImage() ?? image
    }

    // MARK: - Images → PDF

    private static func makePDF(from urls: [URL], to output: URL, options: ConversionOptions) throws {
        let info = [kCGPDFContextCreator: "CmdPlus"] as CFDictionary
        guard let context = CGContext(output as CFURL, mediaBox: nil, info) else {
            throw ConversionError.writeFailed
        }
        do {
            for url in urls {
                try autoreleasepool {
                    let loaded = try loadImage(url, maxPixels: options.size.maxPixels)
                    var box = CGRect(origin: .zero, size: loaded.pageSize)
                    context.beginPage(mediaBox: &box)
                    context.draw(pdfImage(loaded.image, quality: options.quality), in: box)
                    context.endPage()
                }
            }
            context.closePDF()
        } catch {
            context.closePDF()
            try? FileManager.default.removeItem(at: output)
            throw error
        }
    }

    /// Opaque images go into the PDF as JPEG data, otherwise Core Graphics stores raw pixels
    /// and a photo turns into a huge file. Transparent ones keep their alpha (lossless).
    private static func pdfImage(_ image: CGImage, quality: Double) -> CGImage {
        guard !hasAlpha(image) else { return image }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else {
            return image
        }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        guard CGImageDestinationFinalize(destination),
              let provider = CGDataProvider(data: data),
              let jpeg = CGImage(jpegDataProviderSource: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent) else {
            return image
        }
        return jpeg
    }

    // MARK: - PDF → images

    /// One page becomes one file. Several pages go into a new folder named after the PDF.
    private static func renderPDF(_ url: URL, into folder: URL, name: String, options: ConversionOptions) throws -> [URL] {
        guard let document = CGPDFDocument(url as CFURL) else { throw ConversionError.unreadable }
        if !document.isUnlocked && !document.unlockWithPassword("") {
            throw ConversionError.passwordProtected
        }
        let count = document.numberOfPages
        guard count > 0 else { throw ConversionError.unreadable }

        var pagesFolder = folder
        if count > 1 {
            pagesFolder = uniqueURL(in: folder, name: name, extension: nil)
            do {
                try FileManager.default.createDirectory(at: pagesFolder, withIntermediateDirectories: true)
            } catch {
                throw ConversionError.writeFailed
            }
        }

        var outputs: [URL] = []
        for index in 1...count {
            try autoreleasepool {
                guard let page = document.page(at: index), let image = render(page, size: options.size) else {
                    throw ConversionError.unreadable
                }
                let pageName = count > 1 ? "\(name) \(index)" : name
                let output = uniqueURL(in: pagesFolder, name: pageName, extension: options.format.fileExtension)
                let dpi = 72 * CGFloat(image.width) / max(pageSize(page).width, 1)
                let properties: [CFString: Any] = [kCGImagePropertyDPIWidth: dpi, kCGImagePropertyDPIHeight: dpi]
                try write(image, properties: properties, to: output, options: options)
                outputs.append(output)
            }
        }
        return outputs
    }

    /// Visible page size in points, with the page's rotation applied.
    private static func pageSize(_ page: CGPDFPage) -> CGSize {
        let box = page.getBoxRect(.cropBox)
        return abs(page.rotationAngle) % 180 == 90
            ? CGSize(width: box.height, height: box.width)
            : box.size
    }

    static func render(_ page: CGPDFPage, size: ConvertSize) -> CGImage? {
        let pointSize = pageSize(page)
        let longSide = max(pointSize.width, pointSize.height)
        guard longSide > 0 else { return nil }
        var scale = size.maxPixels.map { CGFloat($0) / longSide } ?? pdfRenderScale
        scale = min(scale, maxRenderedSide / longSide)

        let width = Int((pointSize.width * scale).rounded())
        let height = Int((pointSize.height * scale).rounded())
        guard width > 0, height > 0,
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
              ) else {
            return nil
        }
        // Pages are drawn on white like in Preview.
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.interpolationQuality = .high
        context.scaleBy(x: scale, y: scale)
        context.concatenate(page.getDrawingTransform(
            .cropBox, rect: CGRect(origin: .zero, size: pointSize), rotate: 0, preserveAspectRatio: true
        ))
        context.drawPDFPage(page)
        return context.makeImage()
    }

    // MARK: - Names

    /// "Photo.jpg", then "Photo 2.jpg", "Photo 3.jpg"… like Finder. `nil` extension — a folder.
    static func uniqueURL(in folder: URL, name: String, extension ext: String?) -> URL {
        func candidate(_ base: String) -> URL {
            if let ext {
                folder.appending(path: "\(base).\(ext)", directoryHint: .notDirectory)
            } else {
                folder.appending(path: base, directoryHint: .isDirectory)
            }
        }
        var url = candidate(name)
        var number = 2
        while FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) {
            url = candidate("\(name) \(number)")
            number += 1
        }
        return url
    }
}
