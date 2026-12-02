import CryptoKit
import Foundation
import Security
import SQLite3

struct AntigravityOAuthCredential: Equatable, Sendable {
    var accessToken: String
    var refreshToken: String?
    var expiresAt: Date?
    var projectID: String?
    var clientID: String?
    var clientSecret: String?
}

struct AntigravityOAuthClient: Equatable, Sendable {
    var clientID: String
    var clientSecret: String
}

enum ModelUsageCredential: Equatable, Sendable {
    case bearer(token: String, accountID: String?)
    case claudeOAuth(accessToken: String, planName: String?)
    case antigravityOAuth(AntigravityOAuthCredential)
    case sessionCookie(String)
}

struct ModelUsageAuthResolution: Equatable, Sendable {
    var credential: ModelUsageCredential
    var source: String
}

protocol ModelUsageCredentialReading: Sendable {
    func resolve(_ provider: ModelUsageProvider, allowAntigravityKeychainPrompt: Bool) -> ModelUsageAuthResolution?
}

struct ModelUsageCredentialStore: ModelUsageCredentialReading {
    static let claudeKeychainService = "Claude Code-credentials"
    static let antigravityKeychainService = "gemini"
    static let antigravityKeychainAccount = "antigravity"

    var homeDirectory: URL
    var environment: [String: String]
    var keychain: any ModelUsageKeychainReading

    init(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        keychain: any ModelUsageKeychainReading = ModelUsageKeychainStore()
    ) {
        self.homeDirectory = homeDirectory
        self.environment = environment
        self.keychain = keychain
    }

    func resolve(
        _ provider: ModelUsageProvider,
        allowAntigravityKeychainPrompt: Bool = false
    ) -> ModelUsageAuthResolution? {
        switch provider {
        case .openAI:
            return resolveOpenAI()
        case .claude:
            return resolveClaude()
        case .antigravity:
            return resolveAntigravity(allowKeychainPrompt: allowAntigravityKeychainPrompt)
        case .cursor:
            return resolveCursor()
        }
    }

    private func resolveOpenAI() -> ModelUsageAuthResolution? {
        for url in openAIAuthFileURLs {
            if let file = ModelUsageAuthFile.openAI(from: url) {
                return ModelUsageAuthResolution(
                    credential: .bearer(token: file.accessToken, accountID: file.accountID),
                    source: url.path
                )
            }
        }
        if let token = keychain.password(service: "Codex Auth", account: nil) {
            return ModelUsageAuthResolution(
                credential: .bearer(token: token, accountID: nil),
                source: "keychain:Codex Auth"
            )
        }
        return nil
    }

    private func resolveClaude() -> ModelUsageAuthResolution? {
        let fallbackOrgType = claudeOrganizationType()

        for url in claudeAuthFileURLs {
            if let auth = ModelUsageAuthFile.claude(from: url, fallbackOrganizationType: fallbackOrgType) {
                return ModelUsageAuthResolution(
                    credential: .claudeOAuth(accessToken: auth.accessToken, planName: auth.planName),
                    source: url.path
                )
            }
        }

        for service in claudeKeychainServices {
            if let raw = keychain.password(service: service, account: nil),
               let auth = ModelUsageAuthFile.claude(
                   fromRawString: raw,
                   fallbackOrganizationType: fallbackOrgType
               ) {
                return ModelUsageAuthResolution(
                    credential: .claudeOAuth(accessToken: auth.accessToken, planName: auth.planName),
                    source: "keychain:\(service)"
                )
            }
        }

        return nil
    }

    private func resolveAntigravity(allowKeychainPrompt: Bool) -> ModelUsageAuthResolution? {
        for url in antigravityAuthFileURLs {
            if let auth = ModelUsageAuthFile.antigravity(from: url) {
                return ModelUsageAuthResolution(
                    credential: .antigravityOAuth(auth),
                    source: url.path
                )
            }
        }

        if let raw = keychain.password(
            service: Self.antigravityKeychainService,
            account: Self.antigravityKeychainAccount,
            allowPrompt: allowKeychainPrompt
        ),
           let auth = ModelUsageAuthFile.antigravity(fromRawString: raw) {
            return ModelUsageAuthResolution(
                credential: .antigravityOAuth(auth),
                source: "keychain:\(Self.antigravityKeychainService)/\(Self.antigravityKeychainAccount)"
            )
        }

        return nil
    }

    private func resolveCursor() -> ModelUsageAuthResolution? {
        for url in cursorAuthFileURLs {
            if let token = ModelUsageAuthFile.cursorAccessToken(from: url),
               let cookie = ModelUsageSessionCookie.cursor(fromJWT: token) {
                return ModelUsageAuthResolution(
                    credential: .sessionCookie(cookie),
                    source: url.path
                )
            }
        }
        if let token = CursorIDETokenStore.accessToken(databaseURL: cursorStateDatabaseURL),
           let cookie = ModelUsageSessionCookie.cursor(fromJWT: token) {
            return ModelUsageAuthResolution(
                credential: .sessionCookie(cookie),
                source: cursorStateDatabaseURL.path
            )
        }
        if let token = keychain.password(service: "cursor-access-token", account: "cursor-user"),
           let cookie = ModelUsageSessionCookie.cursor(fromJWT: token) {
            return ModelUsageAuthResolution(
                credential: .sessionCookie(cookie),
                source: "keychain:cursor-access-token"
            )
        }
        return nil
    }

    private var openAIAuthFileURLs: [URL] {
        var urls: [URL] = []
        if let raw = environment["CODEX_HOME"], !raw.isEmpty {
            urls.append(URL(fileURLWithPath: raw, isDirectory: true).appendingPathComponent("auth.json"))
        }
        urls.append(homeDirectory.appendingPathComponent(".codex/auth.json"))
        urls.append(homeDirectory.appendingPathComponent(".config/codex/auth.json"))
        return urls
    }

    private var claudeAuthFileURLs: [URL] {
        var urls: [URL] = []
        if let raw = environment["CLAUDE_CONFIG_DIR"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !raw.isEmpty {
            let root = URL(fileURLWithPath: raw, isDirectory: true)
            urls.append(root.appendingPathComponent(".credentials.json"))
            urls.append(root.appendingPathComponent("credentials.json"))
        }
        urls.append(homeDirectory.appendingPathComponent(".claude/.credentials.json"))
        urls.append(homeDirectory.appendingPathComponent(".config/claude/.credentials.json"))
        return urls
    }

    private var claudeKeychainServices: [String] {
        var services: [String] = []
        if let raw = environment["CLAUDE_CONFIG_DIR"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !raw.isEmpty {
            let normalizedPath = URL(fileURLWithPath: raw, isDirectory: true).standardizedFileURL.path
            let digest = SHA256.hash(data: Data(normalizedPath.utf8))
                .map { String(format: "%02x", $0) }
                .joined()
            services.append("\(Self.claudeKeychainService)-\(digest.prefix(8))")
        }
        services.append(Self.claudeKeychainService)
        return services
    }

    private func claudeOrganizationType() -> String? {
        var urls: [URL] = []
        if let raw = environment["CLAUDE_CONFIG_DIR"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !raw.isEmpty {
            let root = URL(fileURLWithPath: raw, isDirectory: true)
            urls.append(root.appendingPathComponent(".config.json"))
            urls.append(root.appendingPathComponent(".claude.json"))
        }
        urls.append(homeDirectory.appendingPathComponent(".claude.json"))
        for url in urls {
            if let orgType = ModelUsageAuthFile.claudeOrganizationType(from: url) {
                return orgType
            }
        }
        return nil
    }

    private var antigravityAuthFileURLs: [URL] {
        var urls: [URL] = []
        if let raw = environment["ANTIGRAVITY_OAUTH_TOKEN_FILE"]?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !raw.isEmpty {
            urls.append(URL(fileURLWithPath: raw))
        }
        urls.append(homeDirectory.appendingPathComponent(".gemini/antigravity-cli/antigravity-oauth-token"))
        urls.append(homeDirectory.appendingPathComponent(".config/antigravity/oauth_creds.json"))
        urls.append(homeDirectory.appendingPathComponent(".codexbar/antigravity/oauth_creds.json"))
        return urls
    }

    private var cursorAuthFileURLs: [URL] {
        [
            homeDirectory.appendingPathComponent(".cursor/auth.json"),
            homeDirectory.appendingPathComponent(".config/cursor/auth.json"),
        ]
    }

    private var cursorStateDatabaseURL: URL {
        homeDirectory
            .appendingPathComponent("Library/Application Support/Cursor/User/globalStorage/state.vscdb")
    }
}

enum ModelUsageAuthFile {
    private static let goKeyringBase64Prefix = "go-keyring-base64:"

    struct OpenAI: Equatable, Sendable {
        var accessToken: String
        var accountID: String?
    }

    struct Claude: Equatable, Sendable {
        var accessToken: String
        var planName: String?
    }

    static func openAI(from url: URL, fileManager: FileManager = .default) -> OpenAI? {
        guard let data = fileManager.contents(atPath: url.path),
              let payload = try? JSONDecoder().decode(OpenAIAuthFilePayload.self, from: data),
              let token = payload.accessToken, !token.isEmpty else {
            return nil
        }
        return OpenAI(accessToken: token, accountID: payload.accountID)
    }

    static func claude(
        from url: URL,
        fallbackOrganizationType: String? = nil,
        fileManager: FileManager = .default
    ) -> Claude? {
        guard let data = fileManager.contents(atPath: url.path) else { return nil }
        return claude(fromData: data, fallbackOrganizationType: fallbackOrganizationType)
    }

    static func claude(
        fromRawString raw: String,
        fallbackOrganizationType: String? = nil
    ) -> Claude? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let data = trimmed.data(using: .utf8) else { return nil }
        return claude(fromData: data, fallbackOrganizationType: fallbackOrganizationType)
    }

    static func claude(
        fromData data: Data,
        fallbackOrganizationType: String? = nil
    ) -> Claude? {
        guard let payload = try? JSONDecoder().decode(ClaudeAuthFilePayload.self, from: data),
              let oauth = payload.claudeAiOauth,
              let token = oauth.accessToken?.trimmingCharacters(in: .whitespacesAndNewlines),
              !token.isEmpty else {
            return nil
        }
        let planName = ModelUsageFormatting.claudePlanDisplayName(
            subscriptionType: oauth.subscriptionType,
            rateLimitTier: oauth.rateLimitTier,
            organizationType: fallbackOrganizationType
        )
        return Claude(accessToken: token, planName: planName)
    }

    static func claudeOrganizationType(from url: URL, fileManager: FileManager = .default) -> String? {
        guard let data = fileManager.contents(atPath: url.path),
              let payload = try? JSONDecoder().decode(ClaudeAccountConfigPayload.self, from: data) else {
            return nil
        }
        return payload.oauthAccount?.organizationType?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
    }

    static func antigravity(from url: URL, fileManager: FileManager = .default) -> AntigravityOAuthCredential? {
        guard let data = fileManager.contents(atPath: url.path),
              let raw = String(data: data, encoding: .utf8) else {
            return nil
        }
        return antigravity(fromRawString: raw)
    }

    static func antigravity(fromRawString raw: String) -> AntigravityOAuthCredential? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let jsonData: Data
        if trimmed.hasPrefix(goKeyringBase64Prefix) {
            let encoded = String(trimmed.dropFirst(goKeyringBase64Prefix.count))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard let decoded = Data(base64Encoded: encoded) else { return nil }
            jsonData = decoded
        } else {
            guard let utf8 = trimmed.data(using: .utf8) else { return nil }
            jsonData = utf8
        }

        guard let payload = try? JSONDecoder().decode(AntigravityAuthFilePayload.self, from: jsonData) else {
            return nil
        }
        let accessToken = payload.resolvedAccessToken ?? ""
        let refreshToken = payload.resolvedRefreshToken
        guard !accessToken.isEmpty || refreshToken != nil else {
            return nil
        }
        return AntigravityOAuthCredential(
            accessToken: accessToken,
            refreshToken: refreshToken,
            expiresAt: payload.resolvedExpiryDate,
            projectID: payload.resolvedProjectID,
            clientID: payload.resolvedClientID,
            clientSecret: payload.resolvedClientSecret
        )
    }

    static func cursorAccessToken(from url: URL, fileManager: FileManager = .default) -> String? {
        guard let data = fileManager.contents(atPath: url.path),
              let payload = try? JSONDecoder().decode(CursorAuthFilePayload.self, from: data) else {
            return nil
        }
        let token = payload.accessToken?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let token, !token.isEmpty else { return nil }
        return token
    }
}

enum AntigravityOAuthClientDiscovery {
    static let consumerClientID = "1071006060591-tmhssin2h21lcre235vtolojh4g403ep.apps.googleusercontent.com"

    static func resolve(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        applicationRoots: [URL]? = nil,
        fileManager: FileManager = .default
    ) -> AntigravityOAuthClient? {
        if let clientID = environment["ANTIGRAVITY_OAUTH_CLIENT_ID"]?
            .trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty,
           let clientSecret = environment["ANTIGRAVITY_OAUTH_CLIENT_SECRET"]?
            .trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty {
            return AntigravityOAuthClient(clientID: clientID, clientSecret: clientSecret)
        }

        let roots = applicationRoots ?? [
            URL(fileURLWithPath: "/Applications", isDirectory: true),
            fileManager.homeDirectoryForCurrentUser.appendingPathComponent("Applications", isDirectory: true),
            URL(fileURLWithPath: "/Volumes/Antigravity", isDirectory: true),
        ]

        for artifactURL in candidateArtifactURLs(applicationRoots: roots, fileManager: fileManager)
            where fileManager.fileExists(atPath: artifactURL.path) {
            guard let data = try? Data(contentsOf: artifactURL, options: [.mappedIfSafe]),
                  let client = parseClient(fromArtifactData: data) else {
                continue
            }
            return client
        }
        return nil
    }

    static func parseClient(fromArtifactData artifact: Data) -> AntigravityOAuthClient? {
        let data = artifact.startIndex == 0 ? artifact : Data(artifact)
        if let paired = parsePairedTextClient(in: data) {
            return paired
        }
        if let binary = parseMachOClient(in: data) {
            return binary
        }
        return parseSingleClient(in: data)
    }

    private static func candidateArtifactURLs(
        applicationRoots: [URL],
        fileManager: FileManager
    ) -> [URL] {
        let knownNames = ["Antigravity.app", "Antigravity IDE.app", "Gemini.app"]
        var bundles: [URL] = []
        var seen = Set<String>()

        func appendIfNew(_ url: URL) {
            let key = url.standardizedFileURL.path
            if seen.insert(key).inserted {
                bundles.append(url)
            }
        }

        for root in applicationRoots {
            for name in knownNames {
                let candidate = root.appendingPathComponent(name, isDirectory: true)
                if name == "Gemini.app" {
                    if isAntigravityBundle(candidate) { appendIfNew(candidate) }
                } else if fileManager.fileExists(atPath: candidate.path) {
                    appendIfNew(candidate)
                }
            }
            let entries = (try? fileManager.contentsOfDirectory(
                at: root,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]
            )) ?? []
            for entry in entries where entry.pathExtension == "app" && isAntigravityBundle(entry) {
                appendIfNew(entry)
            }
        }

        let relativePaths = [
            "Contents/Resources/app/out/main.js",
            "Contents/Resources/app/out/jetskiAgent/main.js",
            "Contents/Resources/bin/language_server",
            "Contents/Resources/bin/language_server_macos",
            "Contents/Resources/app/extensions/antigravity/bin/language_server_macos_arm",
            "Contents/Resources/app/extensions/antigravity/bin/language_server_macos_x64",
            "Contents/Resources/app/extensions/antigravity/bin/language_server_macos",
            "Contents/MacOS/Gemini",
        ]
        return bundles.flatMap { bundle in
            relativePaths.map { bundle.appendingPathComponent($0) }
        }
    }

    private static func isAntigravityBundle(_ url: URL) -> Bool {
        switch Bundle(url: url)?.bundleIdentifier {
        case "com.google.antigravity", "com.google.antigravity-ide", "com.google.GeminiMacOS":
            true
        default:
            false
        }
    }

    private static func parsePairedTextClient(in data: Data) -> AntigravityOAuthClient? {
        let marker = Data(consumerClientID.utf8)
        var searchRange = data.startIndex..<data.endIndex
        while let match = data.range(of: marker, in: searchRange) {
            searchRange = match.upperBound..<data.endIndex
            let windowEnd = min(data.endIndex, match.upperBound + 256)
            guard let tail = String(data: data[match.upperBound..<windowEnd], encoding: .ascii) else {
                continue
            }
            // Stop before any subsequent client ID so two adjacent records never cross-pair.
            let boundedTail: Substring
            if let nextClientRange = tail.range(of: ".apps.googleusercontent.com") {
                boundedTail = tail[..<nextClientRange.lowerBound]
            } else {
                boundedTail = tail[...]
            }
            if let secretRange = boundedTail.range(
                of: #"GOCSPX-[A-Za-z0-9_-]{28}"#,
                options: .regularExpression
            ) {
                return AntigravityOAuthClient(
                    clientID: consumerClientID,
                    clientSecret: String(boundedTail[secretRange])
                )
            }
        }
        return nil
    }

    private static func parseSingleClient(in data: Data) -> AntigravityOAuthClient? {
        func uniqueMatch(marker: String, pattern: String, trailing: Int) -> String? {
            var search = data.startIndex..<data.endIndex
            var found = Set<String>()
            while let match = data.range(of: Data(marker.utf8), in: search) {
                search = match.upperBound..<data.endIndex
                var start = match.lowerBound
                let end = match.upperBound + trailing
                guard end <= data.endIndex else { continue }
                if trailing == 0 {
                    while start > max(data.startIndex, match.lowerBound - 256),
                          isClientIDByte(data[start - 1]) {
                        start -= 1
                    }
                }
                guard let text = String(data: data[start..<end], encoding: .ascii),
                      let range = text.range(of: pattern, options: .regularExpression) else {
                    continue
                }
                found.insert(String(text[range]))
                if found.count > 1 { return nil }
            }
            return found.first
        }

        guard let clientID = uniqueMatch(
            marker: ".apps.googleusercontent.com",
            pattern: #"[0-9]+-[A-Za-z0-9_-]+\.apps\.googleusercontent\.com$"#,
            trailing: 0
        ),
              let clientSecret = uniqueMatch(
                  marker: "GOCSPX-",
                  pattern: #"^GOCSPX-[A-Za-z0-9_-]{28}$"#,
                  trailing: 28
              ) else {
            return nil
        }
        return AntigravityOAuthClient(clientID: clientID, clientSecret: clientSecret)
    }

    private static func isClientIDByte(_ byte: UInt8) -> Bool {
        (byte >= 48 && byte <= 57)
            || (byte >= 65 && byte <= 90)
            || (byte >= 97 && byte <= 122)
            || byte == 45
            || byte == 95
    }

    private static func parseMachOClient(in data: Data) -> AntigravityOAuthClient? {
        var fallbackClient: AntigravityOAuthClient?
        func word(_ offset: Int) -> UInt32 {
            data.withUnsafeBytes {
                $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self).littleEndian
            }
        }
        guard data.count >= 32,
              word(0) == 0xFEED_FACF,
              [0x0100_000C, 0x0100_0007].contains(word(4)),
              Int(word(20)) <= data.count - 32 else {
            return nil
        }
        let commandsEnd = 32 + Int(word(20))
        var command = 32
        for _ in 0..<min(word(16), 4096) {
            guard command <= commandsEnd - 8 else { return nil }
            let size = Int(word(command + 4))
            guard size >= 8, size <= commandsEnd - command else { return nil }
            defer { command += size }
            guard word(command) == 0x19,
                  size >= 72,
                  data[command + 8..<command + 24].starts(with: Data("__TEXT\0".utf8)),
                  word(command + 24) & 4095 == 0,
                  word(command + 40) == 0,
                  word(command + 44) == 0,
                  word(command + 52) == 0,
                  Int(word(command + 48)) <= data.count else {
                continue
            }
            let textEnd = Int(word(command + 48))
            let sections = Int(word(command + 64))
            guard sections <= (size - 72) / 80 else { return nil }
            for index in 0..<sections {
                let section = command + 72 + index * 80
                guard data[section..<section + 16].starts(with: Data("__text\0".utf8)),
                      word(section + 44) == 0 else {
                    continue
                }
                let start = Int(word(section + 48))
                let length = Int(word(section + 40))
                guard start >= commandsEnd, start <= textEnd, length <= textEnd - start else {
                    return nil
                }
                let isIntel = word(4) == 0x0100_0007
                let marker = Data(isIntel ? [0x48, 0xC7, 0x40, 0x08] : [0x01, 0x08, 0x00, 0xA9])
                var range = start..<(start + length)
                while let match = data.range(of: marker, in: range) {
                    range = match.upperBound..<range.upperBound
                    let record = match.lowerBound - (isIntel ? 0 : 12)
                    guard record >= start,
                          record <= start + length - (isIntel ? 37 : 32) else {
                        continue
                    }
                    func reference(_ offset: Int) -> (Int, Int)? {
                        if isIntel {
                            guard word(offset) & 0x00FF_FFFF == 0x000D_8D48 else { return nil }
                            return (offset + 7 + Int(Int32(bitPattern: word(offset + 3))), 0)
                        }
                        let page = word(offset)
                        let add = word(offset + 4)
                        let count = word(offset + 8)
                        guard offset % 4 == 0,
                              page & 0x9F00_001F == 0x9000_0001,
                              add & 0xFFC0_03FF == 0x9100_0021,
                              count & 0xFFE0_001F == 0xD280_0002 else {
                            return nil
                        }
                        let immediate = ((page >> 5) & 0x7FFFF) << 2 | ((page >> 29) & 3)
                        let pages = Int(Int32(bitPattern: immediate << 11) >> 11)
                        return (
                            (offset & ~4095) + pages * 4096 + Int((add >> 10) & 4095),
                            Int((count >> 5) & 0xFFFF)
                        )
                    }
                    let idSlice: (Int, Int)
                    let secretSlice: (Int, Int)
                    if isIntel {
                        guard let idRef = reference(record + 8),
                              let secretRef = reference(record + 26),
                              data[record + 15..<record + 22] == Data([0x48, 0x89, 0x08, 0x48, 0xC7, 0x40, 0x18]),
                              word(record + 33) == 0x1048_8948 else {
                            continue
                        }
                        idSlice = (idRef.0, Int(word(record + 4)))
                        secretSlice = (secretRef.0, Int(word(record + 22)))
                    } else {
                        guard let idRef = reference(record),
                              let secretRef = reference(record + 16),
                              word(record + 28) == 0xA901_0801 else {
                            continue
                        }
                        idSlice = idRef
                        secretSlice = secretRef
                    }
                    guard (30...256).contains(idSlice.1),
                          secretSlice.1 == 35,
                          idSlice.0 >= commandsEnd,
                          idSlice.0 <= textEnd - idSlice.1,
                          secretSlice.0 >= commandsEnd,
                          secretSlice.0 <= textEnd - secretSlice.1,
                          let clientID = String(data: data[idSlice.0..<idSlice.0 + idSlice.1], encoding: .ascii),
                          let clientSecret = String(
                              data: data[secretSlice.0..<secretSlice.0 + secretSlice.1],
                              encoding: .ascii
                          ),
                          clientID.range(
                              of: #"^[0-9]+-[A-Za-z0-9_-]+\.apps\.googleusercontent\.com$"#,
                              options: .regularExpression
                          ) != nil,
                          clientSecret.range(
                              of: #"^GOCSPX-[A-Za-z0-9_-]{28}$"#,
                              options: .regularExpression
                          ) != nil else {
                        continue
                    }
                    let client = AntigravityOAuthClient(clientID: clientID, clientSecret: clientSecret)
                    if clientID == consumerClientID { return client }
                    if fallbackClient == nil { fallbackClient = client }
                }
            }
        }
        return fallbackClient
    }
}

enum ModelUsageSessionCookie {
    static func cursor(fromJWT jwt: String) -> String? {
        guard let userID = JWTUserIdentifier.cursorUserID(from: jwt) else { return nil }
        return "\(userID)%3A%3A\(jwt)"
    }
}

enum JWTUserIdentifier {
    static func cursorUserID(from jwt: String) -> String? {
        guard let payload = decodePayload(jwt),
              let sub = payload["sub"] as? String else {
            return nil
        }
        if let separator = sub.lastIndex(of: "|") {
            let identifier = String(sub[sub.index(after: separator)...])
            return identifier.isEmpty ? sub : identifier
        }
        return sub
    }

    static func decodePayload(_ jwt: String) -> [String: Any]? {
        let parts = jwt.split(separator: ".")
        guard parts.count >= 2 else { return nil }
        var base64 = parts[1]
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let remainder = base64.count % 4
        if remainder > 0 {
            base64.append(String(repeating: "=", count: 4 - remainder))
        }
        guard let data = Data(base64Encoded: base64),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        return json
    }
}

enum CursorIDETokenStore {
    static func accessToken(
        databaseURL: URL,
        fileManager: FileManager = .default
    ) -> String? {
        guard fileManager.fileExists(atPath: databaseURL.path) else { return nil }
        return queryAccessToken(path: databaseURL.path, uriQuery: "mode=ro")
            ?? queryAccessToken(path: databaseURL.path, uriQuery: "immutable=1")
    }

    private static func queryAccessToken(path: String, uriQuery: String) -> String? {
        var database: OpaquePointer?
        var url = URL(fileURLWithPath: path)
        let items = uriQuery
            .split(separator: "&")
            .compactMap { pair -> URLQueryItem? in
                let parts = pair.split(separator: "=", maxSplits: 1).map(String.init)
                guard let name = parts.first else { return nil }
                return URLQueryItem(name: name, value: parts.count > 1 ? parts[1] : nil)
            }
        url.append(queryItems: items)
        guard sqlite3_open_v2(
            url.absoluteString,
            &database,
            SQLITE_OPEN_READONLY | SQLITE_OPEN_URI,
            nil
        ) == SQLITE_OK else {
            if database != nil { sqlite3_close(database) }
            return nil
        }
        defer { sqlite3_close(database) }

        let sql = "SELECT value FROM ItemTable WHERE key = 'cursorAuth/accessToken' LIMIT 1;"
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK else {
            return nil
        }
        defer { sqlite3_finalize(statement) }

        guard sqlite3_step(statement) == SQLITE_ROW else { return nil }
        guard let pointer = sqlite3_column_text(statement, 0) else { return nil }
        let token = String(cString: pointer).trimmingCharacters(in: .whitespacesAndNewlines)
        return token.isEmpty ? nil : token
    }
}

protocol ModelUsageKeychainReading: Sendable {
    func password(service: String, account: String?, allowPrompt: Bool) -> String?
}

extension ModelUsageKeychainReading {
    func password(service: String, account: String?) -> String? {
        password(service: service, account: account, allowPrompt: true)
    }
}

struct ModelUsageKeychainStore: ModelUsageKeychainReading {
    private static let interactionLock = NSLock()

    func password(service: String, account: String?, allowPrompt: Bool) -> String? {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        if let account {
            query[kSecAttrAccount as String] = account
        }

        return Self.interactionLock.withLock {
            if allowPrompt {
                return readPassword(query)
            }

            // The login keychain uses file-based ACLs. The per-query
            // LocalAuthentication setting does not suppress their prompts.
            var previousState = DarwinBoolean(false)
            guard SecKeychainGetUserInteractionAllowed(&previousState) == errSecSuccess,
                  SecKeychainSetUserInteractionAllowed(false) == errSecSuccess else { return nil }
            defer { SecKeychainSetUserInteractionAllowed(previousState.boolValue) }
            return readPassword(query)
        }
    }

    private func readPassword(_ query: [String: Any]) -> String? {
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess, let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .nilIfEmpty
    }
}

private struct OpenAIAuthFilePayload: Decodable {
    var tokens: Tokens?
    var rawAccessToken: String?
    var rawAccountID: String?

    struct Tokens: Decodable {
        var accessToken: String?
        var accountID: String?

        enum CodingKeys: String, CodingKey {
            case accessToken = "access_token"
            case accountID = "account_id"
        }
    }

    enum CodingKeys: String, CodingKey {
        case tokens
        case rawAccessToken = "access_token"
        case rawAccountID = "account_id"
    }

    var accessToken: String? {
        tokens?.accessToken ?? rawAccessToken
    }

    var accountID: String? {
        tokens?.accountID ?? rawAccountID
    }
}

private struct ClaudeAuthFilePayload: Decodable {
    var claudeAiOauth: OAuth?

    struct OAuth: Decodable {
        var accessToken: String?
        var subscriptionType: String?
        var rateLimitTier: String?
    }
}

private struct ClaudeAccountConfigPayload: Decodable {
    var oauthAccount: Account?

    struct Account: Decodable {
        var organizationType: String?
    }
}

private struct AntigravityAuthFilePayload: Decodable {
    var token: NestedToken?
    var accessTokenSnake: String?
    var accessTokenCamel: String?
    var refreshTokenSnake: String?
    var refreshTokenCamel: String?
    var expiry: String?
    var expiryDateMilliseconds: Double?
    var expiresAtMilliseconds: Double?
    var projectIDSnake: String?
    var projectIDCamel: String?
    var clientIDSnake: String?
    var clientIDCamel: String?
    var clientSecretSnake: String?
    var clientSecretCamel: String?

    struct NestedToken: Decodable {
        var accessToken: String?
        var refreshToken: String?
        var expiry: String?

        enum CodingKeys: String, CodingKey {
            case accessToken = "access_token"
            case refreshToken = "refresh_token"
            case expiry
        }
    }

    enum CodingKeys: String, CodingKey {
        case token
        case accessTokenSnake = "access_token"
        case accessTokenCamel = "accessToken"
        case refreshTokenSnake = "refresh_token"
        case refreshTokenCamel = "refreshToken"
        case expiry
        case expiryDateMilliseconds = "expiry_date"
        case expiresAtMilliseconds = "expiresAt"
        case projectIDSnake = "project_id"
        case projectIDCamel = "projectId"
        case clientIDSnake = "client_id"
        case clientIDCamel = "clientId"
        case clientSecretSnake = "client_secret"
        case clientSecretCamel = "clientSecret"
    }

    var resolvedAccessToken: String? {
        (token?.accessToken ?? accessTokenSnake ?? accessTokenCamel)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .nilIfEmpty
    }

    var resolvedRefreshToken: String? {
        (token?.refreshToken ?? refreshTokenSnake ?? refreshTokenCamel)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .nilIfEmpty
    }

    var resolvedExpiryDate: Date? {
        if let iso = token?.expiry ?? expiry,
           let parsed = ModelUsageDateParser.parseISO8601(iso) {
            return parsed
        }
        if let millis = expiryDateMilliseconds ?? expiresAtMilliseconds {
            return Date(timeIntervalSince1970: millis / 1_000)
        }
        return nil
    }

    var resolvedProjectID: String? {
        (projectIDSnake ?? projectIDCamel)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .nilIfEmpty
    }

    var resolvedClientID: String? {
        (clientIDSnake ?? clientIDCamel)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .nilIfEmpty
    }

    var resolvedClientSecret: String? {
        (clientSecretSnake ?? clientSecretCamel)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .nilIfEmpty
    }
}

private struct CursorAuthFilePayload: Decodable {
    var accessToken: String?

    enum CodingKeys: String, CodingKey {
        case accessToken
        case token = "access_token"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        accessToken = try container.decodeIfPresent(String.self, forKey: .accessToken)
            ?? container.decodeIfPresent(String.self, forKey: .token)
    }
}

private extension String {
    var nilIfEmpty: String? {
        isEmpty ? nil : self
    }
}
