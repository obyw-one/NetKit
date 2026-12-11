import CoreKitTestSupport
import Foundation
import Testing

/// The manifest says 6.2, every target opts into approachable concurrency, and no deployment floor moved.
@Suite("T-62-04: tools-version 6.2 and approachable concurrency, with every deployment floor unmoved")
struct PackageManifestRatchetTests {

    private static func manifest() throws -> String {
        let url = TestPackagePaths.packageRoot().appending(path: "Package.swift", directoryHint: .notDirectory)
        return try String(contentsOf: url, encoding: .utf8)
    }

    /// Read from the manifest text so a target added without the settings is caught.
    private static func declaredTargets(in manifest: String) -> [String] {
        let pattern = #"(?m)^\s*\.(?:target|testTarget)\(\s*$\s*name:\s*"(\w+)""#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        return regex.matches(in: manifest, range: NSRange(manifest.startIndex..., in: manifest)).compactMap {
            Range($0.range(at: 1), in: manifest).map { String(manifest[$0]) }
        }
    }

    @Test("the tools version is 6.2, on the first line where SwiftPM reads it")
    func toolsVersionIs62() throws {
        let first = try Self.manifest().split(separator: "\n", omittingEmptySubsequences: false)[0]
        #expect(first.trimmingCharacters(in: .whitespaces) == "// swift-tools-version: 6.2")
    }

    @Test("Swift 6 language mode is declared rather than inferred")
    func languageModeIsDeclared() throws {
        #expect(try Self.manifest().contains(".swiftLanguageMode(.v6)"))
    }

    @Test("both approachable-concurrency features are enabled")
    func approachableConcurrencyIsOn() throws {
        let manifest = try Self.manifest()
        #expect(manifest.contains(#".enableUpcomingFeature("NonisolatedNonsendingByDefault")"#))
        #expect(manifest.contains(#".enableUpcomingFeature("InferIsolatedConformances")"#))
    }

    @Test("every declared target carries the settings")
    func everyTargetCarriesTheSettings() throws {
        let manifest = try Self.manifest()
        let targets = Self.declaredTargets(in: manifest)
        #expect(targets.count == 3, "the manifest declares \(targets.count) targets: \(targets)")
        #expect(
            manifest.components(separatedBy: "swiftSettings: approachableConcurrency").count - 1 == targets.count,
            "\(targets.count) targets but a different number of settings attachments: \(targets)")
    }

    @Test(
        "no deployment floor moved with the tools version",
        arguments: [".iOS(.v17)", ".macOS(.v14)", ".tvOS(.v18)", ".visionOS(.v1)"])
    func deploymentFloorsAreUnmoved(floor: String) throws {
        #expect(try Self.manifest().contains(floor), "\(floor) is gone from platforms")
    }

    @Test("exactly four platforms are declared")
    func platformCountIsUnchanged() throws {
        let manifest = try Self.manifest()
        guard let start = manifest.range(of: "platforms: ["), let end = manifest.range(of: "],\n    products:") else {
            Issue.record("the platforms block is not where the manifest says it is")
            return
        }
        let block = manifest[start.upperBound..<end.lowerBound]
        let declared = [".iOS(", ".macOS(", ".tvOS(", ".visionOS(", ".watchOS(", ".driverKit(", ".custom("]
            .filter { block.contains($0) }
        #expect(declared.count == 4, "platforms declared: \(declared)")
    }
}
