import CoreGraphics
import CoreML
import Darwin
import Foundation
import Testing
import Vision

@testable import NexusInterchange

/// Temporary (OPN-296): the real-Vision import test many times in a row, with the process's
/// memory after each run and, once Vision fails, what it says and what still works.
/// Removed before the pull request.
@MainActor
@Suite(.serialized) struct ImageImportRepeatTests {
    @Test(arguments: 0..<100) func fileImportReadsEveryPageAgain(_ run: Int) async throws {
        try await ImageToMapTests().fileImportReadsEveryPageWithProgress()
        let page = try #require(Self.page(try ImageToMapTests.deck()))
        let now = Self.read(page, "accurate") { _ in }
        print("OPN-296 run \(run): footprint \(Self.footprint()) MB; \(now)")
        guard !now.contains(": ok") else { return }
        print("OPN-296 probe after run \(run):\n" + Self.probe(page))
        try await Task.sleep(for: .seconds(5))
        print("OPN-296 five seconds later: " + Self.read(page, "accurate") { _ in })
    }

    static func page(_ pdf: Data) -> CGImage? {
        guard let doc = CGPDFDocument(CGDataProvider(data: pdf as CFData)!), let page = doc.page(at: 1),
            let ctx = CGContext(
                data: nil, width: 1000, height: 600, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        ctx.setFillColor(CGColor(gray: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: 1000, height: 600))
        ctx.scaleBy(x: 2, y: 2)
        ctx.drawPDFPage(page)
        return ctx.makeImage()
    }

    static func read(_ image: CGImage, _ label: String, _ configure: (VNRecognizeTextRequest) -> Void) -> String {
        let request = ImageText.textRequest()
        configure(request)
        do {
            try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
            return "\(label): ok \((request.results ?? []).compactMap { $0.topCandidates(1).first?.string })"
        } catch {
            let e = error as NSError
            return "\(label): \(e.domain) \(e.code) \(e.userInfo)"
        }
    }

    static func probe(_ image: CGImage) -> String {
        var lines: [String] = []
        lines.append(read(image, "fast") { $0.recognitionLevel = .fast })
        lines.append(
            read(image, "accurate, no language correction") {
                $0.usesLanguageCorrection = false
                $0.automaticallyDetectsLanguage = false
            })
        lines.append(read(image, "revision 2") { $0.revision = VNRecognizeTextRequestRevision2 })
        for device in ["cpu", "gpu", "ane"] {
            lines.append(
                read(image, "accurate on the \(device)") { r in
                    let all = (try? r.supportedComputeStageDevices)?[.main] ?? []
                    let pick = all.first { d in
                        switch d {
                        case .cpu: device == "cpu"
                        case .gpu: device == "gpu"
                        case .neuralEngine: device == "ane"
                        @unknown default: false
                        }
                    }
                    if let pick { r.setComputeDevice(pick, for: .main) }
                })
        }
        return lines.joined(separator: "\n")
    }

    static func footprint() -> Int {
        var info = rusage_info_v4()
        let r = withUnsafeMutablePointer(to: &info) { p in
            p.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0) }
        }
        return r == 0 ? Int(info.ri_phys_footprint >> 20) : -1
    }
}
