import Foundation
import NexusAI
import NexusFormat
import Testing

@testable import NexusCanvas

/// OPN-293: Settings › Privacy & Data's network summary follows the network switch and says
/// which features are on. One case for each combination of the switches the summary reads:
/// the network, then share links, library sync, live co-editing and AI providers under it,
/// and a local AI server (Ollama) on the Mac. Each case checks the whole text, with nothing
/// in the log and with two requests in it. `ProviderSettingsTests.theNetworkSummaryAgreesWithTheGates`
/// checks the same combinations against the features' own gates and what Test Connection
/// sends, by the sentences each contains; this pins down every word.
@MainActor
struct NetworkSummaryTests {
    /// A row of the table: bit 0 the network, 1 share links, 2 sync, 3 co-editing, 4 AI
    /// providers, 5 a local server (the bits `theNetworkSummaryAgreesWithTheGates` uses).
    struct Row: CustomStringConvertible {
        var network, sharing, sync, collab, ai, local: Bool

        init(_ bits: Int) {
            network = bits & 1 != 0
            sharing = bits & 2 != 0
            sync = bits & 4 != 0
            collab = bits & 8 != 0
            ai = bits & 16 != 0
            local = bits & 32 != 0
        }

        var description: String {
            let on = [
                network ? "network" : nil, sharing ? "share links" : nil, sync ? "sync" : nil,
                collab ? "co-editing" : nil, ai ? "AI" : nil, local ? "local server" : nil,
            ]
            return "on: " + on.compactMap { $0 }.joined(separator: ", ")
        }
    }

    static let entry = NetLogEntry(
        date: Date(), host: "s3.example.com", method: "GET", purpose: "Sync", status: 200, sent: 1, received: 1)

    /// The row's switches, with Ollama turned on in Settings › AI for a local server.
    static func prefs(_ row: Row) -> Preferences {
        let prefs = Preferences.isolated()
        prefs.set("network.enabled", row.network)
        prefs.set("network.sharing", row.sharing)
        prefs.set("network.sync", row.sync)
        prefs.set("network.collab", row.collab)
        prefs.set("network.ai", row.ai)
        let on = PlatformNetwork.aiNetworkOn(prefs.defaults)
        let providers = ProviderSettings(
            prefs: prefs, keys: ProviderKeys(store: MemorySecrets()), device: .mac,
            network: { ProviderNetwork(gating: RecordedTransport([]), remoteAllowed: on) })
        providers.setEnabled(row.local, for: "ollama")
        return prefs
    }

    static func list(_ uses: [String?]) -> String {
        ListFormatter.localizedString(byJoining: uses.compactMap { $0 })
    }

    // MARK: The Mac

    static let macIntro =
        "Documents, AI prompts and AI results never leave this Mac unsealed. OpenNexus itself has no network permission, so macOS blocks any connection it might try."
    static let macOff = "The network is off (Privacy & Data › Network), so the network service connects to nothing."
    static let macOffLocal = "The network is off (Privacy & Data › Network), so OpenNexus sends nothing off this Mac."
    static let macNone =
        "The network is on, but share links, library sync, live co-editing and AI providers are off, so the network service connects to nothing."
    static let macNoneLocal =
        "The network is on, but share links, library sync, live co-editing and AI providers are off, so OpenNexus sends nothing off this Mac."
    static let macLocal =
        "Local AI servers are on: the network service connects to a server on this Mac (Ollama or LM Studio), even with the network off. OpenNexus can’t see whether that server forwards requests."
    static let macShare =
        "Share links are on: the separate network service uploads maps, sealed on this Mac, only to the destinations in Settings › Sharing."
    static let macAI =
        "AI providers are on: the network service sends AI requests only to the providers you turn on in Settings › AI, each to its own address."
    static let macUpdates =
        "Update checks are off (Settings › General › Updates); the update service connects only when you choose Check for Updates…"

    static func macOn(_ uses: String) -> String {
        "The network is on for \(uses): the network service connects only to the buckets and servers you set up."
    }

    /// What the Mac says for a row, sentence by sentence.
    static func mac(_ row: Row, logged: Bool) -> String {
        let n = row.network
        let any = n && (row.sharing || row.sync || row.collab || row.ai)
        var s = [macIntro]
        if !n { s.append(row.local ? macOffLocal : macOff) }
        if n && !any { s.append(row.local ? macNoneLocal : macNone) }
        if row.local { s.append(macLocal) }
        if n && row.sharing {
            if logged {
                s.append("\(macShare) In the last 7 days it made 2 requests to s3.example.com.")
            } else {
                s.append("\(macShare) It has made no requests in the last 7 days.")
            }
        }
        if n && (row.sync || row.collab) {
            s.append(macOn(list([row.sync ? "library sync" : nil, row.collab ? "live co-editing" : nil])))
        }
        if n && row.ai { s.append(macAI) }
        s.append(macUpdates)
        return s.joined(separator: " ")
    }

    @Test(arguments: 0..<64) func theMacSummarySaysWhatIsOn(_ bits: Int) {
        let row = Row(bits)
        let prefs = Self.prefs(row)
        #expect(ProviderSettings.localServersOn(prefs, device: .mac) == row.local, "\(row)")
        #expect(NetworkActivity.summary(prefs, log: [], on: .mac) == Self.mac(row, logged: false), "\(row)")
        let logged = NetworkActivity.summary(prefs, log: [Self.entry, Self.entry], on: .mac)
        #expect(logged == Self.mac(row, logged: true), "\(row)")
    }

    // MARK: The iPad (it lists no local servers, so that bit changes nothing)

    static let padIntro =
        "Documents, AI prompts and AI results never leave this iPad unsealed. OpenNexus connects only for what you turn on under Network, and logs every request it makes."
    static let padOff = "The network is off (Privacy & Data › Network), so OpenNexus connects to nothing."
    static let padNone =
        "The network is on, but share links, library sync, live co-editing and AI providers are off, so OpenNexus connects to nothing."

    static func pad(_ row: Row, logged: Bool) -> String {
        let uses = list([
            row.sharing ? "share links" : nil, row.sync ? "library sync" : nil, row.collab ? "live co-editing" : nil,
            row.ai ? "AI providers" : nil,
        ])
        guard row.network else { return "\(padIntro) \(padOff)" }
        guard !uses.isEmpty else { return "\(padIntro) \(padNone)" }
        let on = "\(padIntro) The network is on for \(uses), which reach only the servers and buckets you set up."
        if logged { return "\(on) In the last 7 days OpenNexus made 2 requests to s3.example.com." }
        return "\(on) OpenNexus has made no requests in the last 7 days."
    }

    @Test(arguments: 0..<64) func theIPadSummarySaysWhatIsOn(_ bits: Int) {
        let row = Row(bits)
        let prefs = Self.prefs(row)
        #expect(!ProviderSettings.localServersOn(prefs, device: .iPad), "\(row)")
        #expect(NetworkActivity.summary(prefs, log: [], on: .iPad) == Self.pad(row, logged: false), "\(row)")
        let logged = NetworkActivity.summary(prefs, log: [Self.entry, Self.entry], on: .iPad)
        #expect(logged == Self.pad(row, logged: true), "\(row)")
    }
}
