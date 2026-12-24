import Foundation
import NexusFormat
import Testing

@testable import NexusCanvas
@testable import NexusCore
@testable import NexusReplica

extension CollabMac {
    /// The session's files as a build from before OPN-365 leaves them: with nothing recorded in
    /// the Keychain about which is the latest.
    func forgetFileVersions(_ id: String) { share.secrets.deleteSecret("collab-files:\(id)") }
}

/// OPN-365: a live session's sealed files are opened only as what they were sealed as (this
/// document, this file) and only if they're the latest. The attacker can write to the disk, and
/// has neither the password nor the Keychain.
extension CollabFileTests {
    /// Ana quit during a save, so all three files are there. `base` and `base-next` change
    /// places.
    @Test func swappedSessionFilesArentOpened() async throws {
        let (a, _, key, _) = try await sealedSession()
        let id = a.documentID
        a.rename(try topic(a, "Risks"), "Risks (later)")
        SessionFile.willSave(a.store, inPlace: true)
        SessionFile.closed(documentID: id, center: a.center)
        let (base, next) = (try a.sessionFile("base"), try a.sessionFile("base-next"))
        try next.write(to: a.center.file(id, "base"), options: .atomic)
        try base.write(to: a.center.file(id, "base-next"), options: .atomic)
        a.prefs.set("network.collab", false)
        #expect(try a.open(key: key) == nil)
        #expect(setAside(a, id, "base") == next)
        #expect(setAside(a, id, "base-next") == base)
    }

    /// An earlier `replica`, put back as it was, or as the forms that carry no version.
    enum Earlier: CaseIterable { case asItWas, unbound, plain }

    @Test(arguments: Earlier.allCases) func anEarlierReplicaIsntOpened(_ form: Earlier) async throws {
        let (a, _, key, _) = try await sealedSession()
        let id = a.documentID
        let risks = try topic(a, "Risks")
        let s = try #require(a.session)
        s.saveNow()
        var earlier = try a.sessionFile("replica")
        if form != .asItWas { earlier = try PackageCrypto.open(earlier, with: key) }
        if form == .unbound { earlier = try PackageCrypto.seal(earlier, with: key) }
        a.rename(risks, "Risks (later)")
        await whenSaved(s) { $0.outbox.isEmpty }
        try a.save()
        SessionFile.closed(documentID: id, center: a.center)
        try earlier.write(to: a.center.file(id, "replica"), options: .atomic)
        let again = try #require(try a.open(key: key))
        #expect(again.pending != nil, "a lost replica: waiting for the session's state")
        #expect(setAside(a, id, "replica") != nil)
        #expect(try leaks(a).isEmpty)
        await whenReplica(again) { again.status == .live && again.pending == nil }
        #expect(a.text(risks) == "Risks (later)")
    }

    /// Files sealed before they were bound still open, once: they're bound then.
    @Test func sessionFilesSealedBeforeBindingStillOpen() async throws {
        let (a, _, key, pricing) = try await sealedSession()
        let id = a.documentID
        await whenSaved(try #require(a.session)) { $0.outbox.isEmpty }
        SessionFile.closed(documentID: id, center: a.center)
        for ext in ["replica", "base"] {
            let content = try PackageCrypto.open(try a.sessionFile(ext), with: key)
            try PackageCrypto.seal(content, with: key).write(to: a.center.file(id, ext), options: .atomic)
        }
        a.forgetFileVersions(id)
        let s = try #require(try a.open(key: key))
        #expect(s.pending == nil && s.reopened == nil && a.text(pricing) == Self.secretText)
        #expect(setAside(a, id, "replica") == nil && setAside(a, id, "base") == nil)
        #expect(try leaks(a).isEmpty)
    }

    /// The iPad's last save is confirmed after its window closed, and with it the key: what was
    /// sealed as `base-next` is the base from then on, and opens as that.
    @Test func aConfirmedLastSaveOpensAsTheBase() async throws {
        let (a, _, key, _) = try await sealedSession()
        let id = a.documentID
        await whenSaved(try #require(a.session)) { $0.outbox.isEmpty }
        a.rename(try topic(a, "Risks"), "Risks (last)")
        await whenSaved(try #require(a.session)) { $0.outbox.isEmpty }
        SessionFile.willSave(a.store, inPlace: true)
        try a.write(a.store.model, key: key)
        let next = try a.sessionFile("base-next")
        SessionFile.closed(documentID: id, confirmedWrite: true, center: a.center)
        #expect(try a.sessionFile("base") == next)
        let s = try #require(try a.open(key: key))
        #expect(s.pending == nil && s.reopened == nil)
        #expect(setAside(a, id, "base") == nil)
    }
}
