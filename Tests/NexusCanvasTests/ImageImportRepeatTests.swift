import Testing

/// Temporary (OPN-296): the real-Vision import test 50 times in a row. Removed before the
/// pull request.
@MainActor
@Suite(.serialized) struct ImageImportRepeatTests {
    @Test(arguments: 0..<50) func fileImportReadsEveryPageAgain(_ run: Int) async throws {
        try await ImageToMapTests().fileImportReadsEveryPageWithProgress()
    }
}
