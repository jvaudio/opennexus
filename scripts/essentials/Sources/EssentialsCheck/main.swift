// Runs what only a FoundationEssentials build compiles (OPN-151): the stand-ins in
// FoundationShims.swift, which the Mac's tests can't reach, and the paths that differ
// without a resource bundle. A debug build, so assertions are on. `scripts/build-essentials.sh`
// runs it after the build; it stops with an error naming each failure, if any.
import FoundationEssentials
import NexusCore

var failures: [String] = []

@MainActor func check(_ ok: Bool, _ what: String) {
    if !ok { failures.append(what) }
}

/// The match ranges `pattern` finds in `s`, as "location+length".
func found(_ pattern: String, in s: String) -> [String] {
    guard let r = try? NSRegularExpression(pattern: pattern) else { return ["no pattern"] }
    return r.matches(in: s, range: NSRange(location: 0, length: s.utf16.count)).map {
        "\($0.range.location)+\($0.range.length)"
    }
}

// No resource bundle: no built-in types, said once in builtInErrors, and no assertion stop.
check(DiagramKit.builtIns.isEmpty, "built-in types without a bundle: \(DiagramKit.builtIns.count)")
check(DiagramKit.builtInErrors.count == 1, "built-in errors without a bundle: \(DiagramKit.builtInErrors)")
check(DiagramDescriptor.all.isEmpty, "descriptors without a bundle: \(DiagramDescriptor.all.count)")

// Anchors as ICU has them (the Mac's PortableTests hold Portable.Pattern to ICU itself).
check(found("\\r$", in: "x\r\n").isEmpty, "\\r$ on x CR LF: \(found("\\r$", in: "x\r\n"))")
check(found("(?m)^x$", in: "x\ny") == ["0+1"], "(?m)^x$ on x LF y: \(found("(?m)^x$", in: "x\ny"))")
check(found("$", in: "x\u{0C}") == ["1+0", "2+0"], "$ before a final form feed: \(found("$", in: "x\u{0C}"))")
let replaced = try? NSRegularExpression(pattern: "\\r$").stringByReplacingMatches(
    in: "x\r\n", range: NSRange(location: 0, length: 3), withTemplate: "")
check(replaced == "x\r\n", "replacing \\r$ in x CR LF: \(String(describing: replaced))")

// A package's size limits through the path walk: FoundationEssentials alone gives a file's
// size as a UInt, not the NSNumber full Foundation gives.
/// The problems `DiagramKit.load(folder:)` throws for a package of files of these sizes.
func loadProblems(_ sizes: [Int]) -> [String] {
    let fm = FileManager.default
    let folder = fm.temporaryDirectory.appendingPathComponent("essentials-check-\(UUID().uuidString)")
    defer { try? fm.removeItem(at: folder) }
    do {
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        for (i, size) in sizes.enumerated() {
            try Data(count: size).write(to: folder.appendingPathComponent("f\(i).bin"))
        }
        _ = try DiagramKit.load(folder: folder)
        return []
    } catch let e as DiagramKitError {
        return e.problems
    } catch {
        return ["\(error)"]
    }
}
let tooBig = loadProblems([DiagramKit.maxFileBytes + 1])
check(
    tooBig.first?.contains("a file may be \(DiagramKit.maxFileBytes) at most") == true,
    "a file over the limit: \(tooBig)")
let tooMuch = loadProblems(
    Array(repeating: DiagramKit.maxFileBytes, count: DiagramKit.maxTotalBytes / DiagramKit.maxFileBytes + 1))
check(
    tooMuch.first?.contains("more than \(DiagramKit.maxTotalBytes) bytes") == true, "files over the total: \(tooMuch)")

if failures.isEmpty {
    print("essentials-check: passed")
} else {
    // In the stop's own message: standard output is buffered in a pipe, and fatalError doesn't
    // flush it.
    fatalError("essentials-check: \(failures.count) failed:\n" + failures.joined(separator: "\n"))
}
