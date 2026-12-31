import AppKit
import AVFoundation
import CoreText
import Foundation
import ImageIO
import Synchronization
import Testing
@testable import CachePop

/// Duplicates' deeper check: copies that aren't the same bytes but are the same photo, video or
/// document. Each test writes real files that differ only in format or metadata, and look-alikes
/// that must not match.
@Suite("Likely copies", .serialized)
struct LikelyCopiesTests {
    private final class ProgressLog: Sendable {
        private let updates = Mutex<[FileScanProgress]>([])
        func append(_ update: FileScanProgress) { updates.withLock { $0.append(update) } }
        var values: [FileScanProgress] { updates.withLock { $0 } }
    }

    // MARK: Photos

    @Test func onePictureSavedAsJPEGAndPNGIsALikelyCopy() async throws {
        let fixture = try Fixture()
        let jpeg = try writePicture(fixture.url("Pictures/Sunset.jpg"), variant: 0, type: "public.jpeg")
        let png = try writePicture(fixture.url("Desktop/Sunset edited.png"), variant: 0, type: "public.png")
        let other = try writePicture(fixture.url("Pictures/Forest.jpg"), variant: 1, type: "public.jpeg")

        let sets = await LikelyCopies.find(in: [found(jpeg), found(png), found(other)], identical: [])

        #expect(sets.count == 1)
        #expect(sets.first?.match == .samePhoto)
        #expect(Set(sets.first?.files.map(\.name) ?? []) == ["Sunset.jpg", "Sunset edited.png"])
    }

    @Test func anotherShotOfTheSameSceneIsNotACopy() async throws {
        let fixture = try Fixture()
        // Three people in front of a wall, then again a moment later: they've moved a little
        // and the camera a few pixels. Neither has a capture time saved, as with photos shared
        // through a messaging app.
        let first = try writeScene(fixture.url("Pictures/20f620a7.jpg"), moment: 0)
        let second = try writeScene(fixture.url("Pictures/02e66e32.jpg"), moment: 1)

        let sets = await LikelyCopies.find(in: [found(first), found(second)], identical: [])

        #expect(sets.isEmpty, "Two shots of one scene are different photos")
    }

    @Test func aBurstShotSavedAgainIsStillACopy() async throws {
        let fixture = try Fixture()
        let first = try writeScene(fixture.url("Pictures/20f620a7.jpg"), moment: 0)
        let again = try writeScene(fixture.url("Downloads/20f620a7 (1).png"), moment: 0, type: "public.png", scale: 0.6)

        let sets = await LikelyCopies.find(in: [found(first), found(again)], identical: [])

        #expect(sets.count == 1)
    }

    @Test func aPhotoSavedSmallerAndAsPNGIsStillACopy() async throws {
        let fixture = try Fixture()
        let original = try writePicture(fixture.url("Pictures/a3f1.jpg"), variant: 0, type: "public.jpeg", stripes: true)
        let smaller = try writePicture(fixture.url("Desktop/a3f1 small.png"), variant: 0, type: "public.png", stripes: true, scale: 0.5)
        let squeezed = try writePicture(fixture.url("Downloads/a3f1.jpg"), variant: 0, type: "public.jpeg", stripes: true, quality: 0.5)

        let sets = await LikelyCopies.find(in: [found(original), found(smaller), found(squeezed)], identical: [])

        #expect(sets.count == 1 && sets.first?.files.count == 3)
    }

    @Test func consecutiveCameraNamesAreDifferentShots() async throws {
        let fixture = try Fixture()
        let first = try writePicture(fixture.url("Pictures/IMG_5243.JPG"), variant: 0, type: "public.jpeg")
        let next = try writePicture(fixture.url("Pictures/IMG_5244.JPG"), variant: 0, type: "public.png")
        let copy = try writePicture(fixture.url("Desktop/IMG_5243 copy.png"), variant: 0, type: "public.png")

        let sets = await LikelyCopies.find(in: [found(first), found(next), found(copy)], identical: [])

        #expect(sets.count == 1)
        #expect(Set(sets.first?.files.map(\.name) ?? []) == ["IMG_5243.JPG", "IMG_5243 copy.png"], "IMG_5244 is the next shot")
        #expect(LikelyCopies.shotNumber(URL(fileURLWithPath: "/a/DSC01234.ARW"))?.number == "01234")
        #expect(LikelyCopies.shotNumber(URL(fileURLWithPath: "/a/20f620a7-a508-45df.jpg")) == nil)
    }

    @Test func photosTakenAtDifferentMomentsAreNotCopies() async throws {
        let fixture = try Fixture()
        let first = try writePicture(fixture.url("Pictures/Burst 1.jpg"), variant: 0, type: "public.jpeg", taken: "2026:03:01 10:00:00")
        let second = try writePicture(fixture.url("Pictures/Burst 2.jpg"), variant: 0, type: "public.jpeg", taken: "2026:03:01 10:00:04")

        let sets = await LikelyCopies.find(in: [found(first), found(second)], identical: [])

        #expect(sets.isEmpty, "The same picture taken twice is a retake, not a copy")
    }

    // MARK: Documents

    @Test func aPDFSavedAgainWithANewTitleIsALikelyCopy() async throws {
        let fixture = try Fixture()
        let text = "Statement for March. Opening balance 1,240.00. Closing balance 980.50. Thank you."
        let first = try writePDF(fixture.url("Documents/Statement.pdf"), text: text, title: "March")
        let second = try writePDF(fixture.url("Downloads/Statement-2.pdf"), text: text, title: "Statement (copy)")
        let other = try writePDF(fixture.url("Downloads/April.pdf"), text: "Statement for April. Opening balance 980.50. Closing balance 1,010.00.", title: "April")
        #expect(try Data(contentsOf: first) != Data(contentsOf: second), "Not the same bytes")

        let sets = await LikelyCopies.find(in: [found(first), found(second), found(other)], identical: [])

        #expect(sets.map(\.match) == [.sameDocument])
        #expect(Set(sets.first?.files.map(\.name) ?? []) == ["Statement.pdf", "Statement-2.pdf"])
    }

    @Test func aWordDocumentWithANewAuthorOrFormatIsALikelyCopy() async throws {
        let fixture = try Fixture()
        let text = "Lease agreement\n\nThis agreement is made between the landlord and the tenant for the flat on the second floor."
        let first = try writeWord(fixture.url("Documents/Lease.docx"), text: text, author: "Sam", type: .officeOpenXML)
        let second = try writeWord(fixture.url("Downloads/Lease signed.docx"), text: text, author: "Alex", type: .officeOpenXML)
        let old = try writeWord(fixture.url("Documents/Lease old.doc"), text: text, author: "Sam", type: .docFormat)
        let other = try writeWord(fixture.url("Documents/Notice.docx"), text: "Notice to end the lease agreement at the end of the month, signed by the tenant.", author: "Sam", type: .officeOpenXML)

        let sets = await LikelyCopies.find(in: [found(first), found(second), found(old), found(other)], identical: [])

        #expect(sets.map(\.match) == [.sameDocument])
        #expect(Set(sets.first?.files.map(\.name) ?? []) == ["Lease.docx", "Lease signed.docx", "Lease old.doc"])
    }

    // MARK: Videos

    @Test func aVideoWithDifferentMetadataIsALikelyCopy() async throws {
        let fixture = try Fixture()
        let first = fixture.url("Movies/Trip.mov")
        let second = fixture.url("Desktop/Trip export.mov")
        let other = fixture.url("Movies/Party.mov")
        try await writeVideo(first, title: "Trip", inverted: false)
        try await writeVideo(second, title: "Trip — exported", inverted: false)
        try await writeVideo(other, title: "Party", inverted: true)
        #expect(try Data(contentsOf: first) != Data(contentsOf: second), "Not the same bytes")

        let sets = await LikelyCopies.find(in: [found(first), found(second), found(other)], identical: [])

        #expect(sets.map(\.match) == [.sameVideo])
        #expect(Set(sets.first?.files.map(\.name) ?? []) == ["Trip.mov", "Trip export.mov"])
    }

    // MARK: With the scan

    @Test func theDuplicatesScanListsIdenticalAndLikelyCopiesApart() async throws {
        let fixture = try Fixture()
        let jpeg = try writePicture(fixture.url("Pictures/Sunset.jpg"), variant: 0, type: "public.jpeg")
        try FileManager.default.copyItem(at: jpeg, to: fixture.url("Pictures/Sunset copy.jpg"))
        try writePicture(fixture.url("Desktop/Sunset.png"), variant: 0, type: "public.png")

        let progress = ProgressLog()
        let result = await LiveLargeFilesScanner().scanReportingProgress(
            roots: [fixture.url("Pictures"), fixture.url("Desktop")],
            threshold: 1_000_000_000, skipping: [], finding: .duplicates,
            report: { progress.append($0) }
        )

        let identical = result.duplicates.filter(\.match.isIdentical)
        let likely = result.duplicates.filter { !$0.match.isIdentical }
        #expect(identical.count == 1 && identical.first?.files.count == 2)
        #expect(likely.count == 1 && likely.first?.files.count == 2, "The PNG and the JPEG kept, not the extra copy")
        #expect(likely.first?.files.contains { $0.name == "Sunset.png" } == true)
        #expect(result.copyCandidates.isEmpty)
        #expect(result.extraCopies.count == 1 && result.likelyCopies.count == 1)
        let updates = progress.values
        let fractions = updates.compactMap(\.fraction)
        #expect(fractions.count == updates.count)
        #expect(fractions.first == 0 && fractions.last == 1)
        #expect(fractions == fractions.sorted())
        let comparing = try #require(updates.first { $0.detail.hasPrefix("Comparing photos…") }?.fraction)
        let matching = try #require(updates.first { $0.detail.hasPrefix("Checking matching photos…") }?.fraction)
        #expect(comparing > 0 && matching > comparing && matching < 1)
    }

    @Test func similarCopyProgressContinuesAcrossFileTypes() async throws {
        let fixture = try Fixture()
        let jpeg = try writePicture(fixture.url("Pictures/Sunset.jpg"), variant: 0, type: "public.jpeg")
        let png = try writePicture(fixture.url("Pictures/Sunset.png"), variant: 0, type: "public.png")
        let text = "Statement for March. Opening balance 1,240.00. Closing balance 980.50. Thank you."
        let pdf = try writePDF(fixture.url("Documents/Statement.pdf"), text: text, title: "March")
        let copy = try writePDF(fixture.url("Documents/Statement-2.pdf"), text: text, title: "March copy")

        let progress = ProgressLog()
        let sets = await LikelyCopies.find(in: [found(jpeg), found(png), found(pdf), found(copy)], identical: [],
                                           progress: { progress.append($0) })
        let updates = progress.values
        let fractions = updates.compactMap(\.fraction)
        #expect(sets.count == 2)
        #expect(fractions.count == updates.count && fractions.first == 0 && fractions.last == 1)
        #expect(fractions == fractions.sorted())
        let matchingPhotos = try #require(updates.last { $0.detail.hasPrefix("Checking matching photos…") }?.fraction)
        let comparingPDFs = try #require(updates.first { $0.detail.hasPrefix("Comparing PDFs…") }?.fraction)
        #expect(comparingPDFs > matchingPhotos)
    }

    @Test func emptyDuplicateScanStillCompletesItsProgress() async throws {
        let fixture = try Fixture()
        let progress = ProgressLog()
        let result = await LiveLargeFilesScanner().scanReportingProgress(
            roots: [fixture.url("Empty")], threshold: 1_000_000, skipping: [], finding: .duplicates,
            report: { progress.append($0) }
        )
        let updates = progress.values
        let fractions = updates.compactMap(\.fraction)
        #expect(result.duplicates.isEmpty)
        #expect(fractions.count == updates.count && fractions.first == 0 && fractions.last == 1)
        #expect(fractions == fractions.sorted())
    }

    @MainActor
    @Test func selectExtraCopiesLeavesLikelyCopiesUnticked() async throws {
        let fixture = try Fixture()
        let jpeg = try writePicture(fixture.url("Pictures/Sunset.jpg"), variant: 0, type: "public.jpeg")
        try FileManager.default.copyItem(at: jpeg, to: fixture.url("Pictures/Sunset copy.jpg"))
        try writePicture(fixture.url("Desktop/Sunset.png"), variant: 0, type: "public.png")
        let model = LargeFilesViewModel(home: fixture.home, kind: .duplicates)

        model.scan()
        for _ in 0..<1_000 where model.phase != .results { try await Task.sleep(for: .milliseconds(5)) }
        try #require(model.phase == .results)

        #expect(model.identicalSets.count == 1 && model.likelySets.count == 1)
        model.selectExtraCopies()
        #expect(model.selectedIDs == Set(model.result.extraCopies.map(\.id)))
        #expect(model.selection.likelyCopiesBytes == 0)
        #expect(model.reviewBytes == model.result.identicalExtraBytes + (model.likelySets.first?.extraBytes ?? 0))
    }

    // MARK: Files

    private func found(_ url: URL) -> FoundFile {
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value ?? 0
        return FoundFile(url: url, size: size, modified: Date(), identity: FileReviewIdentity.read(url))
    }

    /// A sky with a sun and a hill (`variant` 0), or a dark forest with a moon (1). `stripes`
    /// adds a building's columns; `shift` moves the whole scene that many pixels sideways, as a
    /// second handheld shot would; `scale` saves it smaller.
    @discardableResult
    private func writePicture(_ url: URL, variant: Int, type: String, taken: String? = nil, stripes: Bool = false,
                              shift: Int = 0, scale: Double = 1, quality: Double = 0.9) throws -> URL {
        let width = Int(900 * scale), height = Int(600 * scale)
        let space = CGColorSpaceCreateDeviceRGB()
        let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let colors = variant == 0
            ? [CGColor(red: 0.3, green: 0.2, blue: 0.5, alpha: 1), CGColor(red: 0.98, green: 0.6, blue: 0.3, alpha: 1)]
            : [CGColor(red: 0.02, green: 0.08, blue: 0.05, alpha: 1), CGColor(red: 0.2, green: 0.45, blue: 0.3, alpha: 1)]
        let gradient = try #require(CGGradient(colorsSpace: space, colors: colors as CFArray, locations: [0, 1]))
        context.scaleBy(x: scale, y: scale)
        context.translateBy(x: CGFloat(shift), y: 0)
        context.drawLinearGradient(gradient, start: CGPoint(x: 0, y: variant == 0 ? 600 : 0),
                                   end: CGPoint(x: 0, y: variant == 0 ? 0 : 600), options: [])
        if stripes {
            context.setFillColor(CGColor(red: 0.85, green: 0.85, blue: 0.8, alpha: 1))
            for column in stride(from: -120, to: 1_020, by: 120) {
                context.fill(CGRect(x: column, y: 0, width: 60, height: 380))
            }
        }
        context.setFillColor(CGColor(red: 1, green: 0.9, blue: 0.5, alpha: 1))
        context.fillEllipse(in: variant == 0 ? CGRect(x: 560, y: 200, width: 160, height: 160) : CGRect(x: 80, y: 420, width: 90, height: 90))
        let image = try #require(context.makeImage())
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, type as CFString, 1, nil))
        var properties: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: quality]
        if let taken { properties[kCGImagePropertyExifDictionary] = [kCGImagePropertyExifDateTimeOriginal: taken] }
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        try #require(CGImageDestinationFinalize(destination))
        return url
    }

    /// A wall with windows and three people in front of it. At `moment` 1 the people have moved
    /// 2–4% of the width and the camera 1%, as between two shots taken a second apart.
    private func writeScene(_ url: URL, moment: Int, type: String = "public.jpeg", scale: Double = 1) throws -> URL {
        let width = Int(1_200 * scale), height = Int(900 * scale)
        let space = CGColorSpaceCreateDeviceRGB()
        let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.scaleBy(x: scale, y: scale)
        context.translateBy(x: CGFloat(moment * 12), y: 0)
        let gradient = try #require(CGGradient(colorsSpace: space, colors: [CGColor(red: 0.72, green: 0.66, blue: 0.58, alpha: 1),
                                                                         CGColor(red: 0.55, green: 0.5, blue: 0.45, alpha: 1)] as CFArray,
                                               locations: [0, 1]))
        context.drawLinearGradient(gradient, start: CGPoint(x: -50, y: 900), end: CGPoint(x: -50, y: 0), options: [])
        context.setFillColor(CGColor(red: 0.42, green: 0.48, blue: 0.55, alpha: 1))
        for column in stride(from: 40, to: 1_200, by: 260) {
            context.fill(CGRect(x: column, y: 520, width: 150, height: 220))
        }
        let people: [(x: Double, shade: Double)] = [(220, 0.3), (560, 0.22), (880, 0.36)]
        for (index, person) in people.enumerated() {
            let x = person.x + (moment == 0 ? 0 : [26, -38, 48][index])
            context.setFillColor(CGColor(red: person.shade, green: person.shade * 0.8, blue: person.shade * 0.7, alpha: 1))
            context.fill(CGRect(x: x, y: 80, width: 110, height: 380))
            context.fillEllipse(in: CGRect(x: x + 15, y: 460, width: 80, height: 90))
        }
        let image = try #require(context.makeImage())
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, type as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        try #require(CGImageDestinationFinalize(destination))
        return url
    }

    private func writePDF(_ url: URL, text: String, title: String) throws -> URL {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        let context = try #require(CGContext(url as CFURL, mediaBox: &box, [kCGPDFContextTitle: title] as CFDictionary))
        context.beginPDFPage(nil)
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: 9)]))
        context.textPosition = CGPoint(x: 40, y: 700)
        CTLineDraw(line, context)
        context.endPDFPage()
        context.closePDF()
        return url
    }

    private func writeWord(_ url: URL, text: String, author: String, type: NSAttributedString.DocumentType) throws -> URL {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let document = NSAttributedString(string: text)
        let data = try document.data(from: NSRange(location: 0, length: document.length),
                                     documentAttributes: [.documentType: type, .author: author])
        try data.write(to: url)
        return url
    }

    /// 1.2 seconds of a moving gradient at 64 × 64, or its negative.
    private func writeVideo(_ url: URL, title: String, inverted: Bool) async throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let side = 64
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let item = AVMutableMetadataItem()
        item.identifier = .commonIdentifierTitle
        item.value = title as NSString
        writer.metadata = [item]
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: side, AVVideoHeightKey: side
        ])
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: side, kCVPixelBufferHeightKey as String: side
        ])
        writer.add(input)
        try #require(writer.startWriting())
        writer.startSession(atSourceTime: .zero)
        for frame in 0..<12 {
            while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(2)) }
            let pool = try #require(adaptor.pixelBufferPool)
            var made: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, pool, &made)
            let buffer = try #require(made)
            CVPixelBufferLockBaseAddress(buffer, [])
            let base = try #require(CVPixelBufferGetBaseAddress(buffer)).assumingMemoryBound(to: UInt8.self)
            let rowBytes = CVPixelBufferGetBytesPerRow(buffer)
            for y in 0..<side {
                for x in 0..<side {
                    let level = UInt8(min(255, x * 3 + y + frame * 4))
                    let value = inverted ? 255 - level : level
                    let pixel = base + y * rowBytes + x * 4
                    pixel[0] = value
                    pixel[1] = value / 2
                    pixel[2] = 255 - value
                    pixel[3] = 255
                }
            }
            CVPixelBufferUnlockBaseAddress(buffer, [])
            adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: 10))
        }
        input.markAsFinished()
        await writer.finishWriting()
        try #require(writer.status == .completed)
    }
}
