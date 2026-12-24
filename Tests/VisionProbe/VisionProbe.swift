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
/// not through the import's code. `scripts/test-vision.sh` turns the printed line into a
/// warning on the run.
public enum VisionProbe {
    /// The comment those tests are skipped with. It's fixed text: a test's traits are made when
    /// tests are listed, which must not ask Vision anything.
    public static let comment = "Vision's accurate recogniser isn't working on this Mac (D752)"

    public static var passed: Bool { failure == nil }

    /// Why the accurate recogniser failed, or nil when it answered.
    /// `NEXUS_VISION_PROBE_FAIL=1` makes it fail, to check what a run does then.
    public static let failure: String? = {
        let why: String?
        if ProcessInfo.processInfo.environment["NEXUS_VISION_PROBE_FAIL"] == "1" {
            why = "made to fail by NEXUS_VISION_PROBE_FAIL"
        } else {
            why = ask()
        }
        if let why { print("VISION-PROBE failed: \(why)") }
        return why
    }()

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
