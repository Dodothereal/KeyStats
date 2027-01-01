import AppKit
import CryptoKit
import Darwin
import Foundation

@_silgen_name("flock")
private func posixFlock(_ fd: Int32, _ operation: Int32) -> Int32

// MARK: - Semantic Versioning

struct SemVer: Equatable, Hashable, Comparable, CustomStringConvertible, Codable {
    let components: [Int]
    let prerelease: [String]
    let raw: String

    init?(_ string: String) {
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        var body = trimmed
        if body.hasPrefix("v") || body.hasPrefix("V") {
            body.removeFirst()
        }
        guard !body.isEmpty else { return nil }

        // Strip +build metadata (must be non-empty if '+' is present).
        if let plusIdx = body.firstIndex(of: "+") {
            let buildMeta = body[body.index(after: plusIdx)...]
            guard !buildMeta.isEmpty else { return nil }
            body = String(body[..<plusIdx])
        }

        let corePart: String
        let prePart: String?
        if let dashIdx = body.firstIndex(of: "-") {
            corePart = String(body[..<dashIdx])
            let rest = String(body[body.index(after: dashIdx)...])
            guard !rest.isEmpty else { return nil }
            prePart = rest
        } else {
            corePart = body
            prePart = nil
        }

        let corePieces = corePart.split(separator: ".", omittingEmptySubsequences: false)
        guard (1...4).contains(corePieces.count) else { return nil }
        var nums = [Int]()
        nums.reserveCapacity(corePieces.count)
        for piece in corePieces {
            guard !piece.isEmpty, piece.allSatisfy({ $0 >= "0" && $0 <= "9" }),
                  let value = Int(piece), value >= 0 else { return nil }
            nums.append(value)
        }

        var pre = [String]()
        if let prePart {
            let ids = prePart.split(separator: ".", omittingEmptySubsequences: false)
            guard !ids.isEmpty else { return nil }
            for id in ids {
                guard !id.isEmpty,
                      id.allSatisfy({ ($0 >= "0" && $0 <= "9") || ($0 >= "A" && $0 <= "Z") || ($0 >= "a" && $0 <= "z") || $0 == "-" })
                else { return nil }
                pre.append(String(id))
            }
        }

        self.components = nums
        self.prerelease = pre
        self.raw = trimmed
    }

    var isPrerelease: Bool { !prerelease.isEmpty }

    var normalized: String {
        let core = components.map(String.init).joined(separator: ".")
        if prerelease.isEmpty { return core }
        return core + "-" + prerelease.joined(separator: ".")
    }

    var description: String { normalized }

    static func == (lhs: SemVer, rhs: SemVer) -> Bool {
        let count = max(lhs.components.count, rhs.components.count)
        for i in 0..<count {
            let a = i < lhs.components.count ? lhs.components[i] : 0
            let b = i < rhs.components.count ? rhs.components[i] : 0
            if a != b { return false }
        }
        return lhs.prerelease == rhs.prerelease
    }

    func hash(into hasher: inout Hasher) {
        var trimmed = components
        while trimmed.count > 1 && trimmed.last == 0 { trimmed.removeLast() }
        hasher.combine(trimmed)
        hasher.combine(prerelease)
    }

    static func < (lhs: SemVer, rhs: SemVer) -> Bool {
        let count = max(lhs.components.count, rhs.components.count)
        for i in 0..<count {
            let a = i < lhs.components.count ? lhs.components[i] : 0
            let b = i < rhs.components.count ? rhs.components[i] : 0
            if a != b { return a < b }
        }
        // Stable release has higher precedence than any prerelease of the same version.
        if lhs.prerelease.isEmpty && rhs.prerelease.isEmpty { return false }
        if lhs.prerelease.isEmpty { return false }
        if rhs.prerelease.isEmpty { return true }

        let preCount = min(lhs.prerelease.count, rhs.prerelease.count)
        for i in 0..<preCount {
            let a = lhs.prerelease[i]
            let b = rhs.prerelease[i]
            if a == b { continue }
            let aNum = a.allSatisfy({ $0 >= "0" && $0 <= "9" }) ? Int(a) : nil
            let bNum = b.allSatisfy({ $0 >= "0" && $0 <= "9" }) ? Int(b) : nil
            switch (aNum, bNum) {
            case let (x?, y?): return x < y
            case (_?, nil): return true
            case (nil, _?): return false
            case (nil, nil): return a < b
            }
        }
        return lhs.prerelease.count < rhs.prerelease.count
    }

    static func currentOSMatches(minimumSystemVersion: String) -> Bool {
        guard let required = SemVer(minimumSystemVersion) else { return true }
        let os = ProcessInfo.processInfo.operatingSystemVersion
        let current = SemVer("\(os.majorVersion).\(os.minorVersion).\(os.patchVersion)")!
        return current >= required
    }
}

// MARK: - Models & Persistence

enum SigningCompatibility: String, Codable, Equatable {
    case compatible
    case requiresConfirmation
    case incompatible
}

struct CodeSigningInfo: Equatable, Codable {
    enum Kind: String, Codable, Equatable {
        case developerID
        case appleDevelopment
        case otherSigned
        case adHoc
        case unsigned
    }

    let kind: Kind
    let teamIdentifier: String?
    let authorities: [String]

    static func compatibility(from current: CodeSigningInfo, to candidate: CodeSigningInfo) -> (SigningCompatibility, String?) {
        if candidate.kind == .unsigned {
            return (.incompatible, "The downloaded update is not code-signed.")
        }
        if current.kind == .adHoc || current.kind == .unsigned {
            return (.compatible, nil)
        }
        if let curTeam = current.teamIdentifier, !curTeam.isEmpty {
            if let candTeam = candidate.teamIdentifier, !candTeam.isEmpty {
                if curTeam == candTeam {
                    return (.compatible, nil)
                }
                return (.incompatible, "The update is signed by a different Apple team (\(candTeam) vs \(curTeam)).")
            }
            // Candidate is ad-hoc while current has a team identifier.
            if current.kind == .developerID {
                return (.incompatible, "Refusing to replace a Developer ID signed app with an ad-hoc signed build.")
            }
            return (
                .requiresConfirmation,
                "This release is ad-hoc signed, while your current build uses a local Apple Development certificate. Installing may require re-enabling Input Monitoring in System Settings."
            )
        }
        return (.compatible, nil)
    }
}

struct ReleaseInfo: Codable, Equatable {
    let tagName: String
    let version: String
    let name: String
    let body: String
    let htmlURL: String
    let publishedAt: String?
    let assetName: String
    let assetURL: String
    let assetSize: Int64
    let expectedSHA256: String?
    let checksumAssetName: String?
    let checksumAssetURL: String?

    var semVer: SemVer? { SemVer(version) ?? SemVer(tagName) }
}

struct UpdateConfig: Codable, Equatable {
    var autoCheck: Bool = true
    var autoInstall: Bool = true
    var skippedVersion: String? = nil
    // Just under the menu's six-hour timer, so its leeway never skips a check.
    var checkIntervalSeconds: Double = 20_000
}

/// A verified archive with the wrong feature set. This is separate from
/// skipped versions and rollbacks so a corrected upload can be tried at once.
struct IncompatiblePackage: Codable, Equatable {
    let version: String
    let requiresEdgeControls: Bool
    let sha256: String
    let assetURL: String
    let assetSize: Int64
    let etag: String?

    func matches(_ release: ReleaseInfo, requiresEdgeControls: Bool, etag: String?) -> Bool {
        guard self.requiresEdgeControls == requiresEdgeControls, version == release.version else { return false }
        if let digest = release.expectedSHA256 { return sha256 == digest }
        // Older releases may have no GitHub digest. Retry when the published
        // asset or the release metadata changes.
        return assetURL == release.assetURL && assetSize == release.assetSize && self.etag == etag
    }
}

struct UpdateState: Codable, Equatable {
    var lastCheckedAt: Date?
    var etag: String?
    var latestRelease: ReleaseInfo?
    var selectedForEdgeControls: Bool?
    /// Where the cached answer came from.
    var source: String?
    var incompatiblePackage: IncompatiblePackage?
    var stagedVersion: String?
    var stagedZipPath: String?
    var stagedBundlePath: String?
    var stagedSHA256: String?
    var signingCompatibility: SigningCompatibility?
    var signingNotice: String?
    var lastError: String?
    var failedVersion: String?
    var lastInstalledVersion: String?
    var lastUpdatedAt: Date?

    func availableRelease(currentVersion: SemVer, includeSkipped: Bool = false, skippedVersion: String? = nil) -> ReleaseInfo? {
        guard let release = latestRelease, let latest = release.semVer, latest > currentVersion else { return nil }
        if !includeSkipped, let skipped = skippedVersion, let skippedVer = SemVer(skipped), skippedVer == latest {
            return nil
        }
        return release
    }
}

struct UpdateApplyPlan: Codable, Equatable {
    enum AutomaticQuit: String, Codable {
        case waitForExit       // Existing --daemon-pid callers
        case waitForApproval   // Menu checks with a per-check ID
    }

    let targetAppPath: String
    let stagedAppPath: String
    let expectedVersion: String
    let previousVersion: String
    let targetBundleID: String
    let expectedDaemonPID: Int32?
    // Older plans and interactive installs explicitly request a clean quit.
    // A background plan can only observe the menu's own decision to exit.
    let automaticQuit: AutomaticQuit?
    let relaunchBackground: Bool
    let allowConfirmationSigning: Bool
    let updatesDirPath: String
    let backupsDirPath: String
    let stagingRootToClean: String?
    let relaunchArgs: [String]?
}

struct UpdateError: LocalizedError, Equatable {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

private struct EdgeControlsMismatch: LocalizedError {
    let required: Bool
    var errorDescription: String? {
        required ? "This release lacks Edge Controls. Install a matching build to keep your gestures."
                 : "This release includes Edge Controls. Install a matching statistics-only build."
    }
}

/// Release pages carry images and Markdown. The update window shows text.
enum ReleaseNotes {
    static func plain(_ markdown: String) -> String {
        var text = markdown.replacingOccurrences(of: "\r\n", with: "\n")
        for (pattern, replacement) in [
            (#"!\[[^\]]*\]\([^)]*\)"#, ""), (#"<[^>\n]+>"#, ""), (#"\[([^\]]+)\]\([^)]*\)"#, "$1"),
            (#"(?m)^#{1,6}[ \t]+"#, ""), (#"(?m)^([ \t]*)[-*][ \t]+"#, "$1• "), (#"\*\*([^*\n]+)\*\*"#, "$1"), (#"`([^`\n]+)`"#, "$1"),
            (#"\n[ \t]*\n(?:[ \t]*\n)+"#, "\n\n"),
        ] { text = text.replacingOccurrences(of: pattern, with: replacement, options: .regularExpression) }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

// MARK: - GitHub Release JSON Decoding

struct GitHubReleasePayload: Decodable {
    struct Asset: Decodable {
        let name: String
        let browserDownloadURL: String
        /// The API address. A private asset can only be downloaded from here.
        var apiURL: String? = nil
        let size: Int64
        let digest: String?
        let contentType: String?

        enum CodingKeys: String, CodingKey {
            case name
            case browserDownloadURL = "browser_download_url"
            case apiURL = "url"
            case size
            case digest
            case contentType = "content_type"
        }
    }

    let tagName: String
    let name: String?
    let body: String?
    let htmlURL: String
    let draft: Bool
    let prerelease: Bool
    let publishedAt: String?
    let assets: [Asset]

    enum CodingKeys: String, CodingKey {
        case tagName = "tag_name"
        case name
        case body
        case htmlURL = "html_url"
        case draft
        case prerelease
        case publishedAt = "published_at"
        case assets
    }
}

// MARK: - Storage & File Locking

final class UpdateStorage {
    let directory: URL
    let backupsDirectory: URL
    var configURL: URL { directory.appendingPathComponent("config.json") }
    var stateURL: URL { directory.appendingPathComponent("state.json") }
    var stagingURL: URL { directory.appendingPathComponent("staging", isDirectory: true) }
    var logURL: URL { directory.appendingPathComponent("update.log") }
    var lockURL: URL { directory.appendingPathComponent(".lock") }

    static var defaultDirectory: URL {
        if let env = ProcessInfo.processInfo.environment["KEYSTATS_UPDATE_DIR"], !env.isEmpty {
            return URL(fileURLWithPath: env, isDirectory: true)
        }
        return URL.applicationSupportDirectory
            .appendingPathComponent("Key Stats", isDirectory: true)
            .appendingPathComponent("Updates", isDirectory: true)
    }

    static var defaultBackupsDirectory: URL {
        if let env = ProcessInfo.processInfo.environment["KEYSTATS_BACKUP_DIR"], !env.isEmpty {
            return URL(fileURLWithPath: env, isDirectory: true)
        }
        return URL.applicationSupportDirectory
            .appendingPathComponent("Key Stats", isDirectory: true)
            .appendingPathComponent("Backups", isDirectory: true)
    }

    init(directory: URL = UpdateStorage.defaultDirectory, backupsDirectory: URL = UpdateStorage.defaultBackupsDirectory) {
        self.directory = directory
        self.backupsDirectory = backupsDirectory
    }

    func ensureDirectories() throws {
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try fm.createDirectory(at: stagingURL, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    }

    func loadConfig() -> UpdateConfig {
        guard let data = try? Data(contentsOf: configURL),
              let decoded = try? makeDecoder().decode(UpdateConfig.self, from: data)
        else { return UpdateConfig() }
        return decoded
    }

    func saveConfig(_ config: UpdateConfig) throws {
        try ensureDirectories()
        let data = try makeEncoder().encode(config)
        try data.write(to: configURL, options: .atomic)
    }

    func loadState() -> UpdateState {
        guard let data = try? Data(contentsOf: stateURL),
              let decoded = try? makeDecoder().decode(UpdateState.self, from: data)
        else { return UpdateState() }
        return decoded
    }

    func saveState(_ state: UpdateState) throws {
        try ensureDirectories()
        let data = try makeEncoder().encode(state)
        try data.write(to: stateURL, options: .atomic)
    }

    func appendLog(_ message: String) {
        try? ensureDirectories()
        let formatter = ISO8601DateFormatter()
        let line = "[\(formatter.string(from: Date()))] \(message)\n"
        let bytes = Data(line.utf8)
        let fm = FileManager.default
        if let attrs = try? fm.attributesOfItem(atPath: logURL.path),
           let size = attrs[.size] as? Int64, size > 262_144 {
            let rotated = directory.appendingPathComponent("update.log.old")
            try? fm.removeItem(at: rotated)
            try? fm.moveItem(at: logURL, to: rotated)
        }
        if fm.fileExists(atPath: logURL.path), let handle = try? FileHandle(forWritingTo: logURL) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: bytes)
        } else {
            try? bytes.write(to: logURL, options: .atomic)
        }
    }

    func withLock<T>(nonBlocking: Bool = false, _ body: () throws -> T) throws -> T {
        try ensureDirectories()
        let fd = Darwin.open(lockURL.path, O_CREAT | O_RDWR, 0o600)
        guard fd >= 0 else { throw UpdateError("Could not open updater lock file.") }
        defer {
            _ = posixFlock(fd, LOCK_UN)
            Darwin.close(fd)
        }
        let op = nonBlocking ? (LOCK_EX | LOCK_NB) : LOCK_EX
        guard posixFlock(fd, op) == 0 else {
            throw UpdateError("Another update operation is already in progress.")
        }
        return try body()
    }

    private func makeEncoder() -> JSONEncoder {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        e.dateEncodingStrategy = .iso8601
        return e
    }

    private func makeDecoder() -> JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }
}

// MARK: - URL & Checksum Helpers

enum UpdaterSecurity {
    static let maxDownloadBytes: Int64 = 100 * 1024 * 1024 // 100 MiB safety ceiling
    static let maxChecksumBytes: Int64 = 1 * 1024 * 1024

    static func isLocalhost(_ url: URL) -> Bool {
        guard let host = url.host?.lowercased() else { return false }
        return host == "127.0.0.1" || host == "localhost" || host == "::1" || host == "[::1]"
    }

    static func isAllowedAPIURL(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), let host = url.host?.lowercased() else { return false }
        if isLocalhost(url) {
            return scheme == "http" || scheme == "https"
        }
        return scheme == "https" && (host == "api.github.com" || host == "github.com" || host.hasSuffix(".github.com"))
    }

    static func isAllowedDownloadURL(_ url: URL, allowLocalhost: Bool) -> Bool {
        guard let scheme = url.scheme?.lowercased(), let host = url.host?.lowercased() else { return false }
        if allowLocalhost && isLocalhost(url) {
            return scheme == "http" || scheme == "https"
        }
        guard scheme == "https" else { return false }
        return host == "github.com"
            || host == "api.github.com"
            || host.hasSuffix(".github.com")
            || host == "githubusercontent.com"
            || host.hasSuffix(".githubusercontent.com")
    }

    static func normalizeSHA256(_ raw: String?) -> String? {
        guard var value = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !value.isEmpty else {
            return nil
        }
        if value.hasPrefix("sha256:") {
            value.removeFirst("sha256:".count)
        }
        guard value.count == 64,
              value.allSatisfy({ ($0 >= "0" && $0 <= "9") || ($0 >= "a" && $0 <= "f") })
        else { return nil }
        return value
    }

    static func parseChecksumFile(_ content: String, forAsset assetName: String) -> String? {
        let lines = content.split(whereSeparator: \.isNewline).map {
            $0.trimmingCharacters(in: .whitespacesAndNewlines)
        }.filter { !$0.isEmpty && !$0.hasPrefix("#") }

        let targetLower = assetName.lowercased()
        for line in lines {
            // Standard shasum/sha256sum format: "<64-hex>  <filename>" or "<64-hex> *<filename>"
            let parts = line.split(maxSplits: 1, whereSeparator: { $0 == " " || $0 == "\t" })
            guard let hash = normalizeSHA256(String(parts[0])) else { continue }
            if parts.count == 1 {
                if lines.count == 1 { return hash }
                continue
            }
            var name = parts[1].trimmingCharacters(in: .whitespaces)
            if name.hasPrefix("*") { name.removeFirst() }
            if name.hasPrefix("./") { name.removeFirst(2) }
            let base = (name as NSString).lastPathComponent.lowercased()
            if base == targetLower || name.lowercased() == targetLower {
                return hash
            }
        }
        return nil
    }

    static func sha256(fileURL: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: fileURL)
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            let chunk = try autoreleasepool { () -> Data in
                try handle.read(upToCount: 65_536) ?? Data()
            }
            if chunk.isEmpty { break }
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    static func isArm64MachO(fileURL: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: fileURL) else { return false }
        defer { try? handle.close() }
        guard let header = try? handle.read(upToCount: 4096), header.count >= 8 else { return false }

        func readU32LE(_ offset: Int) -> UInt32 {
            header.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self) }
        }
        func readU32BE(_ offset: Int) -> UInt32 {
            UInt32(bigEndian: header.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self) })
        }

        let magicLE = readU32LE(0)
        let magicBE = readU32BE(0)
        let cpuTypeArm64: UInt32 = 0x0100_000C // CPU_TYPE_ARM64

        // Thin 64-bit little-endian Mach-O (MH_MAGIC_64 = 0xfeedfacf)
        if magicLE == 0xFEED_FACF {
            return readU32LE(4) == cpuTypeArm64
        }
        // Universal fat binary (FAT_MAGIC = 0xcafebabe or FAT_MAGIC_64 = 0xcafebabf, big-endian)
        if magicBE == 0xCAFE_BABE || magicBE == 0xCAFE_BABF {
            let nfat = Int(readU32BE(4))
            let stride = (magicBE == 0xCAFE_BABF) ? 32 : 20
            guard nfat > 0, nfat <= 16, 8 + nfat * stride <= header.count else { return false }
            for i in 0..<nfat {
                if readU32BE(8 + i * stride) == cpuTypeArm64 { return true }
            }
            return false
        }
        return false
    }

    static func verifyNoEscapingSymlinks(in rootURL: URL) throws {
        let canonicalRoot = rootURL.resolvingSymlinksInPath().standardizedFileURL.path
        let rootPrefix = canonicalRoot.hasSuffix("/") ? canonicalRoot : canonicalRoot + "/"
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(at: rootURL, includingPropertiesForKeys: [.isSymbolicLinkKey], options: []) else {
            throw UpdateError("Could not inspect extracted app bundle.")
        }
        for case let itemURL as URL in enumerator {
            let values = try itemURL.resourceValues(forKeys: [.isSymbolicLinkKey])
            if values.isSymbolicLink == true {
                let resolved = itemURL.resolvingSymlinksInPath().standardizedFileURL.path
                guard resolved == canonicalRoot || resolved.hasPrefix(rootPrefix) else {
                    throw UpdateError("Rejected archive containing a symlink outside the app bundle.")
                }
            }
        }
    }
}

// MARK: - Release Parsing

enum GitHubReleaseParser {
    /// Builds with Edge Controls are published beside their driver, in a
    /// repository that has releases of its own. Only these tags are ours.
    static let edgeTagPrefix = "key-stats-v"

    /// Newest compatible version in the list, or nil when nothing was released.
    static func parseEdgeList(_ data: Data) throws -> ReleaseInfo? {
        let list: [GitHubReleasePayload]
        do { list = try JSONDecoder().decode([GitHubReleasePayload].self, from: data) }
        catch { throw UpdateError("Invalid GitHub release list: \(error.localizedDescription)") }
        let ours = list.compactMap { payload -> (SemVer, GitHubReleasePayload)? in
            guard !payload.draft, !payload.prerelease, payload.tagName.hasPrefix(edgeTagPrefix),
                  let version = SemVer(String(payload.tagName.dropFirst(edgeTagPrefix.count))) else { return nil }
            return (version, payload)
        }
        guard let (version, newest) = ours.max(by: { $0.0 < $1.0 }) else { return nil }
        return try release(newest, version: version, includesEdgeControls: true, throughAPI: true)
    }

    static func parse(_ data: Data, includesEdgeControls: Bool = false) throws -> ReleaseInfo {
        let payload: GitHubReleasePayload
        do {
            payload = try JSONDecoder().decode(GitHubReleasePayload.self, from: data)
        } catch {
            throw UpdateError("Invalid GitHub release response: \(error.localizedDescription)")
        }
        if payload.draft {
            throw UpdateError("Latest GitHub release is still a draft.")
        }
        if payload.prerelease {
            throw UpdateError("Latest GitHub release is marked as a prerelease.")
        }
        guard let ver = SemVer(payload.tagName) else {
            throw UpdateError("Could not parse release version from tag \"\(payload.tagName)\".")
        }
        return try release(payload, version: ver, includesEdgeControls: includesEdgeControls, throughAPI: false)
    }

    private static func release(
        _ payload: GitHubReleasePayload, version ver: SemVer, includesEdgeControls: Bool, throughAPI: Bool
    ) throws -> ReleaseInfo {
        func address(_ asset: GitHubReleasePayload.Asset) -> String {
            throughAPI ? asset.apiURL ?? asset.browserDownloadURL : asset.browserDownloadURL
        }
        guard let asset = selectZipAsset(from: payload.assets, includesEdgeControls: includesEdgeControls) else {
            throw UpdateError("Release \(payload.tagName) does not contain a macOS arm64 .zip archive.")
        }
        guard asset.size > 0, asset.size <= UpdaterSecurity.maxDownloadBytes else {
            throw UpdateError("Release asset \"\(asset.name)\" has an unexpected size (\(asset.size) bytes).")
        }
        let checksumAsset = selectChecksumAsset(from: payload.assets, forZip: asset.name)
        let apiDigest = UpdaterSecurity.normalizeSHA256(asset.digest)

        return ReleaseInfo(
            tagName: payload.tagName,
            version: ver.normalized,
            name: (payload.name?.isEmpty == false ? payload.name! : payload.tagName),
            body: payload.body ?? "",
            htmlURL: payload.htmlURL,
            publishedAt: payload.publishedAt,
            assetName: asset.name,
            assetURL: address(asset),
            assetSize: asset.size,
            expectedSHA256: apiDigest,
            checksumAssetName: checksumAsset?.name,
            checksumAssetURL: checksumAsset.map(address)
        )
    }

    static func selectZipAsset(
        from assets: [GitHubReleasePayload.Asset], includesEdgeControls: Bool = false
    ) -> GitHubReleasePayload.Asset? {
        var best: (score: Int, asset: GitHubReleasePayload.Asset)?
        for asset in assets {
            let lower = asset.name.lowercased()
            guard lower.hasSuffix(".zip") else { continue }
            if lower.contains("dsym") || lower.contains("symbols") || lower.contains("source") { continue }
            let hasArm = lower.contains("arm64") || lower.contains("aarch64") || lower.contains("apple-silicon") || lower.contains("apple_silicon")
            let hasUniversal = lower.contains("universal")
            let wrongPlatform = lower.contains("linux") || lower.contains("windows") || lower.contains("win32") || lower.contains("win64")
            let wrongArch = (lower.contains("x86_64") || lower.contains("amd64") || lower.contains("intel")) && !hasArm && !hasUniversal
            if wrongPlatform || wrongArch { continue }

            var score = 10
            if hasArm { score += 40 }
            if hasUniversal { score += 30 }
            if lower.contains("macos") || lower.contains("darwin") || lower.contains("osx") { score += 20 }
            if lower.contains("keystats") || lower.contains("key-stats") || lower.contains("key_stats") || lower.contains("key stats") {
                score += 15
            }
            // Existing statistics-only releases use an unqualified filename.
            // This is a preference only. The signed plist decides compatibility.
            let labels = lower.split { !$0.isLetter && !$0.isNumber }
            let full = labels.contains { ["edge", "edges", "edgecontrols", "full"].contains($0) }
            if full == includesEdgeControls { score += 100 }
            if best == nil || score > best!.score {
                best = (score, asset)
            }
        }
        return best?.asset
    }

    static func selectChecksumAsset(
        from assets: [GitHubReleasePayload.Asset], forZip zipName: String
    ) -> GitHubReleasePayload.Asset? {
        let zipLower = zipName.lowercased()
        let preferred = [
            zipLower + ".sha256",
            zipLower + ".sha256sum",
            "sha256sums.txt",
            "sha256sums",
            "checksums.txt",
            "checksums.sha256",
        ]
        for candidateName in preferred {
            if let hit = assets.first(where: { $0.name.lowercased() == candidateName }) {
                return hit
            }
        }
        // A bare digest in another build's sidecar must never be associated
        // with this zip. Retain the generic checksum-file fallback.
        return assets.first {
            let name = $0.name.lowercased()
            return name.hasSuffix(".sha256") && !name.hasSuffix(".zip.sha256")
        }
    }
}

// MARK: - Subprocess & Code Signing Inspection

enum UpdaterTools {
    struct CommandResult {
        let status: Int32
        let stdout: String
        let stderr: String
    }

    @discardableResult
    static func run(_ executable: String, arguments: [String], timeout: TimeInterval = 60) throws -> CommandResult {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: executable)
        proc.arguments = arguments
        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = errPipe
        try proc.run()

        // Drain pipes concurrently to avoid deadlocking on large stderr/stdout buffers.
        var outData = Data()
        var errData = Data()
        let group = DispatchGroup()
        group.enter()
        DispatchQueue.global(qos: .utility).async {
            outData = outPipe.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }
        group.enter()
        DispatchQueue.global(qos: .utility).async {
            errData = errPipe.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }

        let deadline = Date().addingTimeInterval(timeout)
        while proc.isRunning && Date() < deadline {
            usleep(20_000)
        }
        if proc.isRunning {
            proc.terminate()
            usleep(200_000)
            if proc.isRunning { kill(proc.processIdentifier, SIGKILL) }
            proc.waitUntilExit()
            throw UpdateError("Timed out running \(executable).")
        }
        proc.waitUntilExit()
        group.wait()

        return CommandResult(
            status: proc.terminationStatus,
            stdout: String(decoding: outData, as: UTF8.self),
            stderr: String(decoding: errData, as: UTF8.self)
        )
    }

    static func verifyCodeSignature(bundleURL: URL) throws {
        let result = try run("/usr/bin/codesign", arguments: ["--verify", "--deep", "--strict", bundleURL.path])
        guard result.status == 0 else {
            let detail = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            throw UpdateError("Code signature verification failed: \(detail.isEmpty ? "exit \(result.status)" : detail)")
        }
    }

    static func inspectCodeSigning(bundleURL: URL) -> CodeSigningInfo {
        guard let result = try? run("/usr/bin/codesign", arguments: ["-dvv", bundleURL.path]),
              result.status == 0
        else {
            return CodeSigningInfo(kind: .unsigned, teamIdentifier: nil, authorities: [])
        }
        return parseCodeSignOutput(result.stderr + "\n" + result.stdout)
    }

    static func parseCodeSignOutput(_ output: String) -> CodeSigningInfo {
        var team: String?
        var authorities = [String]()
        var isAdHoc = false

        for rawLine in output.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("TeamIdentifier=") {
                let value = String(line.dropFirst("TeamIdentifier=".count)).trimmingCharacters(in: .whitespaces)
                if !value.isEmpty && value.lowercased() != "not set" {
                    team = value
                }
            } else if line.hasPrefix("Authority=") {
                let value = String(line.dropFirst("Authority=".count)).trimmingCharacters(in: .whitespaces)
                if !value.isEmpty { authorities.append(value) }
            } else if line.hasPrefix("Signature=adhoc") {
                isAdHoc = true
            }
        }

        if isAdHoc || (team == nil && authorities.isEmpty) {
            return CodeSigningInfo(kind: .adHoc, teamIdentifier: nil, authorities: authorities)
        }
        if authorities.contains(where: { $0.hasPrefix("Developer ID Application:") }) {
            return CodeSigningInfo(kind: .developerID, teamIdentifier: team, authorities: authorities)
        }
        if authorities.contains(where: { $0.hasPrefix("Apple Development:") }) {
            return CodeSigningInfo(kind: .appleDevelopment, teamIdentifier: team, authorities: authorities)
        }
        return CodeSigningInfo(kind: .otherSigned, teamIdentifier: team, authorities: authorities)
    }

    static func readPlist(_ url: URL) throws -> [String: Any] {
        let data = try Data(contentsOf: url)
        guard let dict = try PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any] else {
            throw UpdateError("Could not read Info.plist at \(url.path).")
        }
        return dict
    }

    static func runningPIDs(
        insideApp appURL: URL, executableSubpath: String? = nil,
        listPIDs: (UnsafeMutableRawPointer?, Int32) -> Int32 = proc_listallpids
    ) throws -> [pid_t] {
        let canonicalApp = appURL.resolvingSymlinksInPath().standardizedFileURL.path
        let prefix = canonicalApp.hasSuffix("/") ? canonicalApp : canonicalApp + "/"
        let exactTarget = executableSubpath.map { prefix + $0 }

        // libproc takes the buffer size in bytes but returns a count of PIDs.
        // An unavailable or truncated list is not proof that the app exited.
        let capacity = max(256, Int(listPIDs(nil, 0)))
        var pids = [pid_t](repeating: 0, count: capacity * 2)
        let count = pids.withUnsafeMutableBytes { Int(listPIDs($0.baseAddress, Int32($0.count))) }
        guard count > 0, count < pids.count else {
            throw UpdateError("Could not enumerate all running processes.")
        }
        let selfPID = getpid()

        var matches = [pid_t]()
        var pathBuf = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        for pid in pids.prefix(count) {
            if pid <= 0 || pid == selfPID { continue }
            let len = proc_pidpath(pid, &pathBuf, UInt32(pathBuf.count))
            guard len > 0 else { continue }
            let procPath = String(cString: pathBuf)
            let canonicalProc = URL(fileURLWithPath: procPath).resolvingSymlinksInPath().standardizedFileURL.path
            if let exactTarget {
                if canonicalProc == exactTarget { matches.append(pid) }
            } else if canonicalProc.hasPrefix(prefix) {
                matches.append(pid)
            }
        }
        return matches
    }
}

// MARK: - Network Session with Redirect Pinning & Progress

private final class PinnedSessionDelegate: NSObject, URLSessionTaskDelegate, URLSessionDownloadDelegate {
    let allowLocalhost: Bool
    var onProgress: ((Int64, Int64) -> Void)?
    var onDownloadComplete: ((Result<URL, Error>) -> Void)?
    private var finishedLocation: URL?
    private(set) var blockedRedirectURL: String?
    private(set) var exceededSizeLimit = false

    init(allowLocalhost: Bool) {
        self.allowLocalhost = allowLocalhost
    }

    func urlSession(
        _ session: URLSession, task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        if let url = request.url, UpdaterSecurity.isAllowedDownloadURL(url, allowLocalhost: allowLocalhost) {
            // GitHub redirects a private download to signed storage. The
            // sign-in belongs to the API alone and never leaves it.
            var next = request
            let from = task.originalRequest?.url
            if url.host != from?.host || url.port != from?.port || url.scheme != from?.scheme {
                next.setValue(nil, forHTTPHeaderField: "Authorization")
            }
            completionHandler(next)
        } else {
            blockedRedirectURL = request.url?.absoluteString ?? "unknown"
            completionHandler(nil)
        }
    }

    func urlSession(
        _ session: URLSession, downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64, totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        if totalBytesWritten > UpdaterSecurity.maxDownloadBytes
            || (totalBytesExpectedToWrite > 0 && totalBytesExpectedToWrite > UpdaterSecurity.maxDownloadBytes)
        {
            exceededSizeLimit = true
            downloadTask.cancel()
            return
        }
        onProgress?(totalBytesWritten, totalBytesExpectedToWrite)
    }

    func urlSession(
        _ session: URLSession, downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent("keystats-dl-\(UUID().uuidString).zip")
        do {
            try? FileManager.default.removeItem(at: temp)
            try FileManager.default.moveItem(at: location, to: temp)
            finishedLocation = temp
        } catch {
            if let callback = onDownloadComplete {
                onDownloadComplete = nil
                callback(.failure(error))
            }
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let callback = onDownloadComplete else { return }
        onDownloadComplete = nil
        if exceededSizeLimit {
            if let loc = finishedLocation { try? FileManager.default.removeItem(at: loc) }
            callback(.failure(UpdateError("Update archive exceeded the maximum allowed size.")))
            return
        }
        if let blocked = blockedRedirectURL {
            if let loc = finishedLocation { try? FileManager.default.removeItem(at: loc) }
            callback(.failure(UpdateError("Blocked redirect to untrusted URL: \(blocked)")))
            return
        }
        if let error {
            if let loc = finishedLocation { try? FileManager.default.removeItem(at: loc) }
            callback(.failure(error))
            return
        }
        if let http = task.response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            if let loc = finishedLocation { try? FileManager.default.removeItem(at: loc) }
            callback(.failure(UpdateError("Download failed with HTTP \(http.statusCode).")))
            return
        }
        if let loc = finishedLocation {
            callback(.success(loc))
        } else {
            callback(.failure(UpdateError("Download did not produce a file.")))
        }
    }
}

// MARK: - GitHub Sign-in

/// Borrows the sign-in of the GitHub command line tool for one request at a
/// time. The token is never written to disk, logged or passed as an argument.
enum GitHubSignIn {
    static let help = "Updates with Edge Controls come from a private repository. Install the GitHub CLI and run “gh auth login” with an account that has access."

    static func executable(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> String? {
        if let override = ProcessInfo.processInfo.environment["KEYSTATS_UPDATE_GH"] {
            return override.isEmpty ? nil : override
        }
        return [home.appendingPathComponent(".local/bin/gh").path, "/opt/homebrew/bin/gh", "/usr/local/bin/gh"]
            .first { access($0, X_OK) == 0 }
    }

    static func token() -> String? {
        guard let path = executable(),
              let result = try? UpdaterTools.run(path, arguments: ["auth", "token", "--hostname", "github.com"], timeout: 15),
              result.status == 0 else { return nil }
        let token = result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (20...512).contains(token.count), token.utf8.allSatisfy({ (33...126).contains($0) }) else { return nil }
        return token
    }
}

// MARK: - Updater Engine

enum CheckOutcome: Equatable {
    case upToDate(current: String, latest: String?)
    case updateAvailable(ReleaseInfo)
    case noReleases
}

struct StagedUpdate: Equatable {
    let release: ReleaseInfo
    let zipURL: URL
    let bundleURL: URL
    let stagingRootURL: URL
    let sha256: String
    let signingCompatibility: SigningCompatibility
    let signingNotice: String?
}

final class UpdaterEngine {
    let appBundleURL: URL
    let storage: UpdateStorage
    let currentVersion: SemVer
    let bundleIdentifier: String
    let includesEdgeControls: Bool
    let apiURL: URL
    let allowLocalhost: Bool

    static let defaultRepository = "Dodothereal/KeyStats"
    static let edgeRepository = "Dodothereal/ply-edge"

    static func resolveOuterAppBundleURL(from bundle: Bundle = .main) -> URL {
        let url = bundle.bundleURL.standardizedFileURL
        let name = url.lastPathComponent
        if name == "Key Stats Dashboard.app" {
            return url.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        }
        return url
    }

    static func resolveRepository(from appBundleURL: URL) -> String {
        if let env = ProcessInfo.processInfo.environment["KEYSTATS_UPDATE_REPO"], !env.isEmpty {
            return env
        }
        let plistURL = appBundleURL.appendingPathComponent("Contents/Info.plist")
        if let dict = try? UpdaterTools.readPlist(plistURL),
           let repo = dict["KSGitHubRepository"] as? String, !repo.isEmpty {
            return repo
        }
        return defaultRepository
    }

    static func resolveAPIURL(for appBundleURL: URL) throws -> URL {
        if let override = ProcessInfo.processInfo.environment["KEYSTATS_UPDATE_API_URL"], !override.isEmpty {
            guard let url = URL(string: override), UpdaterSecurity.isAllowedAPIURL(url) else {
                throw UpdateError("Unsupported update API URL override.")
            }
            return url
        }
        let plist = (try? UpdaterTools.readPlist(appBundleURL.appendingPathComponent("Contents/Info.plist"))) ?? [:]
        // KSGitHubRepository names the public repository in every build, so it
        // can't decide this. The feature set does.
        if plist["KSIncludesEdgeControls"] as? Bool == true,
           ProcessInfo.processInfo.environment["KEYSTATS_UPDATE_REPO"] == nil {
            return URL(string: "https://api.github.com/repos/\(edgeRepository)/releases?per_page=30")!
        }
        let repo = resolveRepository(from: appBundleURL)
        guard let url = URL(string: "https://api.github.com/repos/\(repo)/releases/latest"),
              UpdaterSecurity.isAllowedAPIURL(url)
        else {
            throw UpdateError("Invalid GitHub repository configuration: \(repo)")
        }
        return url
    }

    init(
        appBundleURL: URL = UpdaterEngine.resolveOuterAppBundleURL(),
        storage: UpdateStorage = UpdateStorage(),
        apiURL: URL? = nil,
        currentVersionOverride: SemVer? = nil,
        bundleIdentifierOverride: String? = nil
    ) throws {
        self.appBundleURL = appBundleURL.standardizedFileURL
        self.storage = storage

        let plistURL = self.appBundleURL.appendingPathComponent("Contents/Info.plist")
        let plist = (try? UpdaterTools.readPlist(plistURL)) ?? [:]
        self.includesEdgeControls = plist["KSIncludesEdgeControls"] as? Bool == true

        if let v = currentVersionOverride {
            self.currentVersion = v
        } else if let str = plist["CFBundleShortVersionString"] as? String, let parsed = SemVer(str) {
            self.currentVersion = parsed
        } else if let str = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String, let parsed = SemVer(str) {
            self.currentVersion = parsed
        } else {
            throw UpdateError("Could not determine the installed Key Stats version.")
        }

        if let bid = bundleIdentifierOverride {
            self.bundleIdentifier = bid
        } else if let bid = plist["CFBundleIdentifier"] as? String, !bid.isEmpty {
            self.bundleIdentifier = bid
        } else {
            self.bundleIdentifier = "app.devved.keystats"
        }

        let resolvedAPI = try apiURL ?? Self.resolveAPIURL(for: self.appBundleURL)
        guard UpdaterSecurity.isAllowedAPIURL(resolvedAPI) else {
            throw UpdateError("Untrusted update endpoint URL.")
        }
        self.apiURL = resolvedAPI
        self.allowLocalhost = UpdaterSecurity.isLocalhost(resolvedAPI)
    }

    /// The release list, as opposed to one repository's latest release.
    var usesEdgeChannel: Bool { includesEdgeControls && apiURL.lastPathComponent == "releases" }

    private func prepare(_ request: inout URLRequest, asset: Bool) throws {
        request.setValue("KeyStats/\(currentVersion.normalized) (macOS; arm64)", forHTTPHeaderField: "User-Agent")
        guard usesEdgeChannel, request.url?.host == apiURL.host else { return }
        guard let token = GitHubSignIn.token() else { throw UpdateError(GitHubSignIn.help) }
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if asset { request.setValue("application/octet-stream", forHTTPHeaderField: "Accept") }
    }

    var isAppTranslocated: Bool {
        appBundleURL.path.contains("/AppTranslocation/")
    }

    var isTargetWritable: Bool {
        let parent = appBundleURL.deletingLastPathComponent().path
        return !isAppTranslocated && access(parent, W_OK) == 0 && access(appBundleURL.path, W_OK) == 0
    }

    // MARK: Check Latest GitHub Release

    func checkForUpdates(force: Bool = false) throws -> CheckOutcome {
        var state = storage.loadState()
        let config = storage.loadConfig()

        // Both builds can share the same updates directory. A cached asset
        // choice (including a 304) is only valid for the build that selected it.
        // The same goes for an answer from another release channel.
        if (state.selectedForEdgeControls ?? false) != includesEdgeControls || state.source != apiURL.absoluteString {
            state.lastCheckedAt = nil
            state.etag = nil
            state.latestRelease = nil
        }
        state.selectedForEdgeControls = includesEdgeControls
        state.source = apiURL.absoluteString

        if !force, let last = state.lastCheckedAt, Date().timeIntervalSince(last) < config.checkIntervalSeconds {
            if let avail = state.availableRelease(
                currentVersion: currentVersion, includeSkipped: force, skippedVersion: config.skippedVersion) {
                return .updateAvailable(avail)
            }
            return .upToDate(current: currentVersion.normalized, latest: state.latestRelease?.version)
        }

        var request = URLRequest(url: apiURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 25)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        do { try prepare(&request, asset: false) }
        catch {
            state.lastError = error.localizedDescription
            storage.appendLog("Check error: \(error.localizedDescription)")
            try? storage.saveState(state)
            throw error
        }
        if let etag = state.etag, !etag.isEmpty, state.latestRelease != nil {
            request.setValue(etag, forHTTPHeaderField: "If-None-Match")
        }

        let (data, http) = try performDataRequest(request)
        let now = Date()
        state.lastCheckedAt = now
        state.lastError = nil

        switch http.statusCode {
        case 304:
            storage.appendLog("Check 304 Not Modified (cached latest: \(state.latestRelease?.version ?? "none"))")
            try storage.saveState(state)
            if let avail = state.availableRelease(
                currentVersion: currentVersion, includeSkipped: force, skippedVersion: config.skippedVersion) {
                return .updateAvailable(avail)
            }
            return .upToDate(current: currentVersion.normalized, latest: state.latestRelease?.version)

        case 401 where usesEdgeChannel, 404 where usesEdgeChannel:
            state.lastError = GitHubSignIn.help
            storage.appendLog("Check \(http.statusCode): this GitHub account can't see the Edge Controls releases")
            try? storage.saveState(state)
            throw UpdateError(GitHubSignIn.help)

        case 404:
            state.latestRelease = nil
            state.etag = nil
            storage.appendLog("Check 404: no published releases found at \(apiURL.absoluteString)")
            try storage.saveState(state)
            return .noReleases

        case 403, 429:
            let remaining = http.value(forHTTPHeaderField: "X-RateLimit-Remaining")
            let resetStr = http.value(forHTTPHeaderField: "X-RateLimit-Reset")
            let msg: String
            if remaining == "0" || http.statusCode == 429 {
                if let resetSec = resetStr.flatMap(Double.init) {
                    let mins = max(1, Int(ceil((resetSec - Date().timeIntervalSince1970) / 60)))
                    msg = "GitHub API rate limit reached. Try again in about \(mins) minute\(mins == 1 ? "" : "s")."
                } else {
                    msg = "GitHub API rate limit reached. Try again later."
                }
            } else {
                msg = "GitHub returned HTTP \(http.statusCode) when checking for updates."
            }
            state.lastError = msg
            storage.appendLog("Check error: \(msg)")
            try? storage.saveState(state)
            throw UpdateError(msg)

        case 200:
            let found = usesEdgeChannel ? try GitHubReleaseParser.parseEdgeList(data)
                : try GitHubReleaseParser.parse(data, includesEdgeControls: includesEdgeControls)
            guard let release = found else {
                state.latestRelease = nil
                state.etag = nil
                storage.appendLog("Check 200: no Key Stats release in the Edge Controls channel")
                try storage.saveState(state)
                return .noReleases
            }
            if state.stagedVersion != release.version || state.latestRelease?.assetURL != release.assetURL ||
                (release.expectedSHA256 != nil && state.stagedSHA256 != release.expectedSHA256) {
                cleanupStagedArtifacts(from: &state)
            }
            state.latestRelease = release
            state.etag = http.value(forHTTPHeaderField: "ETag")
            try storage.saveState(state)
            storage.appendLog("Check 200: latest=\(release.version) current=\(currentVersion.normalized)")

            if let avail = state.availableRelease(
                currentVersion: currentVersion, includeSkipped: force, skippedVersion: config.skippedVersion) {
                return .updateAvailable(avail)
            }
            return .upToDate(current: currentVersion.normalized, latest: release.version)

        default:
            let msg = "GitHub returned HTTP \(http.statusCode) while checking for updates."
            state.lastError = msg
            storage.appendLog("Check error: \(msg)")
            try? storage.saveState(state)
            throw UpdateError(msg)
        }
    }

    // MARK: Download, Verify & Stage

    func downloadAndVerify(
        release: ReleaseInfo,
        progress: ((Int64, Int64) -> Void)? = nil
    ) throws -> StagedUpdate {
        guard let targetVer = release.semVer, targetVer > currentVersion else {
            throw UpdateError("Release \(release.version) is not newer than installed version \(currentVersion.normalized).")
        }
        guard let assetURL = URL(string: release.assetURL),
              UpdaterSecurity.isAllowedDownloadURL(assetURL, allowLocalhost: allowLocalhost)
        else {
            throw UpdateError("Refused untrusted download URL for \(release.assetName).")
        }

        // Reuse already-staged bundle only if the zip still matches its checksum and the bundle passes full verification.
        let existingState = storage.loadState()
        if existingState.stagedVersion == release.version,
           let zipPath = existingState.stagedZipPath,
           let bundlePath = existingState.stagedBundlePath,
           let cachedSHA = existingState.stagedSHA256,
           (release.expectedSHA256 == nil || release.expectedSHA256 == cachedSHA),
           FileManager.default.fileExists(atPath: bundlePath),
           FileManager.default.fileExists(atPath: zipPath)
        {
            let zipURL = URL(fileURLWithPath: zipPath)
            let bundleURL = URL(fileURLWithPath: bundlePath)
            if (try? UpdaterSecurity.sha256(fileURL: zipURL)) == cachedSHA,
               let verified = try? verifyExtractedBundle(bundleURL: bundleURL, expectedVersion: targetVer)
            {
                storage.appendLog("Reusing verified staged bundle for \(release.version)")
                return StagedUpdate(
                    release: release,
                    zipURL: zipURL,
                    bundleURL: bundleURL,
                    stagingRootURL: bundleURL.deletingLastPathComponent().deletingLastPathComponent(),
                    sha256: cachedSHA,
                    signingCompatibility: verified.0,
                    signingNotice: verified.1
                )
            }
        }

        // Resolve optional checksum asset if present.
        var fileSHA: String?
        if let checksumURLStr = release.checksumAssetURL,
           let checksumURL = URL(string: checksumURLStr),
           UpdaterSecurity.isAllowedDownloadURL(checksumURL, allowLocalhost: allowLocalhost)
        {
            var req = URLRequest(url: checksumURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
            try prepare(&req, asset: true)
            let (data, http) = try performDataRequest(req)
            if http.statusCode == 200, Int64(data.count) <= UpdaterSecurity.maxChecksumBytes {
                let text = String(decoding: data, as: UTF8.self)
                fileSHA = UpdaterSecurity.parseChecksumFile(text, forAsset: release.assetName)
            }
        }

        if let apiSHA = release.expectedSHA256, let fileSHA, apiSHA != fileSHA {
            throw UpdateError("SHA-256 mismatch between GitHub release digest and checksum file.")
        }
        let expectedSHA = release.expectedSHA256 ?? fileSHA

        try storage.ensureDirectories()
        let stageRoot = storage.stagingURL.appendingPathComponent("\(release.version)-\(UUID().uuidString)", isDirectory: true)
        let extractDir = stageRoot.appendingPathComponent("extract", isDirectory: true)
        try FileManager.default.createDirectory(at: extractDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])

        var succeeded = false
        defer {
            if !succeeded {
                try? FileManager.default.removeItem(at: stageRoot)
            }
        }

        storage.appendLog("Downloading \(release.assetName) from \(assetURL.absoluteString)")
        let downloadedTemp = try performDownload(url: assetURL, progress: progress)
        let stagedZip = stageRoot.appendingPathComponent(release.assetName)
        do {
            try FileManager.default.moveItem(at: downloadedTemp, to: stagedZip)
        } catch {
            try? FileManager.default.removeItem(at: downloadedTemp)
            throw error
        }

        let actualSHA = try UpdaterSecurity.sha256(fileURL: stagedZip)
        if let expectedSHA {
            guard actualSHA == expectedSHA else {
                throw UpdateError("SHA-256 verification failed for \(release.assetName). Expected \(expectedSHA.prefix(12))..., got \(actualSHA.prefix(12))....")
            }
            storage.appendLog("Verified SHA-256 \(actualSHA) for \(release.assetName)")
        } else {
            storage.appendLog("Computed SHA-256 \(actualSHA) for \(release.assetName) (no published checksum)")
        }

        let dittoResult = try UpdaterTools.run("/usr/bin/ditto", arguments: ["-x", "-k", stagedZip.path, extractDir.path])
        guard dittoResult.status == 0 else {
            let detail = dittoResult.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            throw UpdateError("Could not extract update archive: \(detail)")
        }

        let appURL = try locateExtractedApp(in: extractDir)
        let (compatibility, notice): (SigningCompatibility, String?)
        do {
            (compatibility, notice) = try verifyExtractedBundle(bundleURL: appURL, expectedVersion: targetVer)
        } catch let mismatch as EdgeControlsMismatch {
            var state = storage.loadState()
            state.incompatiblePackage = IncompatiblePackage(
                version: release.version, requiresEdgeControls: mismatch.required, sha256: actualSHA,
                assetURL: release.assetURL, assetSize: release.assetSize, etag: state.etag
            )
            try storage.saveState(state)
            throw mismatch
        }
        guard compatibility != .incompatible else {
            throw UpdateError(notice ?? "The downloaded update has an incompatible code signature.")
        }

        var state = storage.loadState()
        cleanupStagedArtifacts(from: &state, keeping: stageRoot)
        if state.incompatiblePackage?.requiresEdgeControls == includesEdgeControls {
            state.incompatiblePackage = nil
        }
        state.stagedVersion = release.version
        state.stagedZipPath = stagedZip.path
        state.stagedBundlePath = appURL.path
        state.stagedSHA256 = actualSHA
        state.signingCompatibility = compatibility
        state.signingNotice = notice
        state.lastError = nil
        try storage.saveState(state)

        succeeded = true
        storage.appendLog("Staged verified Key Stats \(release.version) at \(appURL.path) (signing: \(compatibility.rawValue))")
        return StagedUpdate(
            release: release,
            zipURL: stagedZip,
            bundleURL: appURL,
            stagingRootURL: stageRoot,
            sha256: actualSHA,
            signingCompatibility: compatibility,
            signingNotice: notice
        )
    }

    func locateExtractedApp(in extractDir: URL) throws -> URL {
        let fm = FileManager.default
        let canonicalExtract = extractDir.resolvingSymlinksInPath().standardizedFileURL.path
        let prefix = canonicalExtract.hasSuffix("/") ? canonicalExtract : canonicalExtract + "/"

        func validateCandidate(_ candidate: URL) -> URL? {
            guard candidate.lastPathComponent == "Key Stats.app" else { return nil }
            let vals = try? candidate.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard vals?.isDirectory == true, vals?.isSymbolicLink != true else { return nil }
            let resolved = candidate.resolvingSymlinksInPath().standardizedFileURL.path
            guard resolved.hasPrefix(prefix) else { return nil }
            return candidate
        }

        let direct = extractDir.appendingPathComponent("Key Stats.app", isDirectory: true)
        if let valid = validateCandidate(direct) { return valid }

        // Check one subdirectory level deep (ignoring __MACOSX).
        let topItems = (try? fm.contentsOfDirectory(at: extractDir, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey])) ?? []
        for item in topItems where item.lastPathComponent != "__MACOSX" {
            let vals = try? item.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard vals?.isDirectory == true, vals?.isSymbolicLink != true else { continue }
            let nested = item.appendingPathComponent("Key Stats.app", isDirectory: true)
            if let valid = validateCandidate(nested) { return valid }
        }
        throw UpdateError("The downloaded archive does not contain Key Stats.app.")
    }

    func verifyExtractedBundle(bundleURL: URL, expectedVersion: SemVer) throws -> (SigningCompatibility, String?) {
        try UpdaterSecurity.verifyNoEscapingSymlinks(in: bundleURL)

        let infoURL = bundleURL.appendingPathComponent("Contents/Info.plist")
        let plist = try UpdaterTools.readPlist(infoURL)

        guard let bid = plist["CFBundleIdentifier"] as? String, bid == bundleIdentifier else {
            throw UpdateError("Update bundle identifier mismatch.")
        }
        guard let execName = plist["CFBundleExecutable"] as? String, execName == "KeyStats" else {
            throw UpdateError("Update executable name mismatch.")
        }
        guard let verStr = plist["CFBundleShortVersionString"] as? String, let bundleVer = SemVer(verStr) else {
            throw UpdateError("Update bundle is missing a valid CFBundleShortVersionString.")
        }
        guard bundleVer > currentVersion else {
            throw UpdateError("Refusing downgrade: update bundle version \(bundleVer.normalized) is not newer than \(currentVersion.normalized).")
        }
        guard bundleVer == expectedVersion else {
            throw UpdateError("Update bundle version \(bundleVer.normalized) does not match release tag \(expectedVersion.normalized).")
        }
        if let minOS = plist["LSMinimumSystemVersion"] as? String, !minOS.isEmpty {
            guard SemVer.currentOSMatches(minimumSystemVersion: minOS) else {
                throw UpdateError("Key Stats \(bundleVer.normalized) requires macOS \(minOS) or later.")
            }
        }

        let daemonExec = bundleURL.appendingPathComponent("Contents/MacOS/KeyStats")
        guard access(daemonExec.path, X_OK) == 0, UpdaterSecurity.isArm64MachO(fileURL: daemonExec) else {
            throw UpdateError("Update daemon binary is missing or not a valid arm64 executable.")
        }

        let helperBundle = bundleURL.appendingPathComponent("Contents/Helpers/Key Stats Dashboard.app", isDirectory: true)
        let helperPlist = try UpdaterTools.readPlist(helperBundle.appendingPathComponent("Contents/Info.plist"))
        guard let helperID = helperPlist["CFBundleIdentifier"] as? String,
              helperID == bundleIdentifier + ".dashboard"
        else {
            throw UpdateError("Update dashboard helper bundle identifier mismatch.")
        }
        let helperExec = helperBundle.appendingPathComponent("Contents/MacOS/KeyStatsDashboard")
        guard access(helperExec.path, X_OK) == 0, UpdaterSecurity.isArm64MachO(fileURL: helperExec) else {
            throw UpdateError("Update dashboard binary is missing or not a valid arm64 executable.")
        }

        try UpdaterTools.verifyCodeSignature(bundleURL: bundleURL)

        // Only remember a feature mismatch from a verified archive. A broken
        // signature or a transient download failure must remain retryable.
        let currentInfo = try UpdaterTools.readPlist(appBundleURL.appendingPathComponent("Contents/Info.plist"))
        let required = currentInfo["KSIncludesEdgeControls"] as? Bool == true
        if required != (plist["KSIncludesEdgeControls"] as? Bool == true) {
            throw EdgeControlsMismatch(required: required)
        }
        let currentSigning = UpdaterTools.inspectCodeSigning(bundleURL: appBundleURL)
        let candidateSigning = UpdaterTools.inspectCodeSigning(bundleURL: bundleURL)
        return CodeSigningInfo.compatibility(from: currentSigning, to: candidateSigning)
    }

    // MARK: Detached Install Launcher

    func launchDetachedInstall(
        staged: StagedUpdate,
        relaunchBackground: Bool,
        allowConfirmationSigning: Bool,
        expectedDaemonPID: Int32? = nil,
        checkID: UUID? = nil,
        relaunchArgs: [String]? = nil
    ) throws {
        if isAppTranslocated {
            throw UpdateError("Move Key Stats to Applications before installing updates.")
        }
        guard isTargetWritable else {
            throw UpdateError("Key Stats at \(appBundleURL.path) is not writable. Update it manually or move it to ~/Applications.")
        }
        if staged.signingCompatibility == .incompatible {
            throw UpdateError(staged.signingNotice ?? "Incompatible update code signature.")
        }
        if staged.signingCompatibility == .requiresConfirmation && !allowConfirmationSigning {
            throw UpdateError(staged.signingNotice ?? "Manual confirmation is required to install this update.")
        }

        let updaterSource = appBundleURL.appendingPathComponent("Contents/Helpers/KeyStatsUpdater")
        guard access(updaterSource.path, X_OK) == 0 else {
            throw UpdateError("Updater helper executable is missing from \(appBundleURL.path).")
        }

        let runnerID = checkID ?? UUID()
        let runnerDir = storage.stagingURL.appendingPathComponent("apply-\(runnerID.uuidString)", isDirectory: true)
        try storage.ensureDirectories()
        // A pre-existing runner directory might contain a stale approval.
        try FileManager.default.createDirectory(at: runnerDir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        var launched = false
        defer { if !launched { try? FileManager.default.removeItem(at: runnerDir) } }

        let copiedUpdater = runnerDir.appendingPathComponent("KeyStatsUpdater")
        let dittoCopy = try UpdaterTools.run("/usr/bin/ditto", arguments: [updaterSource.path, copiedUpdater.path])
        guard dittoCopy.status == 0, access(copiedUpdater.path, X_OK) == 0 else {
            throw UpdateError("Could not prepare standalone updater helper.")
        }

        let plan = UpdateApplyPlan(
            targetAppPath: appBundleURL.path,
            stagedAppPath: staged.bundleURL.path,
            expectedVersion: staged.release.version,
            previousVersion: currentVersion.normalized,
            targetBundleID: bundleIdentifier,
            expectedDaemonPID: expectedDaemonPID,
            automaticQuit: expectedDaemonPID == nil ? nil : (checkID == nil ? .waitForExit : .waitForApproval),
            relaunchBackground: relaunchBackground,
            allowConfirmationSigning: allowConfirmationSigning,
            updatesDirPath: storage.directory.path,
            backupsDirPath: storage.backupsDirectory.path,
            stagingRootToClean: staged.stagingRootURL.path,
            relaunchArgs: relaunchArgs
        )
        let planURL = runnerDir.appendingPathComponent("plan.json")
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try enc.encode(plan).write(to: planURL, options: .atomic)

        try spawnDetached(executable: copiedUpdater.path, arguments: ["--apply", planURL.path], logURL: storage.logURL)
        launched = true
        storage.appendLog("Launched detached updater for \(staged.release.version) (plan: \(planURL.path))")
    }

    private func spawnDetached(executable: String, arguments: [String], logURL: URL) throws {
        let logFd = Darwin.open(logURL.path, O_CREAT | O_WRONLY | O_APPEND, 0o600)
        let devNull = Darwin.open("/dev/null", O_RDONLY)
        defer {
            if logFd >= 0 { Darwin.close(logFd) }
            if devNull >= 0 { Darwin.close(devNull) }
        }

        var actions: posix_spawn_file_actions_t?
        var attr: posix_spawnattr_t?
        guard posix_spawn_file_actions_init(&actions) == 0 else {
            throw UpdateError("Could not initialize updater spawn actions.")
        }
        defer { posix_spawn_file_actions_destroy(&actions) }
        guard posix_spawnattr_init(&attr) == 0 else {
            throw UpdateError("Could not initialize updater spawn attributes.")
        }
        defer { posix_spawnattr_destroy(&attr) }

        let flags = Int16(POSIX_SPAWN_SETSID)
        _ = posix_spawnattr_setflags(&attr, flags)
        if devNull >= 0 {
            _ = posix_spawn_file_actions_adddup2(&actions, devNull, STDIN_FILENO)
        }
        if logFd >= 0 {
            _ = posix_spawn_file_actions_adddup2(&actions, logFd, STDOUT_FILENO)
            _ = posix_spawn_file_actions_adddup2(&actions, logFd, STDERR_FILENO)
        }

        let allArgs = [executable] + arguments
        var cArgs: [UnsafeMutablePointer<CChar>?] = allArgs.map { strdup($0) }
        cArgs.append(nil)
        defer { for ptr in cArgs { free(ptr) } }

        var pid: pid_t = 0
        let rc = posix_spawn(&pid, executable, &actions, &attr, &cArgs, environ)
        guard rc == 0, pid > 0 else {
            throw UpdateError("Failed to launch detached updater (errno \(rc)).")
        }
    }

    // MARK: Atomic Apply & Rollback (Runs inside detached KeyStatsUpdater --apply)

    static func applyPlan(at planURL: URL) throws {
        let data = try Data(contentsOf: planURL)
        let plan = try JSONDecoder().decode(UpdateApplyPlan.self, from: data)
        let storage = UpdateStorage(
            directory: URL(fileURLWithPath: plan.updatesDirPath, isDirectory: true),
            backupsDirectory: URL(fileURLWithPath: plan.backupsDirPath, isDirectory: true)
        )
        let runnerDir = planURL.deletingLastPathComponent()
        defer {
            // Remove temporary runner dir (safe on POSIX even while executable runs).
            if runnerDir.lastPathComponent.hasPrefix("apply-") {
                try? FileManager.default.removeItem(at: runnerDir)
            }
        }

        // The dashboard may have opened while the check was in flight, or a
        // failed save may have vetoed quit. Wait without holding the update
        // lock, making a backup, or sending another termination request.
        if let automaticQuit = plan.automaticQuit {
            guard let pid = plan.expectedDaemonPID, pid > 0, waitForPIDExit(pid, timeout: 15) else {
                storage.appendLog("Deferred automatic update: the menu did not exit.")
                return
            }
            let approval = runnerDir.appendingPathComponent("approved")
            if automaticQuit == .waitForApproval && !FileManager.default.fileExists(atPath: approval.path) {
                storage.appendLog("Deferred automatic update: the menu did not approve this check.")
                return
            }
        }

        storage.appendLog("Apply started: \(plan.previousVersion) -> \(plan.expectedVersion) at \(plan.targetAppPath)")
        try storage.withLock {
            let fm = FileManager.default
            let targetURL = URL(fileURLWithPath: plan.targetAppPath, isDirectory: true).standardizedFileURL
            let stagedURL = URL(fileURLWithPath: plan.stagedAppPath, isDirectory: true).standardizedFileURL
            let targetParent = targetURL.deletingLastPathComponent()

            func recordFailure(_ message: String, markFailedVersion: Bool = false) {
                storage.appendLog("Apply failed: \(message)")
                var st = storage.loadState()
                st.lastError = message
                if markFailedVersion {
                    st.failedVersion = plan.expectedVersion
                    st.stagedVersion = nil
                    st.stagedZipPath = nil
                    st.stagedBundlePath = nil
                }
                try? storage.saveState(st)
            }

            guard !targetURL.path.contains("/AppTranslocation/") else {
                let msg = "Cannot update an App Translocated bundle."
                recordFailure(msg)
                throw UpdateError(msg)
            }
            guard fm.fileExists(atPath: targetURL.path) else {
                let msg = "Target app bundle does not exist at \(targetURL.path)."
                recordFailure(msg)
                throw UpdateError(msg)
            }
            guard access(targetParent.path, W_OK) == 0 else {
                let msg = "Destination directory \(targetParent.path) is not writable."
                recordFailure(msg)
                throw UpdateError(msg)
            }
            guard let expectedVer = SemVer(plan.expectedVersion) else {
                let msg = "Invalid expected version \(plan.expectedVersion)."
                recordFailure(msg)
                throw UpdateError(msg)
            }

            // Re-verify staged bundle right before swapping.
            do {
                let engine = try UpdaterEngine(
                    appBundleURL: targetURL, storage: storage,
                    apiURL: URL(string: "https://api.github.com/repos/\(defaultRepository)/releases/latest"),
                    bundleIdentifierOverride: plan.targetBundleID
                )
                let (compat, notice) = try engine.verifyExtractedBundle(bundleURL: stagedURL, expectedVersion: expectedVer)
                if compat == .incompatible || (compat == .requiresConfirmation && !plan.allowConfirmationSigning) {
                    throw UpdateError(notice ?? "Code signing check failed during apply.")
                }
            } catch {
                recordFailure(error.localizedDescription)
                throw error
            }

            // Stage on the exact same filesystem/directory as targetApp so rename() is atomic.
            let sameFSStage = targetParent.appendingPathComponent(".KeyStats-update.\(UUID().uuidString)", isDirectory: true)
            let stagedCopy = sameFSStage.appendingPathComponent("Key Stats.app", isDirectory: true)
            let previousSlot = sameFSStage.appendingPathComponent("previous.app", isDirectory: true)
            let failedSlot = sameFSStage.appendingPathComponent("failed.app", isDirectory: true)

            do {
                try fm.createDirectory(at: sameFSStage, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                let copyRes = try UpdaterTools.run("/usr/bin/ditto", arguments: [stagedURL.path, stagedCopy.path])
                guard copyRes.status == 0 else {
                    throw UpdateError("Could not copy staged app into \(sameFSStage.path): \(copyRes.stderr)")
                }
                try UpdaterTools.verifyCodeSignature(bundleURL: stagedCopy)
            } catch {
                try? fm.removeItem(at: sameFSStage)
                recordFailure(error.localizedDescription)
                throw error
            }

            // Back up existing app bundle before requesting quit.
            do {
                try fm.createDirectory(at: storage.backupsDirectory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                let stamp = backupTimestamp()
                let backupZip = storage.backupsDirectory.appendingPathComponent("KeyStats-\(plan.previousVersion)-\(stamp).zip")
                let bakRes = try UpdaterTools.run("/usr/bin/ditto", arguments: ["-c", "-k", "--keepParent", targetURL.path, backupZip.path])
                if bakRes.status == 0 {
                    storage.appendLog("Backed up previous app to \(backupZip.path)")
                    pruneOldBackups(in: storage.backupsDirectory, keep: 5)
                } else {
                    storage.appendLog("Warning: backup creation returned \(bakRes.status): \(bakRes.stderr)")
                }
            } catch {
                storage.appendLog("Warning: could not create backup: \(error.localizedDescription)")
            }

            // A newly opened instance or remaining dashboard must also veto the swap.
            if plan.automaticQuit != nil {
                guard waitForAppExit(targetURL: targetURL, timeout: 0) else {
                    try? fm.removeItem(at: sameFSStage)
                    storage.appendLog("Deferred automatic update: Key Stats is still running.")
                    return
                }
            } else {
                requestCleanTermination(targetURL: targetURL, bundleID: plan.targetBundleID, expectedPID: plan.expectedDaemonPID)
                guard waitForAppExit(targetURL: targetURL, timeout: 15) else {
                    try? fm.removeItem(at: sameFSStage)
                    let msg = "The previous instance of Key Stats did not quit cleanly (unsaved data may be retrying). Update cancelled."
                    recordFailure(msg)
                    throw UpdateError(msg)
                }
            }

            // Perform atomic swap.
            do {
                try fm.moveItem(at: targetURL, to: previousSlot)
            } catch {
                try? fm.removeItem(at: sameFSStage)
                let msg = "Could not move existing app out of the way: \(error.localizedDescription)"
                recordFailure(msg)
                throw error
            }

            var swapped = false
            do {
                try fm.moveItem(at: stagedCopy, to: targetURL)
                swapped = true
                try UpdaterTools.verifyCodeSignature(bundleURL: targetURL)
                try launchApp(targetURL: targetURL, background: plan.relaunchBackground, extraArgs: plan.relaunchArgs)
                guard verifyAppAlive(targetURL: targetURL, launchTimeout: 6.0, stabilityDelay: 1.5) else {
                    throw UpdateError("Updated Key Stats \(plan.expectedVersion) did not stay running after launch.")
                }
            } catch {
                // Rollback automatically!
                storage.appendLog("Swap/launch failed (\(error.localizedDescription)); rolling back to \(plan.previousVersion)")
                // Terminate any half-started failed instance before moving it.
                requestCleanTermination(targetURL: targetURL, bundleID: plan.targetBundleID, expectedPID: nil)
                guard waitForAppExit(targetURL: targetURL, timeout: 3.0) else {
                    let msg = "Rollback cancelled because Key Stats did not quit cleanly. The previous app is at \(previousSlot.path)."
                    recordFailure(msg, markFailedVersion: true)
                    throw UpdateError(msg)
                }
                if swapped && fm.fileExists(atPath: targetURL.path) {
                    try? fm.moveItem(at: targetURL, to: failedSlot)
                }
                if fm.fileExists(atPath: previousSlot.path) {
                    try? fm.moveItem(at: previousSlot, to: targetURL)
                    try? launchApp(targetURL: targetURL, background: true, extraArgs: plan.relaunchArgs)
                }
                try? fm.removeItem(at: sameFSStage)
                recordFailure("Update to \(plan.expectedVersion) failed and was rolled back: \(error.localizedDescription)", markFailedVersion: true)
                throw error
            }

            // Success: update state and clean up staging artifacts.
            var state = storage.loadState()
            state.stagedVersion = nil
            state.stagedZipPath = nil
            state.stagedBundlePath = nil
            state.stagedSHA256 = nil
            state.signingCompatibility = nil
            state.signingNotice = nil
            state.lastError = nil
            state.failedVersion = nil
            state.lastInstalledVersion = plan.expectedVersion
            state.lastUpdatedAt = Date()
            try? storage.saveState(state)

            try? fm.removeItem(at: sameFSStage)
            if let rootToClean = plan.stagingRootToClean, !rootToClean.isEmpty {
                try? fm.removeItem(atPath: rootToClean)
            }
            storage.appendLog("Successfully updated Key Stats to \(plan.expectedVersion)")
        }
    }

    // MARK: Private Network & Process Helpers

    private func performDataRequest(_ request: URLRequest) throws -> (Data, HTTPURLResponse) {
        let delegate = PinnedSessionDelegate(allowLocalhost: allowLocalhost)
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 25
        config.timeoutIntervalForResource = 45
        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }

        let sem = DispatchSemaphore(value: 0)
        var result: Result<(Data, HTTPURLResponse), Error>!
        let task = session.dataTask(with: request) { data, response, error in
            if let blocked = delegate.blockedRedirectURL {
                result = .failure(UpdateError("Blocked redirect to untrusted URL: \(blocked)"))
            } else if let error {
                result = .failure(UpdateError(error.localizedDescription))
            } else if let http = response as? HTTPURLResponse {
                result = .success((data ?? Data(), http))
            } else {
                result = .failure(UpdateError("Unexpected non-HTTP response."))
            }
            sem.signal()
        }
        task.resume()
        if sem.wait(timeout: .now() + 50) == .timedOut {
            task.cancel()
            throw UpdateError("Timed out contacting GitHub.")
        }
        return try result.get()
    }

    private func performDownload(url: URL, progress: ((Int64, Int64) -> Void)?) throws -> URL {
        let delegate = PinnedSessionDelegate(allowLocalhost: allowLocalhost)
        delegate.onProgress = progress
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 300
        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }

        let sem = DispatchSemaphore(value: 0)
        var result: Result<URL, Error>!
        delegate.onDownloadComplete = { res in
            result = res
            sem.signal()
        }

        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        try prepare(&request, asset: true)
        let task = session.downloadTask(with: request)
        task.resume()
        if sem.wait(timeout: .now() + 310) == .timedOut {
            task.cancel()
            throw UpdateError("Timed out downloading update archive.")
        }
        return try result.get()
    }

    private func cleanupStagedArtifacts(from state: inout UpdateState, keeping: URL? = nil) {
        let fm = FileManager.default
        if let oldBundle = state.stagedBundlePath {
            let oldRoot = URL(fileURLWithPath: oldBundle).deletingLastPathComponent().deletingLastPathComponent()
            if oldRoot.standardizedFileURL.path.hasPrefix(storage.stagingURL.standardizedFileURL.path),
               oldRoot.standardizedFileURL != keeping?.standardizedFileURL
            {
                try? fm.removeItem(at: oldRoot)
            }
        }
        state.stagedVersion = nil
        state.stagedZipPath = nil
        state.stagedBundlePath = nil
        state.stagedSHA256 = nil
        state.signingCompatibility = nil
        state.signingNotice = nil
    }

    private static func requestCleanTermination(targetURL: URL, bundleID: String, expectedPID: Int32?) {
        let canonicalTarget = targetURL.resolvingSymlinksInPath().standardizedFileURL.path
        var terminatedAny = false
        for app in NSRunningApplication.runningApplications(withBundleIdentifier: bundleID) {
            if let path = app.bundleURL?.resolvingSymlinksInPath().standardizedFileURL.path,
               path == canonicalTarget
            {
                _ = app.terminate()
                terminatedAny = true
            }
        }
        if !terminatedAny, let pid = expectedPID, pid > 0,
           let app = NSRunningApplication(processIdentifier: pid),
           app.bundleURL?.resolvingSymlinksInPath().standardizedFileURL.path == canonicalTarget {
            _ = app.terminate()
        }
    }

    private static func waitForPIDExit(_ pid: pid_t, timeout: TimeInterval) -> Bool {
        let deadline = DispatchTime.now() + timeout
        repeat {
            // Signal zero tests for existence without asking the process to quit.
            // Only ESRCH proves absence, even when proc_pidpath is inaccessible.
            if kill(pid, 0) == -1 && errno == ESRCH { return true }
            if DispatchTime.now() >= deadline { return false }
            usleep(100_000)
        } while true
    }

    private static func waitForAppExit(targetURL: URL, timeout: TimeInterval) -> Bool {
        let deadline = DispatchTime.now() + timeout
        repeat {
            if (try? UpdaterTools.runningPIDs(insideApp: targetURL).isEmpty) == true { return true }
            if DispatchTime.now() >= deadline { return false }
            usleep(100_000)
        } while true
    }

    private static func launchApp(targetURL: URL, background: Bool, extraArgs: [String]?) throws {
        let env = ProcessInfo.processInfo.environment
        if env["KEYSTATS_UPDATE_DIRECT_LAUNCH"] == "1" {
            let execPath = targetURL.appendingPathComponent("Contents/MacOS/KeyStats").path
            var passArgs = [execPath]
            if background { passArgs.append("--background") }
            if let extraArgs { passArgs.append(contentsOf: extraArgs) }
            let devNull = Darwin.open("/dev/null", O_RDWR)
            defer { if devNull >= 0 { Darwin.close(devNull) } }
            var actions: posix_spawn_file_actions_t?
            var attr: posix_spawnattr_t?
            guard posix_spawn_file_actions_init(&actions) == 0 else {
                throw UpdateError("Could not initialize launch actions.")
            }
            defer { posix_spawn_file_actions_destroy(&actions) }
            guard posix_spawnattr_init(&attr) == 0 else {
                throw UpdateError("Could not initialize launch attributes.")
            }
            defer { posix_spawnattr_destroy(&attr) }
            _ = posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_SETSID))
            if devNull >= 0 {
                _ = posix_spawn_file_actions_adddup2(&actions, devNull, STDIN_FILENO)
                _ = posix_spawn_file_actions_adddup2(&actions, devNull, STDOUT_FILENO)
                _ = posix_spawn_file_actions_adddup2(&actions, devNull, STDERR_FILENO)
            }
            var cArgs: [UnsafeMutablePointer<CChar>?] = passArgs.map { strdup($0) }
            cArgs.append(nil)
            defer { for ptr in cArgs { free(ptr) } }
            var pid: pid_t = 0
            let rc = posix_spawn(&pid, execPath, &actions, &attr, &cArgs, environ)
            guard rc == 0, pid > 0 else {
                throw UpdateError("Could not directly launch updated app (errno \(rc)).")
            }
            return
        }

        var args = ["-n"]
        if background { args.append("-g") }
        // Forward test-isolation environment variables when running under an isolated test home.
        let forwardKeys = [
            "CFFIXED_USER_HOME",
            "KEYSTATS_UPDATE_DIR",
            "KEYSTATS_BACKUP_DIR",
            "KEYSTATS_UPDATE_API_URL",
            "KEYSTATS_UPDATE_ALLOW_NONPROD",
            "KEYSTATS_UPDATE_INITIAL_DELAY",
            "KEYSTATS_UPDATE_POLL_INTERVAL",
        ]
        var forwardedAny = false
        for key in forwardKeys {
            if let val = env[key], !val.isEmpty {
                args.append("--env")
                args.append("\(key)=\(val)")
                forwardedAny = true
            }
        }
        if forwardedAny, let home = env["HOME"], !home.isEmpty {
            args.append("--env")
            args.append("HOME=\(home)")
        }
        args.append(targetURL.path)
        var passArgs = [String]()
        if background { passArgs.append("--background") }
        if let extraArgs { passArgs.append(contentsOf: extraArgs) }
        if !passArgs.isEmpty {
            args.append("--args")
            args.append(contentsOf: passArgs)
        }
        let res = try UpdaterTools.run("/usr/bin/open", arguments: args, timeout: 15)
        guard res.status == 0 else {
            let detail = res.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            throw UpdateError("Could not launch updated app: \(detail.isEmpty ? "exit \(res.status)" : detail)")
        }
    }

    private static func verifyAppAlive(targetURL: URL, launchTimeout: TimeInterval, stabilityDelay: TimeInterval) -> Bool {
        let daemonSubpath = "Contents/MacOS/KeyStats"
        let deadline = Date().addingTimeInterval(launchTimeout)
        var detectedPIDs = [pid_t]()
        while Date() < deadline {
            detectedPIDs = (try? UpdaterTools.runningPIDs(insideApp: targetURL, executableSubpath: daemonSubpath)) ?? []
            if !detectedPIDs.isEmpty { break }
            usleep(100_000)
        }
        guard !detectedPIDs.isEmpty else { return false }

        // Confirm the relaunched daemon stays healthy (does not crash immediately on launch).
        usleep(useconds_t(stabilityDelay * 1_000_000))
        let stillRunning = (try? UpdaterTools.runningPIDs(insideApp: targetURL, executableSubpath: daemonSubpath)) ?? []
        return stillRunning.contains(where: { detectedPIDs.contains($0) })
    }

    private static func backupTimestamp() -> String {
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.dateFormat = "yyyyMMdd-HHmmss"
        return df.string(from: Date())
    }

    private static func pruneOldBackups(in dir: URL, keep: Int) {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(
            at: dir, includingPropertiesForKeys: [.contentModificationDateKey], options: [.skipsHiddenFiles]
        ) else { return }
        let zips = items.filter { $0.lastPathComponent.hasPrefix("KeyStats-") && $0.pathExtension == "zip" }
        guard zips.count > keep else { return }
        let sorted = zips.sorted { a, b in
            let da = (try? a.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            let db = (try? b.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return da > db
        }
        for stale in sorted.dropFirst(keep) {
            try? fm.removeItem(at: stale)
        }
    }
}
