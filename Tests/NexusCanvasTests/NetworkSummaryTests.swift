import Foundation
import NexusFormat
import Testing

@testable import NexusCanvas

/// OPN-293: Settings › Privacy & Data's network summary follows the network switch and says
/// which features are on. One case for each row of the switches' truth table: the network,
/// then share links, library sync and live co-editing under it.
@MainActor
struct NetworkSummaryTests {
    /// A row: the switches, and what the summary says about the network with nothing in the
    /// log and with two requests in it.
    struct Row {
        var network: Bool
        var sharing: Bool
        var sync: Bool
        var collab: Bool
        var quiet: String
        var logged: String

        init(_ network: Bool, _ sharing: Bool, _ sync: Bool, _ collab: Bool, _ quiet: String, _ logged: String) {
            self.network = network
            self.sharing = sharing
            self.sync = sync
            self.collab = collab
            self.quiet = quiet
            self.logged = logged
        }
    }

    static let entry = NetLogEntry(
        date: Date(), host: "s3.example.com", method: "GET", purpose: "Sync", status: 200, sent: 1, received: 1)

    static func prefs(_ row: Row) -> Preferences {
        let prefs = Preferences.isolated()
        prefs.set("network.enabled", row.network)
        prefs.set("network.sharing", row.sharing)
        prefs.set("network.sync", row.sync)
        prefs.set("network.collab", row.collab)
        return prefs
    }

    static let sync = "library sync"
    static let co = "live co-editing"
    static let both = ListFormatter.localizedString(byJoining: [sync, co])

    // MARK: The Mac

    static let macOff = "The network is off (Privacy & Data › Network), so the network service connects to nothing."
    static let macNone =
        "The network is on, but share links, library sync and live co-editing are off, so the network service connects to nothing."

    static func macRequests(_ logged: Bool) -> String {
        if logged { return "In the last 7 days it made 2 requests to s3.example.com." }
        return "It has made no requests in the last 7 days."
    }

    static func share(_ logged: Bool) -> String {
        "Share links are on: the separate network service uploads maps, sealed on this Mac, only to the destinations in Settings › Sharing. \(macRequests(logged))"
    }

    static func on(_ uses: String, _ logged: Bool) -> String {
        "The network is on for \(uses): the separate network service reaches only the servers and buckets you set up. \(macRequests(logged))"
    }

    static func shareAnd(_ uses: String, _ logged: Bool) -> String {
        "\(share(logged)) The same service also connects for \(uses), only to the servers and buckets you set up."
    }

    /// The Mac's rows, by network, share links, sync and co-editing. Before OPN-293, every row
    /// with the network on and share links off said `macOff`, and the rows with share links
    /// on didn't name sync or co-editing.
    static var macRows: [Row] {
        [
            // The network off: nothing connects, whatever is on under it.
            Row(false, false, false, false, macOff, macOff),
            Row(false, false, false, true, macOff, macOff),
            Row(false, false, true, false, macOff, macOff),
            Row(false, false, true, true, macOff, macOff),
            Row(false, true, false, false, macOff, macOff),
            Row(false, true, false, true, macOff, macOff),
            Row(false, true, true, false, macOff, macOff),
            Row(false, true, true, true, macOff, macOff),
            // The network on, share links off.
            Row(true, false, false, false, macNone, macNone),
            Row(true, false, false, true, on(co, false), on(co, true)),
            Row(true, false, true, false, on(sync, false), on(sync, true)),
            Row(true, false, true, true, on(both, false), on(both, true)),
            // The network on, share links on.
            Row(true, true, false, false, share(false), share(true)),
            Row(true, true, false, true, shareAnd(co, false), shareAnd(co, true)),
            Row(true, true, true, false, shareAnd(sync, false), shareAnd(sync, true)),
            Row(true, true, true, true, shareAnd(both, false), shareAnd(both, true)),
        ]
    }

    /// The whole summary, so the sentences around the network's stay exactly as they were.
    @Test(arguments: 0..<16) func theMacSummaryFollowsTheNetworkSwitch(_ i: Int) {
        let row = Self.macRows[i]
        let prefs = Self.prefs(row)
        let intro =
            "Documents, AI prompts and AI results never leave this Mac unsealed. OpenNexus itself has no network permission, so macOS blocks any connection it might try."
        let updates =
            "Update checks are off (Settings › General › Updates); the update service connects only when you choose Check for Updates…"
        #expect(NetworkActivity.summary(prefs, log: [], on: .mac) == "\(intro) \(row.quiet) \(updates)", "row \(i)")
        let logged = NetworkActivity.summary(prefs, log: [Self.entry, Self.entry], on: .mac)
        #expect(logged == "\(intro) \(row.logged) \(updates)", "row \(i)")
    }

    // MARK: The iPad (it never had the fault)

    static let appOff = "The network is off (Privacy & Data › Network), so OpenNexus connects to nothing."
    static let appNone =
        "The network is on, but share links, library sync and live co-editing are off, so OpenNexus connects to nothing."

    static func appOn(_ uses: [String], _ logged: Bool) -> String {
        let list = ListFormatter.localizedString(byJoining: uses)
        let start = "The network is on for \(list), which reach only the servers and buckets you set up."
        if logged { return "\(start) In the last 7 days OpenNexus made 2 requests to s3.example.com." }
        return "\(start) OpenNexus has made no requests in the last 7 days."
    }

    /// The iPad's rows, in the Mac's order.
    static var appRows: [Row] {
        var rows: [Row] = []
        for i in 0..<16 {
            let (network, sharing, sync, collab) = (i & 8 != 0, i & 4 != 0, i & 2 != 0, i & 1 != 0)
            let uses = [sharing ? "share links" : nil, sync ? Self.sync : nil, collab ? co : nil].compactMap { $0 }
            if !network {
                rows.append(Row(network, sharing, sync, collab, appOff, appOff))
            } else if uses.isEmpty {
                rows.append(Row(network, sharing, sync, collab, appNone, appNone))
            } else {
                rows.append(Row(network, sharing, sync, collab, appOn(uses, false), appOn(uses, true)))
            }
        }
        return rows
    }

    @Test(arguments: 0..<16) func theIPadSummaryFollowsTheNetworkSwitch(_ i: Int) {
        let row = Self.appRows[i]
        let prefs = Self.prefs(row)
        let quiet = NetworkActivity.summary(prefs, log: [], on: .iPad)
        #expect(quiet.hasPrefix("Documents, AI prompts and AI results never leave this iPad unsealed."))
        #expect(quiet.hasSuffix(" " + row.quiet), "row \(i): \(quiet)")
        let logged = NetworkActivity.summary(prefs, log: [Self.entry, Self.entry], on: .iPad)
        #expect(logged.hasSuffix(" " + row.logged), "row \(i): \(logged)")
    }
}
