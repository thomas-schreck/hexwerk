import Foundation
import Testing

/// What the build downloads is pinned: a moved tag or a new release of a
/// build tool must not change it silently.
@Suite struct SupplyChainTests {
    static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent()

    static func text(_ path: String) throws -> String {
        try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
    }

    @Test func yaraXCommitIsRecorded() throws {
        let heading = try #require(
            try Self.text("THIRD_PARTY_NOTICES.md").split(separator: "\n").first { $0.hasPrefix("## YARA-X ") })
        let version = heading.dropFirst("## YARA-X ".count)
        let entries = try Self.text("security/yara-x-commit").split(separator: "\n").filter { !$0.hasPrefix("#") }
        #expect(entries.count == 1)
        let fields = try #require(entries.first).split(separator: " ")
        #expect(fields.first == version)
        #expect(fields.count == 2 && fields.last?.count == 40)
        #expect(try Self.text("scripts/yara-x-checkout.sh").contains("security/yara-x-commit"))
    }

    @Test func cargoToolsHaveFixedVersions() throws {
        for path in ["scripts/build-yara-x.sh", ".github/workflows/audit.yml"] {
            let installs = try Self.text(path).split(separator: "\n").filter { $0.contains("cargo install ") }
            #expect(!installs.isEmpty, "\(path)")
            for line in installs { #expect(line.contains("--version ") && line.contains("--locked"), "\(path): \(line)") }
        }
    }
}
