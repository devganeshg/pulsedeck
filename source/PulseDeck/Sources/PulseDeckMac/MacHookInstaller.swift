import Foundation
import Darwin
import CryptoKit
import Security
import PulseDeckCore

/// Explicit preview/confirm transactions. The sidecar lock coordinates PulseDeck only:
/// Claude and other editors do not participate. A final byte re-read narrows, but cannot
/// eliminate, the external-writer race between comparison and atomic rename.
public final class HookInstaller {
    public enum Status: String {
        case installed = "Installed (eight hooks and verified helper)"
        case notInstalled = "Not installed"
        case needsRepair = "Incomplete installation — preview repair"
        case blocked = "Managed Claude configuration detected; changes refused"
        case unavailable = "Settings or helper unavailable; preview for details"
    }
    public enum Failure: Error, LocalizedError {
        case unsafePath, drift, invalidPreview, missingHelper, unownedHelper, managed, busy, tooLarge
        public var errorDescription: String? {
            switch self {
            case .unsafePath: return "Unsafe ownership, permissions, symlink, hard link, or file type. Nothing was authorized to bypass this check."
            case .drift: return "Settings or helper changed after preview. Review a new preview before confirming."
            case .invalidPreview: return "This preview belongs to a different installer. Review a new preview."
            case .missingHelper: return "No trusted executable \(ProductIdentity.helperName) was found beside the development app or in Contents/Helpers."
            case .unownedHelper: return "An unrecognized helper already exists. \(ProductIdentity.appName) will not overwrite it."
            case .managed: return Status.blocked.rawValue
            case .busy: return "Another \(ProductIdentity.appName) settings operation is in progress. Try again."
            case .tooLarge: return "Settings or helper exceeds the safe preview size limit."
            }
        }
    }
    /// Sensitive bytes are retained only in memory for the local confirmation UI. Never log
    /// this value or serialize it to diagnostics. There is deliberately no public initializer.
    public struct Preview: Identifiable {
        public let id = UUID()
        public let operation: HookConfiguration.Operation
        public let originalBytes: Data?
        public var originalExists: Bool { originalBytes != nil }
        public let proposedBytes: Data?
        public let isNoOp: Bool
        public let summary: String
        fileprivate let issuer: UUID
        fileprivate let source: Data?
        fileprivate let helper: Data?
        fileprivate let receipt: Data?
        fileprivate let settingsNoOp: Bool
    }

    private let settingsURL: URL
    private let supportDirectory: URL
    private let helperSource: URL?
    private let policy: () throws -> Bool
    private let validateSource: (URL) throws -> Void
    private let issuer = UUID()
    private let maximumBytes = 32 * 1_048_576
    private var helperURL: URL { supportDirectory.appendingPathComponent(ProductIdentity.helperName) }
    private var receiptURL: URL { supportDirectory.appendingPathComponent("helper.sha256") }
    private var backupURL: URL { supportDirectory.appendingPathComponent("settings.last-backup.json") }

    public convenience init(settingsURL: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/settings.json"),
                            supportDirectory: URL = SessionStore.defaultDirectory,
                            helperSource: URL? = HookInstaller.discoverHelper(),
                            policy: @escaping () throws -> Bool = HookInstaller.managedConfigurationPresent) {
        self.init(settingsURL: settingsURL, supportDirectory: supportDirectory, helperSource: helperSource,
                  policy: policy, validateSource: HookInstaller.verifySourceSignature)
    }

    // Internal seam for synthetic executable fixtures; public callers always verify signatures.
    init(settingsURL: URL, supportDirectory: URL, helperSource: URL?,
         policy: @escaping () throws -> Bool, validateSource: @escaping (URL) throws -> Void) {
        self.settingsURL = settingsURL; self.supportDirectory = supportDirectory
        self.helperSource = helperSource; self.policy = policy; self.validateSource = validateSource
    }

    private static func verifySourceSignature(_ source: URL) throws {
        var code: SecStaticCode?
        let strict = SecCSFlags(rawValue: kSecCSStrictValidate | kSecCSCheckAllArchitectures)
        guard SecStaticCodeCreateWithPath(source as CFURL, [], &code) == errSecSuccess,
              let code, SecStaticCodeCheckValidity(code, strict, nil) == errSecSuccess else { throw Failure.missingHelper }
        // Bundled helpers must be the exact nested binary covered by the containing app's
        // intact seal. Development siblings still require an intact code signature.
        let bundle = Bundle.main.bundleURL
        if bundle.pathExtension == "app" {
            let expected = bundle.appendingPathComponent("Contents/Helpers/pulsedeck-hook")
            guard source.standardizedFileURL == expected.standardizedFileURL else { throw Failure.missingHelper }
            var appCode: SecStaticCode?; var appInfo: CFDictionary?; var helperInfo: CFDictionary?
            let flags = SecCSFlags(rawValue: kSecCSCheckNestedCode | kSecCSStrictValidate | kSecCSCheckAllArchitectures)
            guard SecStaticCodeCreateWithPath(bundle as CFURL, [], &appCode) == errSecSuccess, let appCode,
                  SecStaticCodeCheckValidity(appCode, flags, nil) == errSecSuccess,
                  SecCodeCopySigningInformation(appCode, SecCSFlags(rawValue: kSecCSSigningInformation), &appInfo) == errSecSuccess,
                  SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &helperInfo) == errSecSuccess,
                  let appSigning = appInfo as? [String: Any], let helperSigning = helperInfo as? [String: Any],
                  let appFlags = appSigning[kSecCodeInfoFlags as String] as? NSNumber,
                  let helperFlags = helperSigning[kSecCodeInfoFlags as String] as? NSNumber,
                  signingIdentitiesMatch(appTeam: appSigning[kSecCodeInfoTeamIdentifier as String] as? String,
                                        appFlags: appFlags.uint32Value,
                                        helperTeam: helperSigning[kSecCodeInfoTeamIdentifier as String] as? String,
                                        helperFlags: helperFlags.uint32Value) else { throw Failure.missingHelper }
        }
    }

    static func signingIdentitiesMatch(appTeam: String?, appFlags: UInt32, helperTeam: String?, helperFlags: UInt32) -> Bool {
        let adhoc = SecCodeSignatureFlags.adhoc.rawValue
        if appFlags & adhoc != 0 || helperFlags & adhoc != 0 {
            return appFlags & adhoc != 0 && helperFlags & adhoc != 0 && appTeam == nil && helperTeam == nil
        }
        guard let appTeam, !appTeam.isEmpty else { return false }
        return helperTeam == appTeam
    }

    public static func discoverHelper(bundle: Bundle = .main, executable: URL? = Bundle.main.executableURL) -> URL? {
        let bundled = bundle.bundleURL.appendingPathComponent("Contents/Helpers/pulsedeck-hook")
        if bundle.bundleURL.pathExtension == "app", FileManager.default.isExecutableFile(atPath: bundled.path) { return bundled }
        guard bundle.bundleURL.pathExtension != "app", let executable else { return nil }
        let sibling = executable.deletingLastPathComponent().appendingPathComponent("pulsedeck-hook")
        return FileManager.default.isExecutableFile(atPath: sibling.path) ? sibling : nil
    }

    /// Conservative: do not claim to override enterprise policy. No privileged operations.
    public static func managedConfigurationPresent() throws -> Bool {
        let path = "/Library/Application Support/ClaudeCode/managed-settings.json"
        var info = stat()
        if lstat(path, &info) == 0 { return true }
        if errno != ENOENT { throw posixError() }
        let directory = "/Library/Application Support/ClaudeCode/managed-settings.d"
        if FileManager.default.fileExists(atPath: directory),
           !(try FileManager.default.contentsOfDirectory(atPath: directory)).isEmpty { return true }
        return UserDefaults.standard.objectIsForced(forKey: "disableAllHooks", inDomain: "com.anthropic.claudecode") ||
            UserDefaults.standard.objectIsForced(forKey: "allowManagedHooksOnly", inDomain: "com.anthropic.claudecode")
    }

    public func status() -> Status {
        do {
            guard try !policy() else { return .blocked }
            let original = try read(settingsURL)
            if isDisabled(original) { return .blocked }
            let config = try HookConfiguration(helperPath: helperURL.path)
            let change = try config.transform(original, operation: .install)
            let removed = try config.transform(original, operation: .uninstall)
            guard !removed.isNoOp else { return .notInstalled }
            let helper = try read(helperURL, executable: true)
            let receipt = try read(receiptURL)
            return change.isNoOp && helper != nil && receipt == digest(helper!) ? .installed : .needsRepair
        } catch { return .unavailable }
    }

    public func preview(_ operation: HookConfiguration.Operation) throws -> Preview {
        guard try !policy() else { throw Failure.managed }
        let original = try read(settingsURL)
        if isDisabled(original) { throw Failure.managed }
        let change = try HookConfiguration(helperPath: helperURL.path).transform(original, operation: operation)
        // Preflight even existing backup paths without reading or displaying backup contents.
        try validateOptional(backupURL)
        let helper = operation == .install ? try read(helperURL, executable: true) : nil
        let receipt = operation == .install ? try read(receiptURL) : nil
        if operation == .install, let helper, receipt != digest(helper) { throw Failure.unownedHelper }
        var source: Data?
        if operation == .install {
            guard let helperSource, helperSource.lastPathComponent == "pulsedeck-hook",
                  let bytes = try readSource(helperSource) else { throw Failure.missingHelper }
            guard try readSource(helperSource) == bytes else { throw Failure.drift }
            source = bytes
        }
        let helperNoOp = operation == .uninstall || (helper == source && receipt == source.map(digest))
        let noOp = change.isNoOp && helperNoOp
        var summary: String
        if noOp { summary = "No changes. Settings, helper, and last backup will not be rewritten." }
        else if operation == .install {
            summary = "Install/update \(ProductIdentity.appName)'s eight async observation hooks and trusted helper. Preserve unrelated settings and hooks. Replace settings atomically with mode 0600; retain one private last-settings backup. No permission decisions or hook output."
        } else {
            summary = "Remove only exact \(ProductIdentity.appName)-owned hooks. Preserve foreign hooks and settings. The helper remains inactive in Application Support if present; helper and receipt are left untouched. No recursive deletion. Retain one private last-settings backup."
        }
        if operation == .install {
            summary += " Hook delivery is asynchronous and best-effort: hooks may arrive late, out of order, or be dropped. Waits are not authoritative current status. When process liveness is unknown, records expire after seven days without activity; unclean exits may leave stale waits."
        }
        return Preview(operation: operation, originalBytes: original, proposedBytes: change.bytes,
                       isNoOp: noOp, summary: summary, issuer: issuer, source: source,
                       helper: helper, receipt: receipt, settingsNoOp: change.isNoOp)
    }

    /// The caller must display this preview and obtain an explicit Confirm action first.
    public func apply(_ preview: Preview) throws {
        guard preview.issuer == issuer else { throw Failure.invalidPreview }
        guard try !policy() else { throw Failure.managed }
        try verify(preview)
        guard !preview.isNoOp else { return }
        let support = try directory(supportDirectory, create: true, privateLeaf: true)!
        defer { close(support) }
        let lock = openat(support, ".hook-installer.lock", O_RDWR | O_CREAT | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC, 0o600)
        guard lock >= 0 else { throw Self.posixError() }
        defer { close(lock) }
        try validate(lock)
        guard fchmod(lock, 0o600) == 0 else { throw Self.posixError() }
        guard flock(lock, LOCK_EX | LOCK_NB) == 0 else { throw Failure.busy }
        defer { _ = flock(lock, LOCK_UN) }
        try verify(preview)
        try validateOptional(backupURL)
        if !preview.settingsNoOp, let original = preview.originalBytes {
            try replace(original, name: backupURL.lastPathComponent, in: support, mode: 0o600)
        }
        var helperChanged = false
        do {
            if preview.operation == .install, let source = preview.source,
               preview.helper != source || preview.receipt != digest(source) {
                try replace(source, name: "pulsedeck-hook", in: support, mode: 0o755)
                helperChanged = true
                try replace(digest(source), name: "helper.sha256", in: support, mode: 0o600)
            }
            if !preview.settingsNoOp, let bytes = preview.proposedBytes {
                let settingsDirectory = try directory(settingsURL.deletingLastPathComponent(), create: true, privateLeaf: false)!
                defer { close(settingsDirectory) }
                // Stage first, then compare immediately before rename. No assertion that this
                // sidecar lock protects against Claude or any non-cooperating settings writer.
                try replace(bytes, name: settingsURL.lastPathComponent, in: settingsDirectory, mode: 0o600) {
                    guard try self.read(self.settingsURL) == preview.originalBytes else { throw Failure.drift }
                }
            }
        } catch {
            if helperChanged {
                do {
                    if let old = preview.helper { try replace(old, name: ProductIdentity.helperName, in: support, mode: 0o755) }
                    else { guard unlinkat(support, ProductIdentity.helperName, 0) == 0 else { throw Self.posixError() } }
                    if let old = preview.receipt { try replace(old, name: "helper.sha256", in: support, mode: 0o600) }
                    else if unlinkat(support, "helper.sha256", 0) != 0 && errno != ENOENT { throw Self.posixError() }
                } catch {
                    throw NSError(domain: "PulseDeck.HookInstaller", code: 1, userInfo: [NSLocalizedDescriptionKey:
                        "Settings were not changed, but helper rollback failed. Review a new preview; do not assume the previous helper was restored."])
                }
            }
            throw error
        }
    }

    private func isDisabled(_ bytes: Data?) -> Bool {
        guard let bytes, let root = try? JSONSerialization.jsonObject(with: bytes) as? [String: Any] else { return false }
        return root["disableAllHooks"] as? Bool == true || root["allowManagedHooksOnly"] as? Bool == true
    }
    private func verify(_ preview: Preview) throws {
        guard try read(settingsURL) == preview.originalBytes else { throw Failure.drift }
        if preview.operation == .install {
            guard try read(helperURL, executable: preview.helper != nil) == preview.helper,
                  try read(receiptURL) == preview.receipt else { throw Failure.drift }
            guard let helperSource, try readSource(helperSource) == preview.source else { throw Failure.drift }
            guard try readSource(helperSource) == preview.source else { throw Failure.drift }
        }
    }
    private func digest(_ data: Data) -> Data { Data(SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined().utf8) }

    private func readSource(_ source: URL) throws -> Data? {
        let bundle = Bundle.main.bundleURL
        let bundled = bundle.pathExtension == "app" &&
            source.standardizedFileURL == bundle.appendingPathComponent("Contents/Helpers/\(ProductIdentity.helperName)").standardizedFileURL
        // The narrow traversal scope is issued only after real seal verification, never the fixture seam.
        if bundled { try Self.verifySourceSignature(source) }
        let applicationsSource = bundled && bundle.standardizedFileURL.pathComponents.starts(with: ["/", "Applications"])
        let bytes = try read(source, executable: true, sealedBundledSource: applicationsSource ? source : nil)
        if bundled { try Self.verifySourceSignature(source) }
        else { try validateSource(source) }
        return bytes
    }

    static func isSafeDirectory(_ info: stat, path: String, sealedBundledSource: URL? = nil, bundleURL: URL = Bundle.main.bundleURL) -> Bool {
        guard info.st_mode & S_IFMT == S_IFDIR else { return false }
        if path == "/Applications" {
            guard info.st_mode & 0o002 == 0 else { return false }
            if info.st_mode & 0o020 != 0 {
                // Normal /Applications is root:admin 0775; allow it only for sealed bundled source reads.
                guard let sealedBundledSource, bundleURL.pathExtension == "app",
                      bundleURL.standardizedFileURL.pathComponents.starts(with: ["/", "Applications"]),
                      sealedBundledSource.standardizedFileURL == bundleURL.appendingPathComponent("Contents/Helpers/\(ProductIdentity.helperName)").standardizedFileURL else { return false }
                return info.st_uid == 0 && info.st_gid == 80
            }
        }
        if sealedBundledSource != nil { return (info.st_uid == 0 || info.st_uid == geteuid()) && info.st_mode & 0o022 == 0 }
        return (info.st_uid == 0 || info.st_uid == geteuid()) &&
            (info.st_mode & 0o022 == 0 || (info.st_uid == 0 && info.st_mode & S_ISVTX != 0))
    }

    // Traverse all components descriptor-relative, refusing aliases except macOS's system
    // /tmp -> /private/tmp and /var -> /private/var roots. Never follow owned/source symlinks.
    private func directory(_ url: URL, create: Bool, privateLeaf: Bool, sealedBundledSource: URL? = nil) throws -> Int32? {
        var path = url.standardizedFileURL.path
        if path == "/tmp" || path.hasPrefix("/tmp/") || path == "/var" || path.hasPrefix("/var/") { path = "/private" + path }
        let names = URL(fileURLWithPath: path).pathComponents.dropFirst()
        var fd = open("/", O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard fd >= 0 else { throw Self.posixError() }
        do {
            for (index, name) in names.enumerated() {
                var next = openat(fd, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                if next < 0 && errno == ENOENT {
                    if !create { close(fd); return nil }
                    guard mkdirat(fd, name, 0o700) == 0 || errno == EEXIST else { throw Self.posixError() }
                    next = openat(fd, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                }
                guard next >= 0 else { throw Self.posixError() }
                var info = stat()
                guard fstat(next, &info) == 0,
                      Self.isSafeDirectory(info, path: "/" + names.prefix(index + 1).joined(separator: "/"),
                                           sealedBundledSource: create ? nil : sealedBundledSource) else {
                    close(next); throw Failure.unsafePath
                }
                if privateLeaf && index == names.count - 1 {
                    guard info.st_uid == geteuid(), info.st_mode & 0o077 == 0 else { close(next); throw Failure.unsafePath }
                }
                close(fd); fd = next
            }
            return fd
        } catch { close(fd); throw error }
    }

    private func validate(_ fd: Int32, executable: Bool = false) throws {
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_uid == geteuid(), info.st_nlink == 1, info.st_mode & 0o022 == 0,
              !executable || info.st_mode & 0o100 != 0 else { throw Failure.unsafePath }
        guard info.st_size <= maximumBytes else { throw Failure.tooLarge }
    }
    private func read(_ url: URL, executable: Bool = false, sealedBundledSource: URL? = nil) throws -> Data? {
        guard let dir = try directory(url.deletingLastPathComponent(), create: false, privateLeaf: url.deletingLastPathComponent() == supportDirectory,
                                      sealedBundledSource: sealedBundledSource) else { return nil }
        defer { close(dir) }
        let fd = openat(dir, url.lastPathComponent, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        if fd < 0 && errno == ENOENT { return nil }
        guard fd >= 0 else { throw Self.posixError() }
        defer { close(fd) }
        try validate(fd, executable: executable)
        var data = Data(); var buffer = [UInt8](repeating: 0, count: 8192)
        while true {
            let count = Darwin.read(fd, &buffer, buffer.count)
            if count < 0 && errno == EINTR { continue }
            guard count >= 0 else { throw Self.posixError() }
            if count == 0 { return data }
            data.append(contentsOf: buffer.prefix(count))
            guard data.count <= maximumBytes else { throw Failure.tooLarge }
        }
    }
    private func validateOptional(_ url: URL) throws {
        guard let dir = try directory(url.deletingLastPathComponent(), create: false, privateLeaf: url.deletingLastPathComponent() == supportDirectory) else { return }
        defer { close(dir) }
        let fd = openat(dir, url.lastPathComponent, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        if fd < 0 && errno == ENOENT { return }
        guard fd >= 0 else { throw Self.posixError() }
        defer { close(fd) }; try validate(fd)
    }
    private func replace(_ data: Data, name: String, in dir: Int32, mode: mode_t, beforeRename: () throws -> Void = {}) throws {
        let temporary = ".hook-\(UUID().uuidString).tmp"
        let fd = openat(dir, temporary, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw Self.posixError() }
        defer { close(fd); _ = unlinkat(dir, temporary, 0) }
        try data.withUnsafeBytes { bytes in
            var offset = 0
            while offset < bytes.count {
                let count = Darwin.write(fd, bytes.baseAddress!.advanced(by: offset), bytes.count - offset)
                if count < 0 && errno == EINTR { continue }
                guard count > 0 else { throw Self.posixError() }
                offset += count
            }
        }
        guard fchmod(fd, mode) == 0, fsync(fd) == 0 else { throw Self.posixError() }
        let old = openat(dir, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        if old >= 0 { defer { close(old) }; try validate(old) }
        else if errno != ENOENT { throw Self.posixError() }
        try beforeRename()
        guard renameat(dir, temporary, dir, name) == 0 else { throw Self.posixError() }
        // Rename is the commit point. A later directory-fsync failure must not trigger a
        // helper rollback after settings already reference it; crash durability is best effort.
        _ = fsync(dir)
    }
    private static func posixError() -> POSIXError { POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
}
