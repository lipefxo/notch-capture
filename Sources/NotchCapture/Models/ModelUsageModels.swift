import Foundation

enum ModelUsageProvider: String, CaseIterable, Identifiable, Sendable {
    case openAI
    case claude
    case antigravity
    case cursor

    // Keep Cursor support available while its integration is disconnected.
    static let connectedProviders: [ModelUsageProvider] = [.openAI, .claude, .antigravity]

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .openAI: "OpenAI"
        case .claude: "Claude"
        case .antigravity: "Antigravity"
        case .cursor: "Cursor"
        }
    }

    var symbolName: String {
        switch self {
        case .openAI: "sparkles"
        case .claude: "sun.max.fill"
        case .antigravity: "arrow.up.circle"
        case .cursor: "chevron.left.forwardslash.chevron.right"
        }
    }

    var logoResourceName: String {
        switch self {
        case .openAI: "openai"
        case .claude: "claude"
        case .antigravity: "antigravity"
        case .cursor: "cursor"
        }
    }

    var signInHint: String {
        switch self {
        case .openAI:
            "Sign in with Codex to see remaining ChatGPT usage"
        case .claude:
            "Sign in with Claude Code to see remaining Claude usage"
        case .antigravity:
            "Connect your Antigravity sign-in to see remaining plan usage"
        case .cursor:
            "Sign in to Cursor to see remaining plan usage"
        }
    }
}

enum ModelUsageConnectionState: Equatable, Sendable {
    case notSignedIn
    case loading
    case loaded(ModelUsageSnapshot)
    case failed(String)

    var statusText: String {
        switch self {
        case .notSignedIn:
            "Not signed in"
        case .loading:
            "Checking remaining usage…"
        case let .loaded(snapshot):
            snapshot.statusText
        case let .failed(message):
            message
        }
    }

    var isRecoverable: Bool {
        switch self {
        case .failed:
            true
        default:
            false
        }
    }

    var snapshot: ModelUsageSnapshot? {
        if case let .loaded(snapshot) = self { return snapshot }
        return nil
    }
}

struct ModelUsageMeter: Equatable, Identifiable, Sendable {
    var id: String
    var title: String
    /// Remaining quota in 0...1 when a percentage is known.
    var remainingFraction: Double?
    var usedText: String?
    var remainingText: String
    var resetsText: String?

    var usedFraction: Double? {
        remainingFraction.map { min(1, max(0, 1 - $0)) }
    }
}

struct ModelUsageSnapshot: Equatable, Sendable {
    var planName: String?
    var headline: String
    var detail: String
    var remainingFraction: Double?
    var meters: [ModelUsageMeter]
    var fetchedAt: Date

    var statusText: String {
        if let planName, !planName.isEmpty {
            return "\(planName) · \(headline)"
        }
        return headline
    }

    var compactText: String {
        if let remainingFraction {
            return "\(ModelUsageFormatting.formattedPercent(remainingFraction * 100))%"
        }
        return headline
    }
}

struct ModelUsageProviderState: Equatable, Sendable {
    var connection: ModelUsageConnectionState
    var isRefreshing: Bool

    static let empty = ModelUsageProviderState(connection: .notSignedIn, isRefreshing: false)

    var statusText: String { connection.statusText }
    var isBusy: Bool {
        isRefreshing || connection == .loading
    }
}

struct ModelUsageViewState: Equatable, Sendable {
    var openAI: ModelUsageProviderState = .empty
    var claude: ModelUsageProviderState = .empty
    var antigravity: ModelUsageProviderState = .empty
    var cursor: ModelUsageProviderState = .empty

    static let empty = ModelUsageViewState()

    subscript(provider: ModelUsageProvider) -> ModelUsageProviderState {
        get {
            switch provider {
            case .openAI: openAI
            case .claude: claude
            case .antigravity: antigravity
            case .cursor: cursor
            }
        }
        set {
            switch provider {
            case .openAI: openAI = newValue
            case .claude: claude = newValue
            case .antigravity: antigravity = newValue
            case .cursor: cursor = newValue
            }
        }
    }

    var compactSummaries: [String] {
        ModelUsageProvider.connectedProviders.compactMap { provider in
            guard let snapshot = self[provider].connection.snapshot else { return nil }
            return "\(provider.displayName) \(snapshot.compactText)"
        }
    }

    var compactSummary: String? {
        let summaries = compactSummaries
        guard !summaries.isEmpty else { return nil }
        return summaries.joined(separator: " · ")
    }

    var showsUtilityMeters: Bool {
        ModelUsageProvider.connectedProviders.contains { provider in
            switch self[provider].connection {
            case .notSignedIn:
                false
            case .loading, .loaded, .failed:
                true
            }
        }
    }

    static let preview = ModelUsageViewState(
        openAI: ModelUsageProviderState(
            connection: .loaded(
                ModelUsageSnapshot(
                    planName: "Plus",
                    headline: "68% left this session",
                    detail: "Weekly 76% left · resets Thursday",
                    remainingFraction: 0.68,
                    meters: [
                        ModelUsageMeter(
                            id: "session",
                            title: "5h",
                            remainingFraction: 0.68,
                            usedText: "32% used",
                            remainingText: "68% left",
                            resetsText: "Resets in 2h"
                        ),
                        ModelUsageMeter(
                            id: "weekly",
                            title: "Weekly",
                            remainingFraction: 0.76,
                            usedText: "24% used",
                            remainingText: "76% left",
                            resetsText: "Resets Thursday"
                        ),
                    ],
                    fetchedAt: Date(timeIntervalSince1970: 1_700_000_000)
                )
            ),
            isRefreshing: false
        ),
        claude: ModelUsageProviderState(
            connection: .loaded(
                ModelUsageSnapshot(
                    planName: "Max",
                    headline: "74% left this session",
                    detail: "Weekly 81% left · resets in 3h",
                    remainingFraction: 0.74,
                    meters: [
                        ModelUsageMeter(
                            id: "session",
                            title: "5h",
                            remainingFraction: 0.74,
                            usedText: "26% used",
                            remainingText: "74% left",
                            resetsText: "Resets in 3h"
                        ),
                        ModelUsageMeter(
                            id: "weekly",
                            title: "Weekly",
                            remainingFraction: 0.81,
                            usedText: "19% used",
                            remainingText: "81% left",
                            resetsText: "Resets Monday"
                        ),
                    ],
                    fetchedAt: Date(timeIntervalSince1970: 1_700_000_000)
                )
            ),
            isRefreshing: false
        ),
        antigravity: ModelUsageProviderState(
            connection: .loaded(
                ModelUsageSnapshot(
                    planName: "Pro",
                    headline: "82% left · Gemini 5h",
                    detail: "Gemini weekly 88% left · resets in 4h",
                    remainingFraction: 0.82,
                    meters: [
                        ModelUsageMeter(
                            id: "gemini-5h",
                            title: "Gemini 5h",
                            remainingFraction: 0.82,
                            usedText: "18% used",
                            remainingText: "82% left",
                            resetsText: "Resets in 4h"
                        ),
                        ModelUsageMeter(
                            id: "gemini-weekly",
                            title: "Gemini weekly",
                            remainingFraction: 0.88,
                            usedText: "12% used",
                            remainingText: "88% left",
                            resetsText: "Resets Friday"
                        ),
                    ],
                    fetchedAt: Date(timeIntervalSince1970: 1_700_000_000)
                )
            ),
            isRefreshing: false
        ),
        cursor: ModelUsageProviderState(
            connection: .loaded(
                ModelUsageSnapshot(
                    planName: "Pro",
                    headline: "38% left",
                    detail: "Resets Sep 14",
                    remainingFraction: 0.38,
                    meters: [
                        ModelUsageMeter(
                            id: "plan",
                            title: "Plan",
                            remainingFraction: 0.38,
                            usedText: "1,240 of 2,000",
                            remainingText: "760 left",
                            resetsText: "Resets Sep 14"
                        ),
                        ModelUsageMeter(
                            id: "auto",
                            title: "Cursor Models",
                            remainingFraction: 0.42,
                            usedText: nil,
                            remainingText: "42% left",
                            resetsText: nil
                        ),
                        ModelUsageMeter(
                            id: "api",
                            title: "Other Models",
                            remainingFraction: 0.31,
                            usedText: nil,
                            remainingText: "31% left",
                            resetsText: nil
                        ),
                    ],
                    fetchedAt: Date(timeIntervalSince1970: 1_700_000_000)
                )
            ),
            isRefreshing: false
        )
    )
}

enum ModelUsageDateParser {
    /// Parses ISO-8601 timestamps including microsecond and nanosecond fractional
    /// precision emitted by Anthropic and Google Go services, with numeric epoch
    /// seconds accepted as a fallback.
    static func parseISO8601(_ raw: String?) -> Date? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return nil
        }
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = iso.date(from: trimmed) { return date }

        let normalized = normalizeFractionalSeconds(trimmed)
        if normalized != trimmed, let date = iso.date(from: normalized) {
            return date
        }

        iso.formatOptions = [.withInternetDateTime]
        if let date = iso.date(from: trimmed) { return date }

        if let seconds = Double(trimmed), seconds > 1_000_000_000 {
            return Date(timeIntervalSince1970: seconds)
        }
        return nil
    }

    private static func normalizeFractionalSeconds(_ raw: String) -> String {
        guard let dotIndex = raw.firstIndex(of: ".") else { return raw }
        let afterDot = raw.index(after: dotIndex)
        var fractionEnd = afterDot
        while fractionEnd < raw.endIndex, raw[fractionEnd].isNumber {
            fractionEnd = raw.index(after: fractionEnd)
        }
        let digits = raw[afterDot..<fractionEnd]
        guard !digits.isEmpty else { return raw }
        let millis: String
        if digits.count >= 3 {
            millis = String(digits.prefix(3))
        } else {
            millis = digits + String(repeating: "0", count: 3 - digits.count)
        }
        return String(raw[..<dotIndex]) + "." + millis + String(raw[fractionEnd...])
    }
}

enum ModelUsageFormatting {
    static func remainingPercentText(_ usedPercent: Double) -> String {
        let remaining = remainingPercent(fromUsedPercent: usedPercent)
        return "\(formattedPercent(remaining))% left"
    }

    static func usedPercentText(_ usedPercent: Double) -> String {
        "\(formattedPercent(usedPercent))% used"
    }

    static func remainingPercent(fromUsedPercent usedPercent: Double) -> Double {
        min(100, max(0, 100 - usedPercent))
    }

    static func remainingFraction(fromUsedPercent usedPercent: Double) -> Double {
        remainingPercent(fromUsedPercent: usedPercent) / 100
    }

    static func formattedPercent(_ value: Double) -> String {
        if abs(value.rounded() - value) < 0.05 {
            return String(Int(value.rounded()))
        }
        return String(format: "%g", (value * 10).rounded() / 10)
    }

    static func formattedCount(_ value: Double) -> String {
        let formatter = NumberFormatter()
        formatter.locale = Locale(identifier: "en_US")
        formatter.numberStyle = .decimal
        formatter.maximumFractionDigits = abs(value.rounded() - value) < 0.05 ? 0 : 2
        return formatter.string(from: NSNumber(value: value)) ?? String(format: "%g", value)
    }

    static func formattedCurrency(_ cents: Double, currencyCode: String = "USD") -> String {
        let dollars = cents / 100
        let formatter = NumberFormatter()
        formatter.locale = Locale(identifier: "en_US")
        formatter.numberStyle = .currency
        formatter.currencyCode = currencyCode
        formatter.maximumFractionDigits = dollars >= 10 && abs(dollars.rounded() - dollars) < 0.005 ? 0 : 2
        return formatter.string(from: NSNumber(value: dollars)) ?? String(format: "$%.2f", dollars)
    }

    static func windowTitle(limitWindowSeconds: Double?) -> String {
        guard let limitWindowSeconds, limitWindowSeconds > 0 else { return "Usage" }
        if abs(limitWindowSeconds - 18_000) < 60 {
            return "5h"
        }
        if abs(limitWindowSeconds - 604_800) < 3_600 {
            return "Weekly"
        }
        if limitWindowSeconds < 3_600 {
            return "\(Int((limitWindowSeconds / 60).rounded()))m"
        }
        if limitWindowSeconds < 86_400 {
            let hours = (limitWindowSeconds / 3_600).rounded()
            return "\(Int(hours))h"
        }
        let days = (limitWindowSeconds / 86_400).rounded()
        return "\(Int(days))d"
    }

    static func resetsText(at date: Date?, now: Date) -> String? {
        guard let date else { return nil }
        let remaining = date.timeIntervalSince(now)
        if remaining <= 0 {
            return "Resets soon"
        }
        if remaining < 3_600 {
            let minutes = max(1, Int((remaining / 60).rounded()))
            return "Resets in \(minutes)m"
        }
        if remaining < 86_400 {
            let hours = Int(remaining / 3_600)
            let minutes = Int(remaining.truncatingRemainder(dividingBy: 3_600) / 60)
            if minutes == 0 {
                return "Resets in \(hours)h"
            }
            return "Resets in \(hours)h \(minutes)m"
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.setLocalizedDateFormatFromTemplate("MMMd")
        return "Resets \(formatter.string(from: date))"
    }

    static func planDisplayName(_ raw: String?) -> String? {
        guard let raw, !raw.isEmpty else { return nil }
        return raw.lowercased().capitalized(with: Locale(identifier: "en_US"))
    }

    static func claudePlanDisplayName(
        subscriptionType: String?,
        rateLimitTier: String?,
        organizationType: String? = nil
    ) -> String? {
        let tierWords = normalizedWords(rateLimitTier)
        let candidates = [subscriptionType, rateLimitTier, organizationType]
        let allWords = candidates.flatMap(normalizedWords)

        if allWords.contains("max") {
            if let maxIndex = tierWords.firstIndex(of: "max"),
               tierWords.indices.contains(maxIndex + 1) {
                let multiplier = tierWords[maxIndex + 1]
                if multiplier.last == "x", Int(multiplier.dropLast()) != nil {
                    return "Max \(multiplier)"
                }
            }
            return "Max"
        }
        if allWords.contains("ultra") { return "Ultra" }
        if allWords.contains("pro") { return "Pro" }
        if allWords.contains("team") { return "Team" }
        if allWords.contains("enterprise") { return "Enterprise" }
        if let subscriptionType = subscriptionType?.trimmingCharacters(in: .whitespacesAndNewlines),
           !subscriptionType.isEmpty {
            return planDisplayName(subscriptionType)
        }
        return nil
    }

    static func antigravityPlanDisplayName(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return nil
        }
        let lowercased = trimmed.lowercased()
        let words = normalizedWords(trimmed)
        if words.contains("ultra") { return "Ultra" }
        if words.contains("pro") { return "Pro" }
        if lowercased == "standard-tier" || lowercased == "paid" { return "Paid" }
        if lowercased == "free-tier" || lowercased == "free" { return "Free" }
        if lowercased == "legacy-tier" || lowercased == "legacy" { return "Legacy" }
        if lowercased == "workspace" { return "Workspace" }
        return trimmed
    }

    private static func normalizedWords(_ text: String?) -> [String] {
        guard let text else { return [] }
        return text
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            .map(String.init)
    }
}

enum ModelUsageSnapshotBuilder {
    static func openAI(
        from data: Data,
        now: Date = .now
    ) throws -> ModelUsageSnapshot {
        let payload = try JSONDecoder().decode(OpenAIUsagePayload.self, from: data)
        return openAI(from: payload, now: now)
    }

    static func claude(
        from data: Data,
        planName: String? = nil,
        now: Date = .now
    ) throws -> ModelUsageSnapshot {
        let payload = try JSONDecoder().decode(ClaudeUsagePayload.self, from: data)
        return try claude(from: payload, planName: planName, now: now)
    }

    static func antigravityQuotaSummary(
        from data: Data,
        planName: String? = nil,
        now: Date = .now
    ) throws -> ModelUsageSnapshot {
        let payload = try JSONDecoder().decode(AntigravityQuotaSummaryResponse.self, from: data)
        return try antigravityQuotaSummary(from: payload, planName: planName, now: now)
    }

    static func antigravityModels(
        from data: Data,
        planName: String? = nil,
        now: Date = .now
    ) throws -> ModelUsageSnapshot {
        let payload = try JSONDecoder().decode(AntigravityModelsResponse.self, from: data)
        return try antigravityModels(from: payload, planName: planName, now: now)
    }

    static func antigravityQuotaBuckets(
        from data: Data,
        planName: String? = nil,
        now: Date = .now
    ) throws -> ModelUsageSnapshot {
        let payload = try JSONDecoder().decode(AntigravityQuotaBucketsResponse.self, from: data)
        return try antigravityQuotaBuckets(from: payload, planName: planName, now: now)
    }

    static func cursor(
        from data: Data,
        now: Date = .now
    ) throws -> ModelUsageSnapshot {
        let payload = try JSONDecoder().decode(CursorUsagePayload.self, from: data)
        return cursor(from: payload, now: now)
    }

    static func openAI(
        from payload: OpenAIUsagePayload,
        now: Date = .now
    ) -> ModelUsageSnapshot {
        let planName = ModelUsageFormatting.planDisplayName(payload.planType)
        var meters: [ModelUsageMeter] = []

        if let window = payload.rateLimit?.primaryWindow {
            meters.append(meter(from: window, id: "session", now: now))
        }
        if let window = payload.rateLimit?.secondaryWindow {
            meters.append(meter(from: window, id: "weekly", now: now))
        }

        if let credits = payload.credits, credits.hasCredits == true || credits.balance != nil {
            if credits.unlimited == true {
                meters.append(
                    ModelUsageMeter(
                        id: "credits",
                        title: "Credits",
                        remainingFraction: 1,
                        usedText: nil,
                        remainingText: "Unlimited",
                        resetsText: nil
                    )
                )
            } else if let balance = credits.balance {
                meters.append(
                    ModelUsageMeter(
                        id: "credits",
                        title: "Credits",
                        remainingFraction: nil,
                        usedText: nil,
                        remainingText: "\(formattedOpenAICreditBalance(balance)) left",
                        resetsText: nil
                    )
                )
            }
        }

        let headlineMeter = meters.first
        let headline = headlineMeter?.remainingText ?? "Usage available"
        var detailParts: [String] = []
        if meters.count > 1 {
            let secondary = meters[1]
            detailParts.append("\(secondary.title) \(secondary.remainingText)")
        }
        if let resets = headlineMeter?.resetsText {
            detailParts.append(resets.lowercased())
        }

        return ModelUsageSnapshot(
            planName: planName,
            headline: headlineMeter?.id == "session"
                ? "\(headline) this session"
                : headline,
            detail: detailParts.isEmpty ? (planName ?? "ChatGPT") : detailParts.joined(separator: " · "),
            remainingFraction: headlineMeter?.remainingFraction,
            meters: meters,
            fetchedAt: now
        )
    }

    static func claude(
        from payload: ClaudeUsagePayload,
        planName: String? = nil,
        now: Date = .now
    ) throws -> ModelUsageSnapshot {
        var meters: [ModelUsageMeter] = []

        if let session = payload.fiveHour, session.utilization != nil {
            meters.append(claudeWindowMeter(from: session, id: "session", title: "5h", now: now))
        }
        if let weekly = payload.sevenDay ?? payload.sevenDayOAuthApps, weekly.utilization != nil {
            meters.append(claudeWindowMeter(from: weekly, id: "weekly", title: "Weekly", now: now))
        }
        if let sonnet = payload.sevenDaySonnet, sonnet.utilization != nil {
            meters.append(claudeWindowMeter(from: sonnet, id: "sonnet", title: "Sonnet", now: now))
        }
        if let opus = payload.sevenDayOpus, opus.utilization != nil {
            meters.append(claudeWindowMeter(from: opus, id: "opus", title: "Opus", now: now))
        }
        if let extra = payload.extraUsage, extra.isEnabled == true,
           let extraMeter = claudeExtraUsageMeter(from: extra) {
            meters.append(extraMeter)
        }

        guard !meters.isEmpty else {
            throw DecodingError.dataCorrupted(
                DecodingError.Context(
                    codingPath: [],
                    debugDescription: "Claude usage response contained no active quota windows"
                )
            )
        }

        // Surface an exhausted weekly cap even if the short 5h window still reports room.
        let exhaustedWeekly = meters.first {
            $0.id == "weekly" && ($0.remainingFraction ?? 1) <= 0.0005
        }
        let headlineMeter = exhaustedWeekly ?? meters.first!
        let headline: String
        switch headlineMeter.id {
        case "session":
            headline = "\(headlineMeter.remainingText) this session"
        case "weekly":
            headline = "\(headlineMeter.remainingText) this week"
        default:
            headline = headlineMeter.remainingText
        }

        var detailParts: [String] = []
        if let secondary = meters.first(where: { $0.id != headlineMeter.id }) {
            detailParts.append("\(secondary.title) \(secondary.remainingText)")
        }
        if let resets = headlineMeter.resetsText {
            detailParts.append(resets.lowercased())
        }

        return ModelUsageSnapshot(
            planName: planName,
            headline: headline,
            detail: detailParts.isEmpty ? (planName ?? "Claude") : detailParts.joined(separator: " · "),
            remainingFraction: headlineMeter.remainingFraction,
            meters: meters,
            fetchedAt: now
        )
    }

    static func antigravityQuotaSummary(
        from response: AntigravityQuotaSummaryResponse,
        planName: String? = nil,
        now: Date = .now
    ) throws -> ModelUsageSnapshot {
        if let code = response.code, !code.isOK {
            throw DecodingError.dataCorrupted(
                DecodingError.Context(
                    codingPath: [],
                    debugDescription: "Antigravity quota summary returned non-OK code"
                )
            )
        }

        let groups = response.resolvedGroups
        struct Candidate {
            var meter: ModelUsageMeter
            var familyTitle: String
            var isSession: Bool
            var groupRank: Int
            var bucketRank: Int
        }

        var candidates: [Candidate] = []
        var distinctFamilies = Set<String>()

        for group in groups {
            let familyTitle = antigravityGroupTitle(group.displayName ?? group.name)
            let groupRank = antigravityGroupRank(familyTitle)
            for bucket in group.buckets ?? [] {
                guard bucket.disabled != true,
                      let rawFraction = bucket.resolvedRemainingFraction else {
                    continue
                }
                let clamped = min(1, max(0, rawFraction))
                let usedPercent = (1 - clamped) * 100
                let cadence = antigravityBucketCadence(bucket)
                let isSession = cadence == .session
                let bucketRank: Int = switch cadence {
                case .session: 0
                case .weekly: 1
                case .other: 2
                }
                let cadenceTitle: String = switch cadence {
                case .session: "5h"
                case .weekly: "weekly"
                case .other: (bucket.displayName ?? bucket.name ?? "usage")
                }
                let bucketID = (bucket.bucketId ?? bucket.id ?? "\(familyTitle)-\(cadenceTitle)")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let resetDate = ModelUsageDateParser.parseISO8601(bucket.resetTime)
                let resetsText = ModelUsageFormatting.resetsText(at: resetDate, now: now)
                    ?? bucket.description?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty

                distinctFamilies.insert(familyTitle)
                candidates.append(
                    Candidate(
                        meter: ModelUsageMeter(
                            id: bucketID,
                            title: "\(familyTitle) \(cadenceTitle)",
                            remainingFraction: clamped,
                            usedText: ModelUsageFormatting.usedPercentText(usedPercent),
                            remainingText: ModelUsageFormatting.remainingPercentText(usedPercent),
                            resetsText: resetsText
                        ),
                        familyTitle: familyTitle,
                        isSession: isSession,
                        groupRank: groupRank,
                        bucketRank: bucketRank
                    )
                )
            }
        }

        guard !candidates.isEmpty else {
            throw DecodingError.dataCorrupted(
                DecodingError.Context(
                    codingPath: [],
                    debugDescription: "Antigravity quota summary contained no measured buckets"
                )
            )
        }

        candidates.sort { lhs, rhs in
            if lhs.groupRank != rhs.groupRank { return lhs.groupRank < rhs.groupRank }
            if lhs.bucketRank != rhs.bucketRank { return lhs.bucketRank < rhs.bucketRank }
            return lhs.meter.title.localizedCaseInsensitiveCompare(rhs.meter.title) == .orderedAscending
        }

        // Select the most constrained bucket as the compact/headline meter; break ties
        // by preferring 5-hour session windows and primary Gemini pools.
        let headlineCandidate = candidates.min { lhs, rhs in
            let leftFraction = lhs.meter.remainingFraction ?? 1
            let rightFraction = rhs.meter.remainingFraction ?? 1
            if abs(leftFraction - rightFraction) > 0.0005 {
                return leftFraction < rightFraction
            }
            if lhs.bucketRank != rhs.bucketRank { return lhs.bucketRank < rhs.bucketRank }
            return lhs.groupRank < rhs.groupRank
        }!

        let hasSessionBucket = candidates.contains(where: \.isSession)
        var resolvedPlanName = ModelUsageFormatting.antigravityPlanDisplayName(planName)
        if resolvedPlanName?.lowercased() == "free", hasSessionBucket {
            resolvedPlanName = nil
        }

        let meters = candidates.map(\.meter)
        let headlineFraction = headlineCandidate.meter.remainingFraction ?? 1
        let headline: String
        if distinctFamilies.count > 1 && headlineFraction < 0.9995 {
            headline = "\(headlineCandidate.meter.remainingText) · \(headlineCandidate.meter.title)"
        } else if headlineCandidate.isSession {
            headline = "\(headlineCandidate.meter.remainingText) this session"
        } else {
            headline = headlineCandidate.meter.remainingText
        }

        var detailParts: [String] = []
        if let secondary = meters.first(where: { $0.id != headlineCandidate.meter.id }) {
            detailParts.append("\(secondary.title) \(secondary.remainingText)")
        }
        if let resets = headlineCandidate.meter.resetsText {
            detailParts.append(resets.lowercased())
        }

        return ModelUsageSnapshot(
            planName: resolvedPlanName,
            headline: headline,
            detail: detailParts.isEmpty ? (resolvedPlanName ?? "Antigravity") : detailParts.joined(separator: " · "),
            remainingFraction: headlineCandidate.meter.remainingFraction,
            meters: meters,
            fetchedAt: now
        )
    }

    static func antigravityModels(
        from response: AntigravityModelsResponse,
        planName: String? = nil,
        now: Date = .now
    ) throws -> ModelUsageSnapshot {
        let entries = (response.models ?? [:]).compactMap { modelID, model -> AntigravityPoolEntry? in
            guard let fraction = model.quotaInfo?.remainingFraction else { return nil }
            return AntigravityPoolEntry(
                modelID: modelID,
                label: model.displayName ?? model.label ?? modelID,
                remainingFraction: fraction,
                resetTime: model.quotaInfo?.resetTime
            )
        }
        return try buildAntigravityPoolSnapshot(entries: entries, planName: planName, now: now)
    }

    static func antigravityQuotaBuckets(
        from response: AntigravityQuotaBucketsResponse,
        planName: String? = nil,
        now: Date = .now
    ) throws -> ModelUsageSnapshot {
        let entries = (response.buckets ?? []).compactMap { bucket -> AntigravityPoolEntry? in
            guard let modelID = bucket.modelId?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !modelID.isEmpty,
                  let fraction = bucket.remainingFraction else {
                return nil
            }
            return AntigravityPoolEntry(
                modelID: modelID,
                label: modelID,
                remainingFraction: fraction,
                resetTime: bucket.resetTime
            )
        }
        return try buildAntigravityPoolSnapshot(entries: entries, planName: planName, now: now)
    }

    static func cursor(
        from payload: CursorUsagePayload,
        now: Date = .now
    ) -> ModelUsageSnapshot {
        let planName = ModelUsageFormatting.planDisplayName(payload.membershipType)
        let resets = ModelUsageFormatting.resetsText(at: payload.billingCycleEndDate, now: now)
        var meters: [ModelUsageMeter] = []

        if payload.isUnlimited == true {
            meters.append(
                ModelUsageMeter(
                    id: "plan",
                    title: "Plan",
                    remainingFraction: 1,
                    usedText: nil,
                    remainingText: "Unlimited",
                    resetsText: resets
                )
            )
        } else if let plan = payload.individualUsage?.plan, plan.enabled != false {
            meters.append(planMeter(from: plan, resetsText: resets))
            if let autoPercent = plan.autoPercentUsed {
                meters.append(
                    percentMeter(
                        id: "auto",
                        title: "Cursor Models",
                        usedPercent: autoPercent
                    )
                )
            }
            if let apiPercent = plan.apiPercentUsed {
                meters.append(
                    percentMeter(
                        id: "api",
                        title: "Other Models",
                        usedPercent: apiPercent
                    )
                )
            }
        }

        if let onDemand = payload.individualUsage?.onDemand ?? payload.teamUsage?.onDemand,
           onDemand.enabled == true {
            meters.append(onDemandMeter(from: onDemand))
        }

        if meters.isEmpty, let overall = payload.individualUsage?.overall {
            meters.append(planMeter(from: overall, id: "overall", title: "Usage", resetsText: resets))
        }

        let headlineMeter = meters.first
        let headline = headlineMeter?.remainingText ?? "Usage available"
        let detail = [planName, resets].compactMap { $0 }.joined(separator: " · ")

        return ModelUsageSnapshot(
            planName: planName,
            headline: headline,
            detail: detail.isEmpty ? "Cursor" : detail,
            remainingFraction: headlineMeter?.remainingFraction,
            meters: meters,
            fetchedAt: now
        )
    }

    private static func meter(
        from window: OpenAIUsagePayload.Window,
        id: String,
        now: Date
    ) -> ModelUsageMeter {
        let usedPercent = window.usedPercent ?? 0
        let remaining = ModelUsageFormatting.remainingPercent(fromUsedPercent: usedPercent)
        let resetDate = window.resetDate
        return ModelUsageMeter(
            id: id,
            title: ModelUsageFormatting.windowTitle(limitWindowSeconds: window.limitWindowSeconds),
            remainingFraction: remaining / 100,
            usedText: ModelUsageFormatting.usedPercentText(usedPercent),
            remainingText: ModelUsageFormatting.remainingPercentText(usedPercent),
            resetsText: ModelUsageFormatting.resetsText(at: resetDate, now: now)
        )
    }

    private static func claudeWindowMeter(
        from window: ClaudeUsagePayload.Window,
        id: String,
        title: String,
        now: Date
    ) -> ModelUsageMeter {
        let usedPercent = window.utilization ?? 0
        let remaining = ModelUsageFormatting.remainingPercent(fromUsedPercent: usedPercent)
        let resetDate = ModelUsageDateParser.parseISO8601(window.resetsAt)
        return ModelUsageMeter(
            id: id,
            title: title,
            remainingFraction: remaining / 100,
            usedText: ModelUsageFormatting.usedPercentText(usedPercent),
            remainingText: ModelUsageFormatting.remainingPercentText(usedPercent),
            resetsText: ModelUsageFormatting.resetsText(at: resetDate, now: now)
        )
    }

    private static func claudeExtraUsageMeter(from extra: ClaudeUsagePayload.ExtraUsage) -> ModelUsageMeter? {
        let currency = extra.currency?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty ?? "USD"
        if let used = extra.usedCredits, let limit = extra.monthlyLimit, limit > 0 {
            let remainingCents = max(0, limit - used)
            let fraction = min(1, max(0, remainingCents / limit))
            return ModelUsageMeter(
                id: "extraUsage",
                title: "Extra usage",
                remainingFraction: fraction,
                usedText: "\(ModelUsageFormatting.formattedCurrency(used, currencyCode: currency)) used",
                remainingText: "\(ModelUsageFormatting.formattedCurrency(remainingCents, currencyCode: currency)) left",
                resetsText: nil
            )
        }
        if let utilization = extra.utilization {
            return ModelUsageMeter(
                id: "extraUsage",
                title: "Extra usage",
                remainingFraction: ModelUsageFormatting.remainingFraction(fromUsedPercent: utilization),
                usedText: ModelUsageFormatting.usedPercentText(utilization),
                remainingText: ModelUsageFormatting.remainingPercentText(utilization),
                resetsText: nil
            )
        }
        if let used = extra.usedCredits {
            return ModelUsageMeter(
                id: "extraUsage",
                title: "Extra usage",
                remainingFraction: nil,
                usedText: nil,
                remainingText: "\(ModelUsageFormatting.formattedCurrency(used, currencyCode: currency)) used",
                resetsText: nil
            )
        }
        return nil
    }

    private struct AntigravityPoolEntry {
        var modelID: String
        var label: String
        var remainingFraction: Double
        var resetTime: String?
    }

    private enum AntigravityCadence {
        case session
        case weekly
        case other
    }

    private static func antigravityGroupTitle(_ raw: String?) -> String {
        let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let lowercased = trimmed.lowercased()
        if lowercased.contains("gemini"), !trimmed.contains(where: \.isNumber) {
            return "Gemini"
        }
        if lowercased.contains("claude") || lowercased.contains("gpt") {
            return "Claude/GPT"
        }
        return trimmed.isEmpty ? "Quota" : trimmed
    }

    private static func antigravityGroupRank(_ title: String) -> Int {
        switch title {
        case "Gemini": 0
        case "Claude/GPT": 1
        default: 2
        }
    }

    private static func antigravityBucketCadence(
        _ bucket: AntigravityQuotaSummaryResponse.Bucket
    ) -> AntigravityCadence {
        let sessionAliases: Set<String> = ["session", "5h", "5-hour", "five hour", "five-hour"]
        let sources = [bucket.window, bucket.bucketId, bucket.id, bucket.displayName, bucket.name]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { !$0.isEmpty }

        for raw in sources {
            var normalized = raw.replacingOccurrences(of: "_", with: "-")
            if normalized.hasSuffix(" limit") {
                normalized = String(normalized.dropLast(" limit".count))
            }
            if sessionAliases.contains(normalized)
                || sessionAliases.contains(where: { normalized.hasSuffix("-\($0)") }) {
                return .session
            }
            if normalized == "weekly" || normalized.hasSuffix("-weekly") {
                return .weekly
            }
        }
        return .other
    }

    private static func buildAntigravityPoolSnapshot(
        entries: [AntigravityPoolEntry],
        planName: String?,
        now: Date
    ) throws -> ModelUsageSnapshot {
        let selectable = entries.filter { entry in
            let combined = "\(entry.modelID) \(entry.label)".lowercased()
            return !combined.contains("lite")
                && !combined.contains("autocomplete")
                && !combined.contains("image")
                && !entry.modelID.lowercased().hasPrefix("tab_")
        }

        let pools: [(id: String, title: String, matches: (AntigravityPoolEntry) -> Bool)] = [
            ("gemini", "Gemini", { "\($0.modelID) \($0.label)".lowercased().contains("gemini") }),
            ("claude-gpt", "Claude/GPT", {
                let text = "\($0.modelID) \($0.label)".lowercased()
                return text.contains("claude") || text.contains("gpt")
            }),
        ]

        var meters: [ModelUsageMeter] = []
        for pool in pools {
            let matching = selectable.filter(pool.matches)
            guard let constrained = matching.min(by: { $0.remainingFraction < $1.remainingFraction }) else {
                continue
            }
            let clamped = min(1, max(0, constrained.remainingFraction))
            let usedPercent = (1 - clamped) * 100
            let resetDate = ModelUsageDateParser.parseISO8601(constrained.resetTime)
            meters.append(
                ModelUsageMeter(
                    id: pool.id,
                    title: pool.title,
                    remainingFraction: clamped,
                    usedText: ModelUsageFormatting.usedPercentText(usedPercent),
                    remainingText: ModelUsageFormatting.remainingPercentText(usedPercent),
                    resetsText: ModelUsageFormatting.resetsText(at: resetDate, now: now)
                )
            )
        }

        guard !meters.isEmpty else {
            throw DecodingError.dataCorrupted(
                DecodingError.Context(
                    codingPath: [],
                    debugDescription: "Antigravity model response contained no selectable model quotas"
                )
            )
        }

        let headlineMeter = meters.min {
            ($0.remainingFraction ?? 1) < ($1.remainingFraction ?? 1)
        }!
        let resolvedPlanName = ModelUsageFormatting.antigravityPlanDisplayName(planName)
        let headlineFraction = headlineMeter.remainingFraction ?? 1
        let headline = meters.count > 1 && headlineFraction < 0.9995
            ? "\(headlineMeter.remainingText) · \(headlineMeter.title)"
            : headlineMeter.remainingText

        var detailParts: [String] = []
        if let secondary = meters.first(where: { $0.id != headlineMeter.id }) {
            detailParts.append("\(secondary.title) \(secondary.remainingText)")
        }
        if let resets = headlineMeter.resetsText {
            detailParts.append(resets.lowercased())
        }

        return ModelUsageSnapshot(
            planName: resolvedPlanName,
            headline: headline,
            detail: detailParts.isEmpty ? (resolvedPlanName ?? "Antigravity") : detailParts.joined(separator: " · "),
            remainingFraction: headlineMeter.remainingFraction,
            meters: meters,
            fetchedAt: now
        )
    }

    private static func percentMeter(
        id: String,
        title: String,
        usedPercent: Double
    ) -> ModelUsageMeter {
        ModelUsageMeter(
            id: id,
            title: title,
            remainingFraction: ModelUsageFormatting.remainingFraction(fromUsedPercent: usedPercent),
            usedText: ModelUsageFormatting.usedPercentText(usedPercent),
            remainingText: ModelUsageFormatting.remainingPercentText(usedPercent),
            resetsText: nil
        )
    }

    private static func planMeter(
        from plan: CursorUsagePayload.Meter,
        id: String = "plan",
        title: String = "Plan",
        resetsText: String?
    ) -> ModelUsageMeter {
        // Cursor's count fields describe the base allowance, which may be
        // exhausted while bonus allowance is still available. Its aggregate
        // percentage includes both pools and is the accurate headline value.
        if let usedPercent = plan.totalPercentUsed ?? plan.usedPercent {
            return ModelUsageMeter(
                id: id,
                title: title,
                remainingFraction: ModelUsageFormatting.remainingFraction(fromUsedPercent: usedPercent),
                usedText: ModelUsageFormatting.usedPercentText(usedPercent),
                remainingText: ModelUsageFormatting.remainingPercentText(usedPercent),
                resetsText: resetsText
            )
        }
        if let remaining = plan.remaining, let limit = plan.limit, limit > 0 {
            let used = plan.used ?? max(0, limit - remaining)
            return ModelUsageMeter(
                id: id,
                title: title,
                remainingFraction: min(1, max(0, remaining / limit)),
                usedText: "\(ModelUsageFormatting.formattedCount(used)) of \(ModelUsageFormatting.formattedCount(limit))",
                remainingText: "\(ModelUsageFormatting.formattedCount(remaining)) left",
                resetsText: resetsText
            )
        }
        if let used = plan.used, let limit = plan.limit, limit > 0 {
            let remaining = max(0, limit - used)
            return ModelUsageMeter(
                id: id,
                title: title,
                remainingFraction: min(1, max(0, remaining / limit)),
                usedText: "\(ModelUsageFormatting.formattedCount(used)) of \(ModelUsageFormatting.formattedCount(limit))",
                remainingText: "\(ModelUsageFormatting.formattedCount(remaining)) left",
                resetsText: resetsText
            )
        }
        return ModelUsageMeter(
            id: id,
            title: title,
            remainingFraction: nil,
            usedText: nil,
            remainingText: "Usage available",
            resetsText: resetsText
        )
    }

    private static func onDemandMeter(from meter: CursorUsagePayload.Meter) -> ModelUsageMeter {
        if let remaining = meter.remaining, let limit = meter.limit, limit > 0 {
            return ModelUsageMeter(
                id: "onDemand",
                title: "On-demand",
                remainingFraction: min(1, max(0, remaining / limit)),
                usedText: meter.used.map { "\(ModelUsageFormatting.formattedCurrency($0)) used" },
                remainingText: "\(ModelUsageFormatting.formattedCurrency(remaining)) left",
                resetsText: nil
            )
        }
        if let used = meter.used {
            return ModelUsageMeter(
                id: "onDemand",
                title: "On-demand",
                remainingFraction: nil,
                usedText: nil,
                remainingText: "\(ModelUsageFormatting.formattedCurrency(used)) used",
                resetsText: nil
            )
        }
        return ModelUsageMeter(
            id: "onDemand",
            title: "On-demand",
            remainingFraction: nil,
            usedText: nil,
            remainingText: "Enabled",
            resetsText: nil
        )
    }

    private static func formattedOpenAICreditBalance(_ balance: Double) -> String {
        let formatter = NumberFormatter()
        formatter.locale = Locale(identifier: "en_US")
        formatter.numberStyle = .currency
        formatter.currencyCode = "USD"
        return formatter.string(from: NSNumber(value: balance)) ?? String(format: "$%.2f", balance)
    }
}

struct OpenAIUsagePayload: Equatable, Sendable {
    var planType: String?
    var rateLimit: RateLimit?
    var credits: Credits?

    struct RateLimit: Equatable, Sendable {
        var primaryWindow: Window?
        var secondaryWindow: Window?
    }

    struct Window: Equatable, Sendable {
        var usedPercent: Double?
        var resetAt: Double?
        var limitWindowSeconds: Double?

        var resetDate: Date? {
            guard let resetAt else { return nil }
            return Date(timeIntervalSince1970: resetAt)
        }
    }

    struct Credits: Equatable, Sendable {
        var hasCredits: Bool?
        var unlimited: Bool?
        var balance: Double?
    }
}

extension OpenAIUsagePayload: Decodable {
    enum CodingKeys: String, CodingKey {
        case planType = "plan_type"
        case rateLimit = "rate_limit"
        case credits
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        planType = try container.decodeIfPresent(String.self, forKey: .planType)
        rateLimit = try container.decodeIfPresent(RateLimit.self, forKey: .rateLimit)
        credits = try container.decodeIfPresent(Credits.self, forKey: .credits)
    }
}

extension OpenAIUsagePayload.RateLimit: Decodable {
    enum CodingKeys: String, CodingKey {
        case primaryWindow = "primary_window"
        case secondaryWindow = "secondary_window"
    }
}

extension OpenAIUsagePayload.Window: Decodable {
    enum CodingKeys: String, CodingKey {
        case usedPercent = "used_percent"
        case resetAt = "reset_at"
        case limitWindowSeconds = "limit_window_seconds"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        usedPercent = try container.decodeFlexibleNumberIfPresent(forKey: .usedPercent)
        resetAt = try container.decodeFlexibleNumberIfPresent(forKey: .resetAt)
        limitWindowSeconds = try container.decodeFlexibleNumberIfPresent(forKey: .limitWindowSeconds)
    }
}

extension OpenAIUsagePayload.Credits: Decodable {
    enum CodingKeys: String, CodingKey {
        case hasCredits = "has_credits"
        case unlimited
        case balance
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        hasCredits = try container.decodeIfPresent(Bool.self, forKey: .hasCredits)
        unlimited = try container.decodeIfPresent(Bool.self, forKey: .unlimited)
        balance = try container.decodeFlexibleNumberIfPresent(forKey: .balance)
    }
}

struct ClaudeUsagePayload: Equatable, Sendable {
    var fiveHour: Window?
    var sevenDay: Window?
    var sevenDayOAuthApps: Window?
    var sevenDaySonnet: Window?
    var sevenDayOpus: Window?
    var extraUsage: ExtraUsage?

    struct Window: Equatable, Sendable {
        var utilization: Double?
        var resetsAt: String?
    }

    struct ExtraUsage: Equatable, Sendable {
        var isEnabled: Bool?
        var monthlyLimit: Double?
        var usedCredits: Double?
        var utilization: Double?
        var currency: String?
    }
}

extension ClaudeUsagePayload: Decodable {
    enum CodingKeys: String, CodingKey {
        case fiveHour = "five_hour"
        case sevenDay = "seven_day"
        case sevenDayOAuthApps = "seven_day_oauth_apps"
        case sevenDaySonnet = "seven_day_sonnet"
        case sevenDayOpus = "seven_day_opus"
        case extraUsage = "extra_usage"
    }
}

extension ClaudeUsagePayload.Window: Decodable {
    enum CodingKeys: String, CodingKey {
        case utilization
        case resetsAt = "resets_at"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        utilization = try container.decodeFlexibleNumberIfPresent(forKey: .utilization)
        resetsAt = try container.decodeIfPresent(String.self, forKey: .resetsAt)
    }
}

extension ClaudeUsagePayload.ExtraUsage: Decodable {
    enum CodingKeys: String, CodingKey {
        case isEnabled = "is_enabled"
        case monthlyLimit = "monthly_limit"
        case usedCredits = "used_credits"
        case utilization
        case currency
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        isEnabled = try container.decodeIfPresent(Bool.self, forKey: .isEnabled)
        monthlyLimit = try container.decodeFlexibleNumberIfPresent(forKey: .monthlyLimit)
        usedCredits = try container.decodeFlexibleNumberIfPresent(forKey: .usedCredits)
        utilization = try container.decodeFlexibleNumberIfPresent(forKey: .utilization)
        currency = try container.decodeIfPresent(String.self, forKey: .currency)
    }
}

struct AntigravityQuotaSummaryResponse: Equatable, Sendable, Decodable {
    var code: StatusCode?
    var response: Summary?
    var summary: Summary?
    var description: String?
    var groups: [Group]?

    var resolvedGroups: [Group] {
        response?.groups ?? summary?.groups ?? groups ?? []
    }

    struct Summary: Equatable, Sendable, Decodable {
        var description: String?
        var groups: [Group]?
    }

    struct Group: Equatable, Sendable, Decodable {
        var displayName: String?
        var name: String?
        var description: String?
        var buckets: [Bucket]?
    }

    struct Bucket: Equatable, Sendable, Decodable {
        var bucketId: String?
        var id: String?
        var displayName: String?
        var name: String?
        var description: String?
        var disabled: Bool?
        var remainingFraction: Double?
        var remaining: Remaining?
        var resetTime: String?
        var window: String?

        var resolvedRemainingFraction: Double? {
            remainingFraction ?? remaining?.remainingFraction
        }

        enum CodingKeys: String, CodingKey {
            case bucketId
            case id
            case displayName
            case name
            case description
            case disabled
            case remainingFraction
            case remaining
            case resetTime
            case window
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            bucketId = try container.decodeIfPresent(String.self, forKey: .bucketId)
            id = try container.decodeIfPresent(String.self, forKey: .id)
            displayName = try container.decodeIfPresent(String.self, forKey: .displayName)
            name = try container.decodeIfPresent(String.self, forKey: .name)
            description = try container.decodeIfPresent(String.self, forKey: .description)
            disabled = try container.decodeIfPresent(Bool.self, forKey: .disabled)
            remainingFraction = try container.decodeFlexibleNumberIfPresent(forKey: .remainingFraction)
            remaining = try container.decodeIfPresent(Remaining.self, forKey: .remaining)
            resetTime = try container.decodeIfPresent(String.self, forKey: .resetTime)
            window = try container.decodeIfPresent(String.self, forKey: .window)
        }
    }

    struct Remaining: Equatable, Sendable, Decodable {
        var remainingFraction: Double?

        enum CodingKeys: String, CodingKey {
            case remainingFraction
            case oneofCase = "case"
            case value
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            if let direct = try container.decodeFlexibleNumberIfPresent(forKey: .remainingFraction) {
                remainingFraction = direct
                return
            }
            let oneofCase = try container.decodeIfPresent(String.self, forKey: .oneofCase)
            remainingFraction = oneofCase == "remainingFraction"
                ? try container.decodeFlexibleNumberIfPresent(forKey: .value)
                : nil
        }
    }

    enum StatusCode: Equatable, Sendable, Decodable {
        case int(Int)
        case string(String)

        var isOK: Bool {
            switch self {
            case let .int(value):
                value == 0
            case let .string(value):
                ["0", "ok", "success"].contains(value.lowercased())
            }
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            if let value = try? container.decode(Int.self) {
                self = .int(value)
                return
            }
            if let value = try? container.decode(String.self) {
                self = .string(value)
                return
            }
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Unsupported status code"
            )
        }
    }
}

struct AntigravityModelsResponse: Equatable, Sendable, Decodable {
    var models: [String: Model]?

    struct Model: Equatable, Sendable, Decodable {
        var displayName: String?
        var label: String?
        var quotaInfo: QuotaInfo?
    }

    struct QuotaInfo: Equatable, Sendable, Decodable {
        var remainingFraction: Double?
        var resetTime: String?

        enum CodingKeys: String, CodingKey {
            case remainingFraction
            case resetTime
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            remainingFraction = try container.decodeFlexibleNumberIfPresent(forKey: .remainingFraction)
            resetTime = try container.decodeIfPresent(String.self, forKey: .resetTime)
        }
    }
}

struct AntigravityQuotaBucketsResponse: Equatable, Sendable, Decodable {
    var buckets: [Bucket]?

    struct Bucket: Equatable, Sendable, Decodable {
        var modelId: String?
        var remainingFraction: Double?
        var resetTime: String?

        enum CodingKeys: String, CodingKey {
            case modelId
            case remainingFraction
            case resetTime
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            modelId = try container.decodeIfPresent(String.self, forKey: .modelId)
            remainingFraction = try container.decodeFlexibleNumberIfPresent(forKey: .remainingFraction)
            resetTime = try container.decodeIfPresent(String.self, forKey: .resetTime)
        }
    }
}

struct CursorUsagePayload: Equatable, Sendable {
    var membershipType: String?
    var isUnlimited: Bool?
    var billingCycleEnd: String?
    var individualUsage: UsageGroup?
    var teamUsage: UsageGroup?

    struct UsageGroup: Equatable, Sendable {
        var plan: Meter?
        var overall: Meter?
        var onDemand: Meter?
    }

    struct Meter: Equatable, Sendable {
        var enabled: Bool?
        var used: Double?
        var limit: Double?
        var remaining: Double?
        var autoPercentUsed: Double?
        var apiPercentUsed: Double?
        var totalPercentUsed: Double?
        var usedPercent: Double?
    }

    var billingCycleEndDate: Date? {
        ModelUsageDateParser.parseISO8601(billingCycleEnd)
    }

    static func parseDate(_ raw: String) -> Date? {
        ModelUsageDateParser.parseISO8601(raw)
    }
}

extension CursorUsagePayload: Decodable {
    enum CodingKeys: String, CodingKey {
        case membershipType
        case isUnlimited
        case billingCycleEnd
        case individualUsage
        case teamUsage
    }
}

extension CursorUsagePayload.UsageGroup: Decodable {
    enum CodingKeys: String, CodingKey {
        case plan
        case overall
        case onDemand
    }
}

extension CursorUsagePayload.Meter: Decodable {
    enum CodingKeys: String, CodingKey {
        case enabled
        case used
        case limit
        case remaining
        case autoPercentUsed
        case apiPercentUsed
        case totalPercentUsed
        case usedPercent
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try container.decodeIfPresent(Bool.self, forKey: .enabled)
        used = try container.decodeFlexibleNumberIfPresent(forKey: .used)
        limit = try container.decodeFlexibleNumberIfPresent(forKey: .limit)
        remaining = try container.decodeFlexibleNumberIfPresent(forKey: .remaining)
        autoPercentUsed = try container.decodeFlexibleNumberIfPresent(forKey: .autoPercentUsed)
        apiPercentUsed = try container.decodeFlexibleNumberIfPresent(forKey: .apiPercentUsed)
        totalPercentUsed = try container.decodeFlexibleNumberIfPresent(forKey: .totalPercentUsed)
        usedPercent = try container.decodeFlexibleNumberIfPresent(forKey: .usedPercent)
    }
}

private extension KeyedDecodingContainer {
    func decodeFlexibleNumberIfPresent(forKey key: Key) throws -> Double? {
        guard contains(key), !(try decodeNil(forKey: key)) else { return nil }
        if let value = try? decode(Double.self, forKey: key) { return value }
        if let value = try? decode(Int.self, forKey: key) { return Double(value) }
        if let value = try? decode(String.self, forKey: key) {
            return Double(value)
        }
        return nil
    }
}

private extension String {
    var nilIfEmpty: String? {
        isEmpty ? nil : self
    }
}
