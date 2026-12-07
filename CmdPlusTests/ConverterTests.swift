import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import CmdPlus

/// Temp folder with generated images and PDFs. Never touches real files.
private struct Fixtures {
    let folder = FileManager.default.temporaryDirectory
        .appending(path: "CmdPlusConverter-\(UUID().uuidString)", directoryHint: .isDirectory)

    init() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    func cleanUp() {
        try? FileManager.default.removeItem(at: folder)
    }

    static func makeImage(width: Int, height: Int, alpha: Bool) -> CGImage {
        let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: (alpha ? CGImageAlphaInfo.premultipliedLast : .noneSkipLast).rawValue
        )!
        context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width / 2, height: height))
        if !alpha {
            context.setFillColor(CGColor(red: 0, green: 0, blue: 1, alpha: 1))
            context.fill(CGRect(x: width / 2, y: 0, width: width - width / 2, height: height))
        }
        return context.makeImage()!
    }

    @discardableResult
    func image(_ name: String, type: UTType = .png, width: Int = 400, height: Int = 200,
               alpha: Bool = false, properties: [CFString: Any] = [:]) -> URL {
        let url = folder.appending(path: name)
        let destination = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, Self.makeImage(width: width, height: height, alpha: alpha), properties as CFDictionary)
        CGImageDestinationFinalize(destination)
        return url
    }

    /// A PDF with US Letter pages.
    func pdf(_ name: String, pages: Int) -> URL {
        let url = folder.appending(path: name)
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        let context = CGContext(url as CFURL, mediaBox: &box, nil)!
        for _ in 0..<pages {
            context.beginPage(mediaBox: &box)
            context.setFillColor(CGColor(gray: 0, alpha: 1))
            context.fill(CGRect(x: 100, y: 100, width: 200, height: 200))
            context.endPage()
        }
        context.closePDF()
        return url
    }

    func text(_ name: String) throws -> URL {
        let url = folder.appending(path: name)
        try Data("hello".utf8).write(to: url)
        return url
    }
}

private func pixelSize(_ url: URL) -> CGSize? {
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
          let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
          let width = properties[kCGImagePropertyPixelWidth] as? Int,
          let height = properties[kCGImagePropertyPixelHeight] as? Int else { return nil }
    return CGSize(width: width, height: height)
}

private func type(_ url: URL) -> String? {
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
    return CGImageSourceGetType(source) as String?
}

@Suite("Converter")
struct ConverterTests {
    @Test("Plan: images, PDFs and unsupported files")
    func plan() throws {
        let files = try Fixtures()
        defer { files.cleanUp() }
        let png = files.image("a.png")
        let jpg = files.image("b.jpg", type: .jpeg)
        let pdf = files.pdf("c.pdf", pages: 1)
        let txt = try files.text("d.txt")

        let separate = ConversionJob.plan([png, txt, pdf, jpg], options: ConversionOptions(format: .png))
        #expect(separate.jobs.map(\.inputs) == [[png], [pdf], [jpg]])
        #expect(separate.unsupported == [txt])

        let combined = ConversionJob.plan([png, pdf, jpg], options: ConversionOptions(format: .pdf, combineIntoOnePDF: true))
        #expect(combined.jobs.map(\.inputs) == [[png, jpg], [pdf]])

        let apart = ConversionJob.plan([png, jpg], options: ConversionOptions(format: .pdf, combineIntoOnePDF: false))
        #expect(apart.jobs.count == 2)
    }

    @Test("PNG to JPEG, HEIC and TIFF keeps the size", arguments: [ConvertFormat.jpeg, .heic, .tiff])
    func convertsFormats(format: ConvertFormat) throws {
        let files = try Fixtures()
        defer { files.cleanUp() }
        let png = files.image("photo.png")

        let job = try #require(ConversionJob.plan([png], options: ConversionOptions(format: format)).jobs.first)
        let result = FileConverter.run(job, options: ConversionOptions(format: format))

        let output = try #require(result.outputs.first)
        #expect(result.succeeded)
        #expect(output.lastPathComponent == "photo.\(format.fileExtension)")
        #expect(type(output) == format.type.identifier)
        #expect(pixelSize(output) == CGSize(width: 400, height: 200))
    }

    @Test("Never overwrites: same name gets a number")
    func uniqueNames() throws {
        let files = try Fixtures()
        defer { files.cleanUp() }
        let png = files.image("photo.png")
        files.image("photo.jpg", type: .jpeg)

        let options = ConversionOptions(format: .jpeg)
        let first = FileConverter.run(ConversionJob(inputs: [png], kind: .image), options: options)
        let second = FileConverter.run(ConversionJob(inputs: [png], kind: .image), options: options)
        #expect(first.outputs.map(\.lastPathComponent) == ["photo 2.jpg"])
        #expect(second.outputs.map(\.lastPathComponent) == ["photo 3.jpg"])
    }

    @Test("Resizes the long side and never enlarges")
    func resizes() throws {
        let files = try Fixtures()
        defer { files.cleanUp() }
        let big = files.image("big.png", width: 2000, height: 1000)
        let small = files.image("small.png", width: 300, height: 100)

        let options = ConversionOptions(format: .png, size: .px640)
        let bigResult = FileConverter.run(ConversionJob(inputs: [big], kind: .image), options: options)
        let smallResult = FileConverter.run(ConversionJob(inputs: [small], kind: .image), options: options)
        #expect(pixelSize(try #require(bigResult.outputs.first)) == CGSize(width: 640, height: 320))
        #expect(pixelSize(try #require(smallResult.outputs.first)) == CGSize(width: 300, height: 100))
    }

    @Test("EXIF rotation is applied to the pixels")
    func orientation() throws {
        let files = try Fixtures()
        defer { files.cleanUp() }
        // Orientation 6: stored landscape, shown rotated 90°.
        let rotated = files.image("rotated.jpg", type: .jpeg, properties: [kCGImagePropertyOrientation: 6])

        let result = FileConverter.run(ConversionJob(inputs: [rotated], kind: .image), options: ConversionOptions(format: .png))
        let output = try #require(result.outputs.first)
        #expect(pixelSize(output) == CGSize(width: 200, height: 400))
        let properties = CGImageSourceCopyPropertiesAtIndex(CGImageSourceCreateWithURL(output as CFURL, nil)!, 0, nil) as? [CFString: Any]
        #expect((properties?[kCGImagePropertyOrientation] as? Int ?? 1) == 1)
    }

    @Test("Removing metadata drops location")
    func removesMetadata() throws {
        let files = try Fixtures()
        defer { files.cleanUp() }
        let gps: [CFString: Any] = [kCGImagePropertyGPSLatitude: 38.5, kCGImagePropertyGPSLatitudeRef: "N"]
        let photo = files.image("geo.jpg", type: .jpeg, properties: [kCGImagePropertyGPSDictionary: gps])

        func hasGPS(_ removeMetadata: Bool) throws -> Bool {
            let options = ConversionOptions(format: .jpeg, removeMetadata: removeMetadata)
            let output = try #require(FileConverter.run(ConversionJob(inputs: [photo], kind: .image), options: options).outputs.first)
            let properties = CGImageSourceCopyPropertiesAtIndex(CGImageSourceCreateWithURL(output as CFURL, nil)!, 0, nil) as? [CFString: Any]
            return properties?[kCGImagePropertyGPSDictionary] != nil
        }
        #expect(try hasGPS(false))
        #expect(try !hasGPS(true))
    }

    @Test("Transparent PNG to JPEG gets a white background")
    func flattensTransparency() throws {
        let image = Fixtures.makeImage(width: 4, height: 4, alpha: true)
        let flat = FileConverter.flattened(image)
        #expect(!FileConverter.hasAlpha(flat))

        // The right half was transparent — it must be white, not black.
        let context = CGContext(
            data: nil, width: 4, height: 4, bitsPerComponent: 8, bytesPerRow: 16,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        )!
        context.draw(flat, in: CGRect(x: 0, y: 0, width: 4, height: 4))
        let pixels = context.data!.assumingMemoryBound(to: UInt8.self)
        let rightPixel = 3 * 4 // row 0, column 3
        #expect(pixels[rightPixel] == 255 && pixels[rightPixel + 1] == 255 && pixels[rightPixel + 2] == 255)
    }

    @Test("Images combine into one PDF, a page each")
    func imagesToPDF() throws {
        let files = try Fixtures()
        defer { files.cleanUp() }
        let a = files.image("first.jpg", type: .jpeg)
        let b = files.image("second.png", alpha: true)

        let options = ConversionOptions(format: .pdf)
        let job = try #require(ConversionJob.plan([a, b], options: options).jobs.first)
        let result = FileConverter.run(job, options: options)
        let output = try #require(result.outputs.first)
        #expect(output.lastPathComponent == "first.pdf")
        let document = try #require(CGPDFDocument(output as CFURL))
        #expect(document.numberOfPages == 2)
        #expect(document.page(at: 1)?.getBoxRect(.mediaBox).size == CGSize(width: 400, height: 200))
    }

    @Test("A one-page PDF becomes one image next to it")
    func onePagePDF() throws {
        let files = try Fixtures()
        defer { files.cleanUp() }
        let pdf = files.pdf("doc.pdf", pages: 1)

        let result = FileConverter.run(ConversionJob(inputs: [pdf], kind: .pdf), options: ConversionOptions(format: .png))
        #expect(result.outputs.map(\.lastPathComponent) == ["doc.png"])
        // Letter at 2× = 1224 × 1584.
        #expect(pixelSize(try #require(result.outputs.first)) == CGSize(width: 1224, height: 1584))
    }

    @Test("A multi-page PDF becomes a folder of images")
    func multiPagePDF() throws {
        let files = try Fixtures()
        defer { files.cleanUp() }
        let pdf = files.pdf("book.pdf", pages: 3)

        let options = ConversionOptions(format: .jpeg, size: .px1280)
        let result = FileConverter.run(ConversionJob(inputs: [pdf], kind: .pdf), options: options)
        #expect(result.outputs.map(\.lastPathComponent) == ["book 1.jpg", "book 2.jpg", "book 3.jpg"])
        #expect(result.outputs.allSatisfy { $0.deletingLastPathComponent().lastPathComponent == "book" })
        #expect(pixelSize(try #require(result.outputs.first))?.height == 1280)
    }

    @Test("Errors: PDF to PDF and broken files")
    func errors() throws {
        let files = try Fixtures()
        defer { files.cleanUp() }
        let pdf = files.pdf("doc.pdf", pages: 1)
        let broken = files.folder.appending(path: "broken.png")
        try Data("not an image".utf8).write(to: broken)

        let toPDF = FileConverter.run(ConversionJob(inputs: [pdf], kind: .pdf), options: ConversionOptions(format: .pdf))
        #expect(toPDF.error == .alreadyPDF)
        let unreadable = FileConverter.run(ConversionJob(inputs: [broken], kind: .image), options: ConversionOptions(format: .jpeg))
        #expect(unreadable.error == .unreadable)
        #expect(unreadable.outputs.isEmpty)
    }

    @Test("Output folder setting is used")
    func outputFolder() throws {
        let files = try Fixtures()
        defer { files.cleanUp() }
        let png = files.image("photo.png")
        let target = files.folder.appending(path: "out", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)

        let result = FileConverter.run(ConversionJob(inputs: [png], kind: .image), options: ConversionOptions(format: .jpeg, outputFolder: target))
        #expect(result.outputs.first?.deletingLastPathComponent().standardizedFileURL == target.standardizedFileURL)
    }
}

@Suite("Compressing")
struct CompressTests {
    private func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "CmdPlusCompress-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// A noisy photo-like JPEG saved at top quality — big, so there's room to shrink.
    private func photo(in folder: URL, name: String = "photo.jpg", type: UTType = .jpeg) -> URL {
        let width = 800, height = 600
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        var generator = SystemRandomNumberGenerator()
        for y in stride(from: 0, to: height, by: 4) {
            for x in stride(from: 0, to: width, by: 4) {
                context.setFillColor(CGColor(red: .random(in: 0...1, using: &generator), green: CGFloat(x) / CGFloat(width),
                                             blue: CGFloat(y) / CGFloat(height), alpha: 1))
                context.fill(CGRect(x: x, y: y, width: 4, height: 4))
            }
        }
        let url = folder.appending(path: name)
        let destination = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, context.makeImage()!, [kCGImageDestinationLossyCompressionQuality: 1.0] as CFDictionary)
        CGImageDestinationFinalize(destination)
        return url
    }

    @Test("Keeps the format, saves a smaller copy and reports both sizes")
    func compressesJPEG() throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let input = photo(in: dir)
        let options = ConversionOptions(compress: true, quality: 0.5)

        let result = FileConverter.run(ConversionJob(inputs: [input], kind: .image), options: options)
        let output = try #require(result.outputs.first)
        #expect(result.succeeded)
        let name = "photo"
        #expect(output.lastPathComponent == String(localized: "\(name) compressed") + ".jpg")
        #expect(output.pathExtension == "jpg")
        #expect(result.inputBytes == FileConverter.fileSize(input))
        #expect(result.outputBytes < result.inputBytes)
        #expect(result.savedBytes > 0)
        // The original is untouched.
        #expect(FileManager.default.fileExists(atPath: input.path))
    }

    @Test("HEIC stays HEIC, others that can't be written become JPEG")
    func keepsFormat() {
        #expect(ConvertFormat.keeping(.heic) == .heic)
        #expect(ConvertFormat.keeping(.png) == .png)
        #expect(ConvertFormat.keeping(.jpeg) == .jpeg)
        #expect(ConvertFormat.keeping(.webP) == .jpeg)
        #expect(ConvertFormat.keeping(.gif) == .jpeg)
    }

    @Test("A copy that isn't smaller is thrown away")
    func notSmaller() throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        // Already compressed hard: re-saving at top quality can only grow.
        let input = photo(in: dir)
        let small = FileConverter.run(ConversionJob(inputs: [input], kind: .image), options: ConversionOptions(compress: true, quality: 0.2))
        let tiny = try #require(small.outputs.first)

        let again = FileConverter.run(ConversionJob(inputs: [tiny], kind: .image), options: ConversionOptions(compress: true, quality: 1))
        #expect(again.error == .notSmaller)
        #expect(again.outputs.isEmpty)
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        #expect(leftovers.count == 2)
    }

    @Test("PDFs aren't compressed yet, and images aren't combined when compressing")
    func pdfAndPlan() throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let pdf = dir.appending(path: "doc.pdf")
        var box = CGRect(x: 0, y: 0, width: 100, height: 100)
        let context = CGContext(pdf as CFURL, mediaBox: &box, nil)!
        context.beginPage(mediaBox: &box); context.endPage(); context.closePDF()

        let result = FileConverter.run(ConversionJob(inputs: [pdf], kind: .pdf), options: ConversionOptions(compress: true))
        #expect(result.error == .cantCompressPDF)

        let a = photo(in: dir, name: "a.jpg"), b = photo(in: dir, name: "b.jpg")
        let plan = ConversionJob.plan([a, b], options: ConversionOptions(format: .pdf, compress: true))
        #expect(plan.jobs.count == 2)
    }

    @Test("The preview size is exactly the size of the compressed file")
    func estimateMatches() throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let input = photo(in: dir)
        let options = ConversionOptions(compress: true, quality: 0.6, size: .px640)

        let estimate = try #require(FileConverter.estimatedCompressedSize(input, options: options))
        let result = FileConverter.run(ConversionJob(inputs: [input], kind: .image), options: options)
        #expect(result.outputBytes == estimate)
        #expect(FileConverter.estimatedCompressedSize(dir.appending(path: "missing.jpg"), options: options) == nil)
    }

    @Test("In Compress mode dropped photos wait with their sizes until Compress is pressed")
    func pendingFlow() async throws {
        let dir = try folder()
        let env = TestEnvironment()
        defer { try? FileManager.default.removeItem(at: dir); env.cleanUp() }
        let settings = ConverterSettings(defaults: env.defaults)
        settings.mode = .compress
        settings.quality = 0.4
        let module = ConverterModule(settings: settings)
        let input = photo(in: dir)

        module.convert([input])
        #expect(module.pending.count == 1)
        #expect(module.results.isEmpty)
        while module.pending.contains(where: \.isEstimating) { try await Task.sleep(for: .milliseconds(20)) }
        let estimate = try #require(module.pending.first?.estimatedBytes)
        #expect(estimate < module.pendingOriginalBytes)

        module.compressPending()
        #expect(module.pending.isEmpty)
        while module.isConverting { try await Task.sleep(for: .milliseconds(20)) }
        #expect(module.results.first?.outputBytes == estimate)
        module.stop()
    }
}
