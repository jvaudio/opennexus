import Foundation
import Hummingbird
import HummingbirdTesting
import HummingbirdWSClient
import NIOCore
import Testing

@testable import OpenNexusServer

/// The relay refuses a text nested deeper than 8 levels before a JSON reader sees it, and
/// goes on answering. What it reads itself is one level deep.
@Suite(.serialized) struct NestingTests {
    /// Opened and never closed, below, at and far above the depth Foundation's reader allows.
    static let unclosed = [512, 513, 514, 100_000].flatMap { n in
        ["[", #"{"a":"#].map { String(repeating: $0, count: n) }
    }

    /// `n` arrays, each in the one before, closed.
    static func arrays(_ n: Int) -> String {
        String(repeating: "[", count: n) + String(repeating: "]", count: n)
    }

    /// `text` as UTF-16 without a byte order mark, each byte taken for a character.
    static func wide(_ text: String) -> String {
        String(decoding: text.utf16.flatMap { [UInt8($0 & 0xFF), UInt8($0 >> 8)] }, as: UTF8.self)
    }

    // MARK: Frames

    @Test func aFrameNestedTooDeepIsNotRead() {
        for text in Self.unclosed { #expect(Frames.parse(text) == nil, "\(text.utf8.count) bytes") }
        // The frame is the first level, so eight arrays in it make nine.
        #expect(Frames.parse(#"{"t":"hello","cap":"c","x":\#(Self.arrays(8))}"#) == nil)
        let objects = String(repeating: #"{"a":"#, count: 8) + "1" + String(repeating: "}", count: 8)
        #expect(Frames.parse(#"{"t":"hello","cap":"c","x":\#(objects)}"#) == nil)
    }

    /// A later app may say more than this relay knows: up to the limit, that's read past.
    @Test func aFrameAtTheLimitIsRead() {
        #expect(Frames.parse(#"{"t":"hello","cap":"c","x":\#(Self.arrays(7))}"#)?.cap == "c")
        // Depth is what counts, not how many there are.
        let many = Array(repeating: Self.arrays(6), count: 500).joined(separator: ",")
        #expect(Frames.parse(#"{"t":"hello","x":[\#(many)],"cap":"c"}"#)?.cap == "c")
    }

    @Test func bracketsInStringsDoNotCount() {
        let open = String(repeating: "[{", count: 600)
        #expect(Frames.parse(#"{"t":"hello","cap":"\#(open)"}"#)?.cap == open)
        // An escaped quote doesn't end the string; an escaped backslash before a quote does.
        #expect(Frames.parse(#"{"t":"hello","cap":"\"\#(open)"}"#)?.cap == "\"" + open)
        #expect(Frames.parse(#"{"t":"hello","cap":"\\","x":\#(Self.arrays(7))}"#)?.cap == "\\")
        #expect(Frames.parse(#"{"t":"hello","cap":"\\","x":\#(Self.arrays(8))}"#) == nil)
    }

    /// Foundation's reader also takes UTF-16, where a quote's byte can be half of another
    /// character. Messages are UTF-8, which never holds a zero byte.
    @Test func onlyUTF8IsRead() {
        #expect(Frames.parse(Self.wide(#"{"t":"hello","cap":"c"}"#)) == nil)
        #expect(Frames.parse(Self.wide("[\"\u{2200}\"," + String(repeating: "[", count: 512))) == nil)
    }

    // MARK: HTTP

    @Test func aRoomRequestNestedTooDeepIsRefused() async throws {
        try await Server({ $0.writesPerMinute = 100 }).test { client in
            func create(_ body: String) async throws -> HTTPResponse.Status {
                try await client.execute(
                    uri: "/v1/rooms", method: .post, headers: [.authorization: "Bearer \(Server.token)"],
                    body: ByteBuffer(string: body)
                ).status
            }
            for text in Self.unclosed {
                let status = try await create(text)
                #expect(status == .badRequest)
            }
            let body = Caps().body.dropLast()
            let deep = try await create(body + #","x":\#(Self.arrays(8))}"#)
            #expect(deep == .badRequest)
            let fits = try await create(body + #","x":\#(Self.arrays(7))}"#)
            #expect(fits == .created)
        }
    }

    // MARK: Files

    /// A kept record that can't be one is passed over, as any other damaged one is.
    @Test func aStoredRecordNestedTooDeepIsPassedOver() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("nesting-\(UUID())")
        defer { try? FileManager.default.removeItem(at: dir) }
        var c = ServerConfig(uploadToken: Server.token)
        c.roomsDirectory = dir.appendingPathComponent("rooms").path
        let first = try RoomHub(config: c)
        let (a, b) = (Caps(), Caps())
        var ids: [String] = []
        for x in [a, b] {
            ids.append(
                try await first.create(
                    read: ShareAPI.digest(x.read), write: ShareAPI.digest(x.write), end: ShareAPI.digest(x.end)))
        }
        let deep = Data(String(repeating: "[", count: 513).utf8)
        try deep.write(to: dir.appendingPathComponent("rooms/\(ids[0])/room.json"))
        let again = try RoomHub(config: c)
        #expect(await again.stats(ids[0]) == nil)
        #expect(await again.stats(ids[1]) != nil)

        let shares = try DiskStorage(directory: dir.appendingPathComponent("shares").path)
        try deep.write(to: shares.file("share", "json"))
        await #expect(throws: (any Error).self) { try await shares.meta("share") }
    }

    // MARK: Over real sockets

    /// As with any message the relay can't read: before the welcome it says so and closes,
    /// after it the member stays. Others still get in.
    @Test func theRelayAnswersAfterARefusedFrame() async throws {
        let live = try await RoomSocketTests.Live()
        try await live.run { port in
            let url = "ws://localhost:\(port)/v1/rooms/\(live.id)"
            for text in Self.unclosed {
                try await WebSocketClient.connect(url: url, logger: RoomSocketTests.logger) { inbound, outbound, _ in
                    try await outbound.write(.text(text))
                    var it = inbound.messages(maxSize: 1 << 20).makeAsyncIterator()
                    guard case .text(let t)? = try await it.next() else { Issue.record("no reply"); return }
                    #expect(t.contains("\"bad-message\""))
                    #expect(try await it.next() == nil, "the socket closes")
                }
            }
            try await WebSocketClient.connect(url: url, logger: RoomSocketTests.logger) { inbound, outbound, _ in
                try await outbound.write(.text(frame(["t": "hello", "v": 2, "cap": live.caps.write, "since": 0])))
                var it = inbound.messages(maxSize: 1 << 20).makeAsyncIterator()
                guard case .text(let w)? = try await it.next() else { Issue.record("no welcome"); return }
                #expect(w.contains("\"welcome\""))
                for text in Self.unclosed {
                    try await outbound.write(.text(text))
                    guard case .text(let t)? = try await it.next() else { Issue.record("no reply"); return }
                    #expect(t.contains("\"bad-message\""))
                }
                try await outbound.write(.text(frame(["t": "ops", "id": 1, "data": sealedText()])))
                guard case .text(let ack)? = try await it.next() else { Issue.record("no ack"); return }
                #expect(ack.contains("\"ack\""))
                try await outbound.close(.normalClosure, reason: nil)
            }
        }
    }
}
