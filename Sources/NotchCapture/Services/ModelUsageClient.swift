import Foundation

protocol ModelUsageFetching: Sendable {
    func fetchSnapshot(
        for provider: ModelUsageProvider,
        credential: ModelUsageCredential,
        now: Date,
        userInitiated: Bool
    ) async throws -> ModelUsageSnapshot
}

extension ModelUsageFetching {
    func fetchSnapshot(
        for provider: ModelUsageProvider,
        credential: ModelUsageCredential,
        now: Date
    ) async throws -> ModelUsageSnapshot {
        try await fetchSnapshot(
            for: provider,
            credential: credential,
            now: now,
            userInitiated: false
        )
    }
}

enum ModelUsageFetchError: Equatable, LocalizedError, Sendable {
    case notSignedIn
    case unauthorized
    case rateLimited
    case unavailable
    case unreadable

    var errorDescription: String? {
        switch self {
        case .notSignedIn:
            "Not signed in"
        case .unauthorized:
            "Sign in again to refresh usage"
        case .rateLimited:
            "Usage temporarily rate-limited"
        case .unavailable:
            "Couldn't reach usage"
        case .unreadable:
            "Usage response wasn't readable"
        }
    }

    func statusText(for provider: ModelUsageProvider) -> String {
        switch self {
        case .notSignedIn:
            provider.signInHint
        case .unauthorized:
            switch provider {
            case .openAI: "Sign in with Codex again"
            case .claude: "Sign in with Claude Code again"
            case .antigravity: "Sign in with Antigravity again"
            case .cursor: "Sign in to Cursor again"
            }
        case .rateLimited:
            switch provider {
            case .openAI: "ChatGPT usage temporarily rate-limited"
            case .claude: "Claude usage temporarily rate-limited"
            case .antigravity: "Antigravity usage temporarily rate-limited"
            case .cursor: "Cursor usage temporarily rate-limited"
            }
        case .unavailable:
            switch provider {
            case .openAI: "Couldn't reach ChatGPT usage"
            case .claude: "Couldn't reach Claude usage"
            case .antigravity: "Couldn't reach Antigravity usage"
            case .cursor: "Couldn't reach Cursor usage"
            }
        case .unreadable:
            "Usage response wasn't readable"
        }
    }
}

struct ModelUsageClient: ModelUsageFetching {
    private static let claudeBetaHeader = "oauth-2025-04-20"
    private static let claudeUserAgent = "claude-code/2.1.0"
    private static let antigravityRefreshSafetyWindow: TimeInterval = 60
    private static let antigravityClientMetadata: [String: String] = [
        "ideType": "ANTIGRAVITY",
        "platform": "PLATFORM_UNSPECIFIED",
        "pluginType": "GEMINI",
    ]
    private static let antigravityUserAgent: String = {
        #if arch(arm64)
        return "antigravity/hub/2.9.1 darwin/arm64"
        #else
        return "antigravity/hub/2.9.1 darwin/amd64"
        #endif
    }()

    var session: URLSession
    var openAIUsageURL: URL
    var claudeUsageURL: URL
    var antigravityTokenURL: URL
    var antigravityLoadCodeAssistURL: URL
    var antigravityQuotaSummaryURL: URL
    var antigravityModelsURL: URL
    var antigravityRetrieveQuotaURL: URL
    var cursorUsageURL: URL
    var antigravityClientResolver: @Sendable () -> AntigravityOAuthClient?

    private let runtimeCache = ModelUsageRuntimeCache()

    init(
        session: URLSession = ModelUsageClient.makeEphemeralSession(),
        openAIUsageURL: URL = URL(string: "https://chatgpt.com/backend-api/wham/usage")!,
        claudeUsageURL: URL = URL(string: "https://api.anthropic.com/api/oauth/usage")!,
        antigravityTokenURL: URL = URL(string: "https://oauth2.googleapis.com/token")!,
        antigravityLoadCodeAssistURL: URL = URL(string: "https://cloudcode-pa.googleapis.com/v1internal:loadCodeAssist")!,
        antigravityQuotaSummaryURL: URL = URL(string: "https://daily-cloudcode-pa.googleapis.com/v1internal:retrieveUserQuotaSummary")!,
        antigravityModelsURL: URL = URL(string: "https://cloudcode-pa.googleapis.com/v1internal:fetchAvailableModels")!,
        antigravityRetrieveQuotaURL: URL = URL(string: "https://cloudcode-pa.googleapis.com/v1internal:retrieveUserQuota")!,
        cursorUsageURL: URL = URL(string: "https://cursor.com/api/usage-summary")!,
        antigravityClientResolver: @escaping @Sendable () -> AntigravityOAuthClient? = {
            AntigravityOAuthClientDiscovery.resolve()
        }
    ) {
        self.session = session
        self.openAIUsageURL = openAIUsageURL
        self.claudeUsageURL = claudeUsageURL
        self.antigravityTokenURL = antigravityTokenURL
        self.antigravityLoadCodeAssistURL = antigravityLoadCodeAssistURL
        self.antigravityQuotaSummaryURL = antigravityQuotaSummaryURL
        self.antigravityModelsURL = antigravityModelsURL
        self.antigravityRetrieveQuotaURL = antigravityRetrieveQuotaURL
        self.cursorUsageURL = cursorUsageURL
        self.antigravityClientResolver = antigravityClientResolver
    }

    func fetchSnapshot(
        for provider: ModelUsageProvider,
        credential: ModelUsageCredential,
        now: Date,
        userInitiated: Bool = false
    ) async throws -> ModelUsageSnapshot {
        switch provider {
        case .openAI:
            let (data, _) = try await perform(openAIRequest(credential: credential))
            do {
                return try ModelUsageSnapshotBuilder.openAI(from: data, now: now)
            } catch {
                throw ModelUsageFetchError.unreadable
            }
        case .claude:
            return try await fetchClaudeSnapshot(
                credential: credential,
                now: now,
                userInitiated: userInitiated
            )
        case .antigravity:
            return try await fetchAntigravitySnapshot(
                credential: credential,
                now: now
            )
        case .cursor:
            let (data, _) = try await perform(cursorRequest(credential: credential))
            do {
                return try ModelUsageSnapshotBuilder.cursor(from: data, now: now)
            } catch {
                throw ModelUsageFetchError.unreadable
            }
        }
    }

    private func fetchClaudeSnapshot(
        credential: ModelUsageCredential,
        now: Date,
        userInitiated: Bool
    ) async throws -> ModelUsageSnapshot {
        guard case let .claudeOAuth(accessToken, planName) = credential else {
            throw ModelUsageFetchError.unauthorized
        }
        if !userInitiated, await runtimeCache.isClaudeRateLimited(token: accessToken, now: now) {
            throw ModelUsageFetchError.rateLimited
        }

        var request = URLRequest(url: claudeUsageURL)
        request.httpMethod = "GET"
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(Self.claudeBetaHeader, forHTTPHeaderField: "anthropic-beta")
        request.setValue(Self.claudeUserAgent, forHTTPHeaderField: "User-Agent")

        do {
            let (data, _) = try await perform(request, now: now, rateLimitTokenKey: accessToken)
            await runtimeCache.clearClaudeRateLimit(token: accessToken)
            do {
                return try ModelUsageSnapshotBuilder.claude(from: data, planName: planName, now: now)
            } catch {
                throw ModelUsageFetchError.unreadable
            }
        } catch {
            throw error
        }
    }

    private func fetchAntigravitySnapshot(
        credential: ModelUsageCredential,
        now: Date
    ) async throws -> ModelUsageSnapshot {
        guard case let .antigravityOAuth(auth) = credential else {
            throw ModelUsageFetchError.unauthorized
        }

        let (initialToken, refreshedInitially) = try await resolveAntigravityAccessToken(
            from: auth,
            forceRefresh: false,
            now: now
        )

        do {
            return try await fetchAntigravityQuota(
                accessToken: initialToken,
                auth: auth,
                now: now
            )
        } catch ModelUsageFetchError.unauthorized where !refreshedInitially && auth.refreshToken != nil {
            let (refreshedToken, _) = try await resolveAntigravityAccessToken(
                from: auth,
                forceRefresh: true,
                now: now
            )
            return try await fetchAntigravityQuota(
                accessToken: refreshedToken,
                auth: auth,
                now: now
            )
        }
    }

    private func resolveAntigravityAccessToken(
        from auth: AntigravityOAuthCredential,
        forceRefresh: Bool,
        now: Date
    ) async throws -> (token: String, didRefresh: Bool) {
        if !forceRefresh {
            if let refreshToken = auth.refreshToken,
               let cached = await runtimeCache.cachedAntigravityToken(
                   forRefreshToken: refreshToken,
                   now: now,
                   safetyWindow: Self.antigravityRefreshSafetyWindow
               ) {
                return (cached, false)
            }

            let isStillFresh = auth.expiresAt.map {
                $0.timeIntervalSince(now) > Self.antigravityRefreshSafetyWindow
            } ?? true
            if !auth.accessToken.isEmpty && isStillFresh {
                return (auth.accessToken, false)
            }
        }

        guard let refreshToken = auth.refreshToken, !refreshToken.isEmpty else {
            if !forceRefresh, !auth.accessToken.isEmpty {
                return (auth.accessToken, false)
            }
            throw ModelUsageFetchError.unauthorized
        }

        let oauthClient = try await resolveAntigravityOAuthClient(from: auth)
        var request = URLRequest(url: antigravityTokenURL)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = Self.formURLEncodedBody([
            ("client_id", oauthClient.clientID),
            ("client_secret", oauthClient.clientSecret),
            ("refresh_token", refreshToken),
            ("grant_type", "refresh_token"),
        ])

        let (data, _) = try await perform(request, now: now)
        guard let payload = try? JSONDecoder().decode(GoogleTokenRefreshResponse.self, from: data),
              let newToken = payload.accessToken?.trimmingCharacters(in: .whitespacesAndNewlines),
              !newToken.isEmpty else {
            throw ModelUsageFetchError.unreadable
        }
        let expiresIn = payload.expiresIn ?? 3_600
        let expiresAt = now.addingTimeInterval(expiresIn)
        await runtimeCache.storeAntigravityToken(
            accessToken: newToken,
            expiresAt: expiresAt,
            forRefreshToken: refreshToken
        )
        return (newToken, true)
    }

    private func resolveAntigravityOAuthClient(
        from auth: AntigravityOAuthCredential
    ) async throws -> AntigravityOAuthClient {
        if let clientID = auth.clientID, !clientID.isEmpty,
           let clientSecret = auth.clientSecret, !clientSecret.isEmpty {
            return AntigravityOAuthClient(clientID: clientID, clientSecret: clientSecret)
        }
        if let cached = await runtimeCache.cachedAntigravityClient() {
            return cached
        }
        guard let discovered = antigravityClientResolver() else {
            throw ModelUsageFetchError.unauthorized
        }
        await runtimeCache.storeAntigravityClient(discovered)
        return discovered
    }

    private func fetchAntigravityQuota(
        accessToken: String,
        auth: AntigravityOAuthCredential,
        now: Date
    ) async throws -> ModelUsageSnapshot {
        let cacheKey = auth.refreshToken ?? accessToken
        var projectID = auth.projectID
        if projectID == nil {
            projectID = await runtimeCache.cachedAntigravityProjectID(forKey: cacheKey)
        }
        var planName: String?

        do {
            let assistData = try await performAntigravityPOST(
                url: antigravityLoadCodeAssistURL,
                accessToken: accessToken,
                body: ["metadata": Self.antigravityClientMetadata],
                now: now
            )
            if let assist = try? JSONDecoder().decode(AntigravityCodeAssistPayload.self, from: assistData) {
                if let resolvedProject = assist.projectID {
                    projectID = resolvedProject
                    await runtimeCache.storeAntigravityProjectID(resolvedProject, forKey: cacheKey)
                }
                planName = assist.resolvedPlanName
            }
        } catch let error as ModelUsageFetchError where error == .unauthorized || error == .rateLimited {
            throw error
        } catch {
            // Continue to quota endpoints with any known project ID if bootstrap metadata fails transiently.
        }

        let projectBody: [String: Any] = projectID.map { ["project": $0] } ?? [:]

        // Prefer the grouped quota summary (5-hour and weekly buckets per family).
        do {
            let summaryData = try await performAntigravityPOST(
                url: antigravityQuotaSummaryURL,
                accessToken: accessToken,
                body: projectBody,
                now: now
            )
            if let snapshot = try? ModelUsageSnapshotBuilder.antigravityQuotaSummary(
                from: summaryData,
                planName: planName,
                now: now
            ) {
                return snapshot
            }
        } catch let error as ModelUsageFetchError where error == .unauthorized || error == .rateLimited {
            throw error
        } catch {
            // Fall through to model-level quota endpoints when summary is unavailable.
        }

        do {
            let modelsData = try await performAntigravityPOST(
                url: antigravityModelsURL,
                accessToken: accessToken,
                body: projectBody,
                now: now
            )
            let snapshot = try ModelUsageSnapshotBuilder.antigravityModels(
                from: modelsData,
                planName: planName,
                now: now
            )
            // Unonboarded tokens can receive all-100% model availability; verify with retrieveUserQuota.
            let allFull = !snapshot.meters.isEmpty && snapshot.meters.allSatisfy {
                ($0.remainingFraction ?? 0) >= 0.999
            }
            if allFull {
                if let verifiedData = try? await performAntigravityPOST(
                    url: antigravityRetrieveQuotaURL,
                    accessToken: accessToken,
                    body: projectBody,
                    now: now
                ),
                   let verifiedSnapshot = try? ModelUsageSnapshotBuilder.antigravityQuotaBuckets(
                       from: verifiedData,
                       planName: planName,
                       now: now
                   ) {
                    return verifiedSnapshot
                }
            }
            return snapshot
        } catch let error as ModelUsageFetchError where error == .rateLimited {
            throw error
        } catch {
            // Last fallback: retrieveUserQuota buckets directly (e.g. if fetchAvailableModels returned 403).
            let bucketsData = try await performAntigravityPOST(
                url: antigravityRetrieveQuotaURL,
                accessToken: accessToken,
                body: projectBody,
                now: now
            )
            do {
                return try ModelUsageSnapshotBuilder.antigravityQuotaBuckets(
                    from: bucketsData,
                    planName: planName,
                    now: now
                )
            } catch {
                throw ModelUsageFetchError.unreadable
            }
        }
    }

    private func performAntigravityPOST(
        url: URL,
        accessToken: String,
        body: [String: Any],
        now: Date
    ) async throws -> Data {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(Self.antigravityUserAgent, forHTTPHeaderField: "User-Agent")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, _) = try await perform(request, now: now)
        return data
    }

    private func openAIRequest(credential: ModelUsageCredential) throws -> URLRequest {
        guard case let .bearer(token, accountID) = credential else {
            throw ModelUsageFetchError.unauthorized
        }
        var request = URLRequest(url: openAIUsageURL)
        request.httpMethod = "GET"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let accountID, !accountID.isEmpty {
            request.setValue(accountID, forHTTPHeaderField: "ChatGPT-Account-Id")
        }
        return request
    }

    private func cursorRequest(credential: ModelUsageCredential) throws -> URLRequest {
        guard case let .sessionCookie(cookie) = credential else {
            throw ModelUsageFetchError.unauthorized
        }
        var request = URLRequest(url: cursorUsageURL)
        request.httpMethod = "GET"
        request.setValue("WorkosCursorSessionToken=\(cookie)", forHTTPHeaderField: "Cookie")
        request.setValue("https://cursor.com", forHTTPHeaderField: "Origin")
        request.setValue("https://cursor.com/dashboard", forHTTPHeaderField: "Referer")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(
            "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Safari/605.1.15",
            forHTTPHeaderField: "User-Agent"
        )
        return request
    }

    private func perform(
        _ request: URLRequest,
        now: Date = .now,
        rateLimitTokenKey: String? = nil
    ) async throws -> (Data, HTTPURLResponse) {
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw ModelUsageFetchError.unavailable
        }
        guard let http = response as? HTTPURLResponse else {
            throw ModelUsageFetchError.unavailable
        }
        switch http.statusCode {
        case 200...299:
            return (data, http)
        case 401, 403:
            throw ModelUsageFetchError.unauthorized
        case 429:
            if let rateLimitTokenKey {
                let retryAfter = Self.retryAfterDate(from: http, now: now)
                await runtimeCache.recordClaudeRateLimit(
                    token: rateLimitTokenKey,
                    retryAfter: retryAfter,
                    now: now
                )
            }
            throw ModelUsageFetchError.rateLimited
        default:
            throw ModelUsageFetchError.unavailable
        }
    }

    private static func retryAfterDate(from response: HTTPURLResponse, now: Date) -> Date? {
        guard let raw = response.value(forHTTPHeaderField: "Retry-After")?
            .trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else {
            return nil
        }
        if let seconds = TimeInterval(raw), seconds >= 0 {
            return now.addingTimeInterval(seconds)
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "EEE',' dd MMM yyyy HH':'mm':'ss zzz"
        return formatter.date(from: raw)
    }

    private static func formURLEncodedBody(_ pairs: [(String, String)]) -> Data {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        let encoded = pairs.map { key, value in
            let encodedKey = key.addingPercentEncoding(withAllowedCharacters: allowed) ?? key
            let encodedValue = value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
            return "\(encodedKey)=\(encodedValue)"
        }.joined(separator: "&")
        return Data(encoded.utf8)
    }

    static func makeEphemeralSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 8
        configuration.timeoutIntervalForResource = 12
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        return URLSession(configuration: configuration)
    }
}

private actor ModelUsageRuntimeCache {
    private static let defaultClaudeCooldown: TimeInterval = 180

    private struct CachedToken {
        var accessToken: String
        var expiresAt: Date
    }

    private var claudeBlockedUntil: [String: Date] = [:]
    private var antigravityTokens: [String: CachedToken] = [:]
    private var antigravityProjects: [String: String] = [:]
    private var antigravityClient: AntigravityOAuthClient?

    func isClaudeRateLimited(token: String, now: Date) -> Bool {
        guard let blockedUntil = claudeBlockedUntil[token] else { return false }
        if blockedUntil <= now {
            claudeBlockedUntil.removeValue(forKey: token)
            return false
        }
        return true
    }

    func recordClaudeRateLimit(token: String, retryAfter: Date?, now: Date) {
        let fallback = now.addingTimeInterval(Self.defaultClaudeCooldown)
        let candidate = (retryAfter != nil && retryAfter! > now) ? retryAfter! : fallback
        if let existing = claudeBlockedUntil[token], existing > candidate {
            return
        }
        claudeBlockedUntil[token] = candidate
    }

    func clearClaudeRateLimit(token: String) {
        claudeBlockedUntil.removeValue(forKey: token)
    }

    func cachedAntigravityToken(
        forRefreshToken refreshToken: String,
        now: Date,
        safetyWindow: TimeInterval
    ) -> String? {
        guard let cached = antigravityTokens[refreshToken] else { return nil }
        guard cached.expiresAt.timeIntervalSince(now) > safetyWindow else {
            antigravityTokens.removeValue(forKey: refreshToken)
            return nil
        }
        return cached.accessToken
    }

    func storeAntigravityToken(
        accessToken: String,
        expiresAt: Date,
        forRefreshToken refreshToken: String
    ) {
        antigravityTokens[refreshToken] = CachedToken(
            accessToken: accessToken,
            expiresAt: expiresAt
        )
    }

    func cachedAntigravityProjectID(forKey key: String) -> String? {
        antigravityProjects[key]
    }

    func storeAntigravityProjectID(_ projectID: String, forKey key: String) {
        antigravityProjects[key] = projectID
    }

    func cachedAntigravityClient() -> AntigravityOAuthClient? {
        antigravityClient
    }

    func storeAntigravityClient(_ client: AntigravityOAuthClient) {
        antigravityClient = client
    }
}

private struct GoogleTokenRefreshResponse: Decodable {
    var accessToken: String?
    var expiresIn: Double?

    enum CodingKeys: String, CodingKey {
        case accessToken = "access_token"
        case expiresIn = "expires_in"
    }
}

private struct AntigravityCodeAssistPayload: Decodable {
    var planInfo: PlanInfo?
    var currentTier: Tier?
    var paidTier: Tier?
    var cloudaicompanionProject: ProjectReference?

    struct PlanInfo: Decodable {
        var planType: String?
    }

    struct Tier: Decodable {
        var id: String?
        var name: String?
    }

    struct ProjectReference: Decodable {
        var value: String?

        enum CodingKeys: String, CodingKey {
            case id
            case projectId
        }

        init(from decoder: Decoder) throws {
            let single = try decoder.singleValueContainer()
            if let text = try? single.decode(String.self) {
                value = text
                return
            }
            let keyed = try decoder.container(keyedBy: CodingKeys.self)
            value = try keyed.decodeIfPresent(String.self, forKey: .id)
                ?? keyed.decodeIfPresent(String.self, forKey: .projectId)
        }
    }

    var projectID: String? {
        guard let trimmed = cloudaicompanionProject?.value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }

    var resolvedPlanName: String? {
        if let paid = paidTier {
            if let name = paid.name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
                return ModelUsageFormatting.antigravityPlanDisplayName(name)
            }
            if let id = paid.id?.trimmingCharacters(in: .whitespacesAndNewlines), !id.isEmpty {
                return "Paid"
            }
        }
        if let planType = planInfo?.planType?.trimmingCharacters(in: .whitespacesAndNewlines),
           !planType.isEmpty {
            return ModelUsageFormatting.antigravityPlanDisplayName(planType)
        }
        if let tierID = currentTier?.id?.trimmingCharacters(in: .whitespacesAndNewlines),
           !tierID.isEmpty {
            if tierID == "standard-tier" { return "Paid" }
            if tierID == "free-tier" { return "Free" }
            if tierID == "legacy-tier" { return "Legacy" }
        }
        return ModelUsageFormatting.antigravityPlanDisplayName(currentTier?.name)
    }
}
