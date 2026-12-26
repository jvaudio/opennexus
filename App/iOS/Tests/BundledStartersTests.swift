import NexusCanvas
import Testing

extension HostedTests {
    /// The app carries its own tree's resources (OPN-494). CI's build once left another branch's
    /// bundle in the app, and the first sign was two unrelated tests failing. The suites run in
    /// their files' order, so this file's name keeps it ahead of CompactTests.
    @MainActor
    @Suite(.serialized) struct BundledStartersTests {
        @Test func theAppFindsItsBuiltInStarters() {
            let missing: Comment = """
                the app has no built-in starters: look in this run's log for \
                `Copy … OpenNexus_NexusCanvas.bundle` (OPN-494)
                """
            #expect(!StarterLibrary.templates.isEmpty, missing)
            #expect(StarterLibrary.starter("apiFlow") != nil, missing)
        }
    }
}
