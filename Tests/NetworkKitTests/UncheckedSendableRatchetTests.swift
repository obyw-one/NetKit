//
//  UncheckedSendableRatchetTests.swift
//  NetKitTests
//
//  The opt-out-of-the-Sendable-check attribute is SHRINK-ONLY in this
//  repo, and whatever is left is a NAMED ALLOWANCE carrying one of the three
//  admitted reasons — never a bare count.
//
//  NetKit went from 6 declarations to 3. The 3 that remain are all the same
//  reason: a Foundation delegate protocol that requires `NSObject` inheritance,
//  and `NSObject` is not `Sendable`. No lock retires that, which is exactly why
//  the ratchet admits it instead of demanding a zero the tree would violate by
//  design.
//
//  TWO LESSONS FROM W1 ARE ENCODED HERE, not left to a reviewer's memory:
//
//  1. A SOURCE-TEXT RATCHET MUST BE CHECKED AGAINST ITS OWN SOURCE, by every
//     rule it has (CoreKit#45 run 62B1DCCE, 4/5). W1's scanner matched ITSELF:
//     the needle was assembled from pieces to avoid precisely that, and then a
//     string literal one line below held a declaration-shaped fragment, which
//     the second rule read as a real declaration. So: the needle is assembled
//     (never written whole anywhere in this file), every sample line is BUILT at
//     runtime rather than written as a declaration-shaped literal, and
//     `T-US-06` runs both rules over this very file and requires zero hits.
//
//  2. THE PATH PRIMITIVE IS CONSUMED, NOT REINVENTED (BR-LS-10). W1's first
//     version hand-rolled a `#filePath` parent-stripping loop and tripped
//     CoreKit's own depth-walk ratchet. The primitive is
//     `TestPackagePaths.packageRoot(fromTestFile:)` from `CoreKitTestSupport`,
//     which `NetKitPortabilityRatchetTests` in this same target already uses.
//

import CoreKitTestSupport
import Foundation
import Testing

@Suite("NetKit @unchecked-Sendable shrink-only ratchet")
struct UncheckedSendableRatchetTests {

    // MARK: - The contract

    /// Real conformances in `Sources` + `Tests`, measured by the spec's §0.1
    /// unit. Committed in the same change that achieved it.
    ///
    /// This number may go DOWN in a later wave and may never go up
    /// ([[ratchet-baselines-are-contracts-never-raise-one-to-fit-your-change]]).
    /// Raising it to admit a new declaration is the one edit this file forbids:
    /// add a conversion, or — if the shape is genuinely irreducible — an
    /// ``Allowance`` whose reason is one of ``AdmittedReason``'s three cases.
    static let baseline = 3

    /// The three reasons spec 610d808a BR-LS-06 admits, and no others.
    ///
    /// Typed rather than free-text on purpose: "anything else is a conversion,
    /// not an allowance", so a new justification must be argued into the SPEC
    /// before it can be expressed here.
    enum AdmittedReason: String {
        case openClass =
            "an `open class` — a subclass may add unsynchronised mutable state, so the superclass cannot promise the check"
        case foundationNSObject =
            "a Foundation protocol that requires `NSObject` inheritance, and `NSObject` is not Sendable"
        case nonSendableAppleStorage =
            "a non-`Sendable` Apple object stored for this object's lifetime"
    }

    /// Every irreducible conformance in the repo, by path, with its reason and
    /// how many declarations in that file it covers.
    ///
    /// A `CaseIterable` enum keyed by path rather than N loose constants, so the
    /// list has one shape, one iteration order, and a total that `T-US-01` and
    /// `T-US-02` can reconcile against the measurement
    /// ([[a-family-of-owned-files-is-one-typed-caseiterable-enum-with-placement-and-url-never-n-static-accessors]]).
    enum Allowance: String, CaseIterable {
        /// `NetServiceBrowserDelegate`, plus a stored `NetServiceBrowser`.
        case systemBonjourBrowser = "Sources/NetKitApple/Bonjour/SystemBonjourBrowser.swift"
        /// `ResolveHandler`: `NetServiceDelegate`.
        case resolveHandler = "Sources/NetKitApple/Bonjour/SystemBonjourResolver.swift"
        /// `PublishDelegate`: `NetServiceDelegate`.
        case publishDelegate = "Sources/NetKitApple/Bonjour/MDNSAdvertiser.swift"

        /// Repo-relative path of the file the allowance covers.
        var path: String { rawValue }

        /// How many declarations in that file the allowance covers. The sum over
        /// every case must equal the measured count — a table that cannot
        /// reconcile its own total is hiding an unclassified case.
        var declarationCount: Int {
            switch self {
            case .systemBonjourBrowser, .resolveHandler, .publishDelegate: 1
            }
        }

        var reason: AdmittedReason {
            switch self {
            case .systemBonjourBrowser, .resolveHandler, .publishDelegate: .foundationNSObject
            }
        }

        /// What would have to change for the allowance to be retired. Recorded
        /// because an allowance with no exit is a permanent exception, and the
        /// spec asks for a retirement route.
        var retirementRoute: String {
            switch self {
            case .systemBonjourBrowser, .resolveHandler, .publishDelegate:
                "a delegate-to-`AsyncStream` adapter, so no type of ours conforms to the Foundation protocol at all"
            }
        }
    }

    /// Lock-box type names that may not be DECLARED in this repo. CoreKit owns
    /// the one primitive (BR-LS-01) and this package consumes it, so a type of
    /// any of these names declared here is a second box by definition —
    /// including `LockedState` itself, whose local copy W2 deleted.
    static let bannedLockBoxNames: Set<String> = [
        "LockedState", "Locked", "Protected", "Guarded", "Synchronized", "Mutex",
    ]

    // MARK: - Rule 1 — shrink-only

    @Test("T-US-01: real conformances do not exceed the committed baseline")
    func conformanceCountDoesNotExceedBaseline() throws {
        let found = try Self.conformances()
        #expect(
            found.count <= Self.baseline,
            """
            \(found.count) conformances against a baseline of \(Self.baseline). This ratchet is \
            SHRINK-ONLY: convert the new declaration (return the value, else an `async` protocol and \
            an `actor`, else CoreKit's `LockedState`) rather than raising the number. \
            Found: \(found.map(\.description))
            """
        )
    }

    @Test("T-US-02: every remaining conformance is a NAMED allowance, not a bare count")
    func everyConformanceIsAllowed() throws {
        let found = try Self.conformances()
        let allowedPaths = Set(Allowance.allCases.map(\.path))
        let unlisted = found.filter { !allowedPaths.contains($0.path) }
        #expect(
            unlisted.isEmpty,
            """
            Conformances with no allowance entry: \(unlisted.map(\.description)). BR-LS-06: an \
            irreducible conformance is named BY PATH with one of the three admitted reasons; \
            anything else is a conversion, not an allowance.
            """
        )

        let declared = Allowance.allCases.reduce(0) { $0 + $1.declarationCount }
        #expect(
            declared == found.count,
            """
            the allowance table claims \(declared) declarations and the tree has \(found.count). \
            A table that cannot reconcile its own total is hiding an unclassified case.
            """
        )
        #expect(declared == Self.baseline, "the baseline and the allowance total must be the same number")
    }

    @Test("T-US-03: no allowance is stale — each still names a file that still carries one")
    func noStaleAllowance() throws {
        let found = try Self.conformances()
        let root = TestPackagePaths.packageRoot()
        for allowance in Allowance.allCases {
            let url = root.appending(path: allowance.path)
            #expect(
                FileManager.default.fileExists(atPath: url.path),
                "allowance names a path that does not exist: \(allowance.path)"
            )
            let hits = found.filter { $0.path == allowance.path }
            #expect(
                hits.count == allowance.declarationCount,
                """
                allowance \(allowance.path) claims \(allowance.declarationCount) declaration(s) and \
                the file carries \(hits.count). An allowance that outlives its conformance is how a \
                retired exception keeps granting permission — delete the entry.
                """
            )
            #expect(!allowance.reason.rawValue.isEmpty)
            #expect(!allowance.retirementRoute.isEmpty)
        }
    }

    // MARK: - Rule 2 — one lock primitive in the fleet

    @Test("T-US-04: this repo declares no lock box of its own")
    func noSecondLockBox() throws {
        var offenders: [String] = []
        for file in try Self.scannedFiles() {
            for (index, raw) in try Self.lines(of: file).enumerated() {
                if let name = Self.lockBoxDeclared(in: raw) {
                    offenders.append("\(Self.relative(file)):\(index + 1) declares \(name)")
                }
            }
        }
        #expect(
            offenders.isEmpty,
            """
            second lock box declared in NetKit: \(offenders). CoreKit's `LockedState` is the fleet's \
            ONE lock primitive (BR-LS-01); this package consumes it and declares none.
            """
        )
    }

    @Test("T-US-05: the lock-box classifier is exact — every banned name, and no near miss")
    func lockBoxClassifierIsExact() {
        for name in Self.bannedLockBoxNames {
            for prefix in ["", "private ", "public final ", "internal "] {
                for kind in ["class ", "struct ", "actor ", "enum "] {
                    let line = prefix + kind + name + "<Value> {"
                    #expect(Self.lockBoxDeclared(in: line) == name, "should be banned: \(line)")
                }
            }
        }

        let allowed = [
            "private let state = " + "LockedState" + "(State())",
            "struct " + "Mutex" + "Holder: Sendable {",
            "// " + "final class " + "Mutex" + " {",
            "/// a doc line naming " + "LockedState",
            "public final class SystemBonjourBrowser: NSObject {",
            "var " + "guarded" + ": Int { 0 }",
        ]
        for line in allowed {
            #expect(Self.lockBoxDeclared(in: line) == nil, "should be allowed: \(line)")
        }
    }

    // MARK: - The ratchet measures itself

    @Test("T-US-06: this file is scanned, and is clean under BOTH rules")
    func ratchetDoesNotMatchItself() throws {
        let own = URL(filePath: Self.ownFilePath)
        let scanned = try Self.scannedFiles().map(\.standardizedFileURL.path)
        #expect(
            scanned.contains(own.standardizedFileURL.path),
            "the ratchet's own file is outside the scanned set, so rule 1 and rule 2 never read it"
        )

        var selfHits: [String] = []
        for (index, raw) in try Self.lines(of: own).enumerated() {
            if Self.declaresConformance(in: raw) { selfHits.append("rule 1 at line \(index + 1)") }
            if let name = Self.lockBoxDeclared(in: raw) { selfHits.append("rule 2 at line \(index + 1): \(name)") }
        }
        #expect(
            selfHits.isEmpty,
            """
            the ratchet matches its own source: \(selfHits). Assemble the needle from pieces and \
            BUILD sample lines at runtime — a declaration-shaped string literal is a declaration as \
            far as a source-text scanner is concerned (CoreKit#45, run 62B1DCCE).
            """
        )
    }

    @Test("T-US-07: the scanner reaches both trees, so a green result means something")
    func scannerReachesBothTrees() throws {
        let files = try Self.scannedFiles().map { Self.relative($0) }
        let sources = files.filter { $0.hasPrefix("Sources/") }
        let tests = files.filter { $0.hasPrefix("Tests/") }
        #expect(sources.count > 20, "scanned only \(sources.count) source files — locator drift?")
        #expect(tests.count > 20, "scanned only \(tests.count) test files — locator drift?")
    }

    // MARK: - Scanner

    /// Assembled, never written whole: the literal must not appear anywhere in
    /// this file or rule 1 reports the ratchet itself.
    static let conformanceNeedle = "@un" + "checked" + " Sendable"

    static let ownFilePath: String = #filePath

    struct Conformance: Sendable {
        let path: String
        let line: Int
        var description: String { "\(path):\(line)" }
    }

    /// The spec's §0.1 unit, in Swift: a non-comment line that declares the
    /// conformance — `grep -nE ':.*<needle>'` minus comment lines. A mention in
    /// prose is not a conformance, which is why the brief's unanchored count was
    /// three files too high.
    static func declaresConformance(in raw: String) -> Bool {
        let line = raw.trimmingCharacters(in: .whitespaces)
        guard !isCommentLine(line), let needle = line.range(of: conformanceNeedle) else { return false }
        return line[line.startIndex..<needle.lowerBound].contains(":")
    }

    static func isCommentLine(_ trimmed: String) -> Bool {
        trimmed.hasPrefix("//") || trimmed.hasPrefix("*") || trimmed.hasPrefix("/*")
    }

    /// The banned name this line DECLARES, if any. A use, a comment, a property
    /// and a longer name that merely starts with a banned one all return `nil`.
    static func lockBoxDeclared(in raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespaces)
        guard !isCommentLine(trimmed) else { return nil }

        let modifiers: Set<String> = [
            "public", "internal", "private", "fileprivate", "package", "final", "open", "indirect", "static",
        ]
        var tokens = trimmed.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
        while let first = tokens.first, modifiers.contains(first) || first.hasPrefix("@") {
            tokens.removeFirst()
        }
        guard let kind = tokens.first, ["class", "struct", "enum", "actor"].contains(kind), tokens.count > 1 else {
            return nil
        }
        let name = String(tokens[1].prefix { $0.isLetter || $0.isNumber || $0 == "_" })
        return bannedLockBoxNames.contains(name) ? name : nil
    }

    static func conformances() throws -> [Conformance] {
        var found: [Conformance] = []
        for file in try scannedFiles() {
            for (index, raw) in try lines(of: file).enumerated() where declaresConformance(in: raw) {
                found.append(Conformance(path: relative(file), line: index + 1))
            }
        }
        return found
    }

    /// Both trees. `TestPackagePaths` is the package's one path primitive; this
    /// file does not walk parents of its own (BR-LS-10).
    static func scannedFiles() throws -> [URL] {
        let root = TestPackagePaths.packageRoot()
        return try ["Sources", "Tests"].flatMap { subtree in
            try swiftFiles(under: root.appending(path: subtree, directoryHint: .isDirectory))
        }
        .sorted { $0.path < $1.path }
    }

    static func swiftFiles(under root: URL) throws -> [URL] {
        guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil) else { return [] }
        return walker.compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
    }

    static func lines(of file: URL) throws -> [String] {
        try String(contentsOf: file, encoding: .utf8).components(separatedBy: .newlines)
    }

    /// Repo-relative, with no separator written as a literal: the fleet's
    /// `hardcoded_path_construction` rule is an ERROR in this repo, and a ratchet
    /// that violates a fleet rule to enforce one is not an argument anybody has
    /// to accept. `standardizedFileURL.path` carries no trailing separator for a
    /// directory, so dropping one more character than the root is long removes
    /// exactly the separator between them.
    static func relative(_ file: URL) -> String {
        let rootPath = TestPackagePaths.packageRoot().standardizedFileURL.path
        let filePath = file.standardizedFileURL.path
        guard filePath.hasPrefix(rootPath), filePath.count > rootPath.count else {
            return file.lastPathComponent
        }
        return String(filePath.dropFirst(rootPath.count + 1))
    }
}
