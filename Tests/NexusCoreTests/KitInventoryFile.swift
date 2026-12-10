import Foundation

/// A list from the kit inventory, `Tests/kit-inventory.json` (OPN-330): what the built-in
/// diagram type kit holds, which `KitInventoryTests` (NexusCanvasTests) compares with the
/// packages and `scripts/update-kit-inventory.sh` writes. Empty when the file doesn't read,
/// so the pins that use it fail.
enum KitInventoryFile {
    static let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .appending(path: "kit-inventory.json")

    static func list(_ name: String) -> [String] {
        let json = (try? Data(contentsOf: url)).flatMap { try? JSONSerialization.jsonObject(with: $0) }
        return (json as? [String: Any])?[name] as? [String] ?? []
    }
}
