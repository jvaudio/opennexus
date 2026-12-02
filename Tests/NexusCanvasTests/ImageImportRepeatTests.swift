import Foundation
import Testing

/// Temporary (OPN-296): both import tests 50 times in a row, with the process's memory after
/// each Vision run. Removed before the pull request.
@MainActor
@Suite(.serialized) struct ImageImportRepeatTests {
    @Test(arguments: 0..<50) func withPagesGiven(_ run: Int) async throws {
        try await ImageToMapTests().fileImportReadsEveryPageWithProgress()
    }

    @Test(arguments: 0..<50) func withVision(_ run: Int) async throws {
        try await ImageToMapTests().fileImportReadsAPDFWithVision()
        print("OPN-296 Vision run \(run): footprint \(Self.footprint()) MB")
    }

    static func footprint() -> Int {
        var info = rusage_info_v4()
        let r = withUnsafeMutablePointer(to: &info) { p in
            p.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0) }
        }
        return r == 0 ? Int(info.ri_phys_footprint >> 20) : -1
    }
}
