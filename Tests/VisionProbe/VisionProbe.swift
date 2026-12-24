import CoreGraphics
import CoreText
import Foundation
import Vision

/// Whether Vision's accurate text recogniser works on this Mac now (D752). On the CI Mac it
/// sometimes fails every request a process makes, and then works again later. The tests that
/// read a picture with it run only while this passes, so a red one means the import is wrong
/// and not that Vision is down.
///
/// One plain request on a picture drawn here, once per test process, straight to Vision and
/// not through the import's code. It can also stop partway through a process that began well,
/// so each of those tests asks `failed(in:)` about its reading, or reads through `perform`,
/// before it looks at the text. `scripts/test-vision.py` runs a test that failed that way again
/// in a process of its own, which asks this first (OPN-361). The iPad's hosted tests compile
/// this file too, and `scripts/test-ios.py` does the same.
///
/// `NEXUS_VISION_FAIL_FROM=n` makes the recogniser look broken from the nth time this file is
/// asked (the first is the probe), to check what a run does then. Each process counts for
/// itself; with `NEXUS_VISION_CALLS=<file>` they count on in that file, as when the recogniser
/// is down for good.
public enum VisionProbe {
    /// The comment those tests are skipped with. It's fixed text: a test's traits are made when
    /// tests are listed, which must not ask Vision anything.
    public static let comment = "Vision's accurate recogniser isn't working on this Mac (D752)"

    /// The comment of the check each of those tests makes on its reading. The scripts know the
    /// recogniser's own failure by these words.
    public static let broke = "Vision's accurate recogniser failed"

    public static var passed: Bool { failure == nil }

    /// Why the accurate recogniser failed the probe, or nil when it answered.
    public static let failure: String? = {
        let start = SuspendingClock.now
        let why = madeToFail() ?? ask()
        let took = String(format: "%.1f s", (SuspendingClock.now - start) / .seconds(1))
        print(why.map { "VISION-PROBE failed: \($0) after \(took)" } ?? "VISION-PROBE answered in \(took)")
        return why
    }()

    /// Why the accurate recogniser didn't do a reading, or nil when it did. `approximated` is
    /// the import report's lines, where the fallback to the fast recogniser shows (D733); then
    /// this also says whether a plain request still works in this process. Without a report,
    /// that request alone decides: once broken, the recogniser stays broken in its process.
    public static func failed(in approximated: [String]?) -> String? {
        if let why = madeToFail() { return why }
        guard let approximated else { return ask() }
        if approximated.isEmpty { return nil }
        let plain = ask().map { "a plain request fails too: \($0)" } ?? "a plain request still works here"
        return "\(approximated.joined(separator: "; ")) (\(plain))"
    }

    /// The recogniser's own error, in the words the scripts know.
    public struct Broke: Error, CustomStringConvertible {
        let why: String
        public var description: String { "\(VisionProbe.broke): \(why)" }
    }

    /// Reads `image` with Vision directly. The recogniser's own error comes out as `Broke`; any
    /// other is thrown as it is.
    public static func perform(_ request: VNRecognizeTextRequest, on image: CGImage) throws {
        if let why = madeToFail() { throw Broke(why: why) }
        do {
            try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
        } catch {
            let e = error as NSError
            guard e.domain.contains("CRImageReaderError") else { throw error }
            throw Broke(why: "\(e.domain) \(e.code)")
        }
    }

    private static func ask() -> String? {
        guard let picture = picture() else { return "the probe's picture couldn't be drawn" }
        let request = VNRecognizeTextRequest()
        request.revision = VNRecognizeTextRequestRevision3
        request.recognitionLevel = .accurate
        do {
            try VNImageRequestHandler(cgImage: picture, options: [:]).perform([request])
            return nil
        } catch {
            let e = error as NSError
            return "\(e.domain) \(e.code)"
        }
    }

    /// Counts one more time asked, when a failure is being made (`NEXUS_VISION_FAIL_FROM`).
    private static func madeToFail() -> String? {
        let environment = ProcessInfo.processInfo.environment
        guard let from = environment["NEXUS_VISION_FAIL_FROM"].flatMap({ Int($0) }) else { return nil }
        let call = calls.next(file: environment["NEXUS_VISION_CALLS"])
        return call >= from ? "made to fail by NEXUS_VISION_FAIL_FROM" : nil
    }

    private final class Calls: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0

        func next(file: String?) -> Int {
            lock.withLock {
                if let file { count = (try? String(contentsOfFile: file, encoding: .utf8)).flatMap { Int($0) } ?? 0 }
                count += 1
                if let file { try? String(count).write(toFile: file, atomically: true, encoding: .utf8) }
                return count
            }
        }
    }

    private static let calls = Calls()

    /// Two words in black on white.
    private static func picture() -> CGImage? {
        guard
            let ctx = CGContext(
                data: nil, width: 600, height: 160, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
            let font = CTFontCreateUIFontForLanguage(.system, 48, nil),
            let text = CFAttributedStringCreate(
                nil, "Launch plan" as CFString, [kCTFontAttributeName as String: font] as CFDictionary)
        else { return nil }
        ctx.setFillColor(CGColor(gray: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: 600, height: 160))
        ctx.textPosition = CGPoint(x: 40, y: 60)
        CTLineDraw(CTLineCreateWithAttributedString(text), ctx)
        return ctx.makeImage()
    }
}
