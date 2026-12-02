import AppKit
import Foundation
import XCTest
@testable import NotchCapture

final class ModelUsageTests: XCTestCase {
    func testOpenAISnapshotMapsSessionAndWeeklyWindows() throws {
        let json = """
        {
          "plan_type": "plus",
          "rate_limit": {
            "primary_window": {
              "used_percent": 6,
              "reset_at": 1700007200,
              "limit_window_seconds": 18000
            },
            "secondary_window": {
              "used_percent": 24,
              "reset_at": 1700600000,
              "limit_window_seconds": 604800
            }
          },
          "credits": { "has_credits": true, "unlimited": false, "balance": "5.39" }
        }
        """.data(using: .utf8)!
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let snapshot = try ModelUsageSnapshotBuilder.openAI(from: json, now: now)

        XCTAssertEqual(snapshot.planName, "Plus")
        XCTAssertEqual(snapshot.headline, "94% left this session")
        XCTAssertEqual(snapshot.remainingFraction ?? -1, 0.94, accuracy: 0.0001)
        XCTAssertEqual(snapshot.meters.map(\.id), ["session", "weekly", "credits"])
        XCTAssertEqual(snapshot.meters[0].remainingText, "94% left")
        XCTAssertEqual(snapshot.meters[0].resetsText, "Resets in 2h")
        XCTAssertEqual(snapshot.meters[1].title, "Weekly")
        XCTAssertEqual(snapshot.meters[2].remainingText, "$5.39 left")
    }

    func testClaudeSnapshotMapsSessionWeeklyAndExtraUsage() throws {
        let json = """
        {
          "five_hour": {
            "utilization": 26.0,
            "resets_at": "2023-11-14T23:13:20.771647+00:00"
          },
          "seven_day": {
            "utilization": 19.0,
            "resets_at": "2023-11-20T12:00:00.123456+00:00"
          },
          "seven_day_sonnet": {
            "utilization": 4.0,
            "resets_at": "2023-11-20T12:00:00+00:00"
          },
          "extra_usage": {
            "is_enabled": true,
            "monthly_limit": 5000,
            "used_credits": 1250,
            "utilization": 25.0
          }
        }
        """.data(using: .utf8)!
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let snapshot = try ModelUsageSnapshotBuilder.claude(
            from: json,
            planName: "Max 5x",
            now: now
        )

        XCTAssertEqual(snapshot.planName, "Max 5x")
        XCTAssertEqual(snapshot.headline, "74% left this session")
        XCTAssertEqual(snapshot.statusText, "Max 5x · 74% left this session")
        XCTAssertEqual(snapshot.remainingFraction ?? -1, 0.74, accuracy: 0.0001)
        XCTAssertEqual(snapshot.meters.map(\.id), ["session", "weekly", "sonnet", "extraUsage"])
        XCTAssertEqual(snapshot.meters[0].resetsText, "Resets in 1h")
        XCTAssertEqual(snapshot.meters[3].remainingText, "$37.50 left")
    }

    func testClaudeSnapshotSurfacesExhaustedWeeklyWindowOverSession() throws {
        let json = """
        {
          "five_hour": { "utilization": 15.0, "resets_at": "2023-11-15T00:13:20+00:00" },
          "seven_day": { "utilization": 100.0, "resets_at": "2023-11-18T00:00:00+00:00" }
        }
        """.data(using: .utf8)!
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let snapshot = try ModelUsageSnapshotBuilder.claude(from: json, planName: "Pro", now: now)

        XCTAssertEqual(snapshot.headline, "0% left this week")
        XCTAssertEqual(snapshot.remainingFraction ?? -1, 0, accuracy: 0.0001)
    }

    func testAntigravityQuotaSummarySelectsMostConstrainedBucketAndParsesNanoseconds() throws {
        let json = """
        {
          "code": "OK",
          "response": {
            "groups": [
              {
                "displayName": "Gemini Models",
                "buckets": [
                  {
                    "bucketId": "gemini-5h",
                    "displayName": "5-hour limit",
                    "remaining": { "case": "remainingFraction", "value": 0.62 },
                    "resetTime": "2023-11-15T00:13:20.123456789Z",
                    "window": "5h"
                  },
                  {
                    "bucketId": "gemini-weekly",
                    "displayName": "Weekly limit",
                    "remainingFraction": 0.84,
                    "resetTime": "2023-11-19T00:00:00Z",
                    "window": "weekly"
                  }
                ]
              },
              {
                "displayName": "Claude and GPT models",
                "buckets": [
                  {
                    "bucketId": "claude-gpt-5h",
                    "displayName": "5-hour limit",
                    "remainingFraction": 1.0,
                    "window": "5h"
                  }
                ]
              }
            ]
          }
        }
        """.data(using: .utf8)!
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let snapshot = try ModelUsageSnapshotBuilder.antigravityQuotaSummary(
            from: json,
            planName: "Google AI Pro",
            now: now
        )

        XCTAssertEqual(snapshot.planName, "Pro")
        XCTAssertEqual(snapshot.headline, "62% left · Gemini 5h")
        XCTAssertEqual(snapshot.remainingFraction ?? -1, 0.62, accuracy: 0.0001)
        XCTAssertEqual(snapshot.meters.map(\.id), ["gemini-5h", "gemini-weekly", "claude-gpt-5h"])
        XCTAssertEqual(snapshot.meters[0].resetsText, "Resets in 2h")

        // A contradictory "Free" tier label is suppressed when a 5h session bucket exists.
        let suppressedFree = try ModelUsageSnapshotBuilder.antigravityQuotaSummary(
            from: json,
            planName: "Free",
            now: now
        )
        XCTAssertNil(suppressedFree.planName)
    }

    func testAntigravityModelFallbackGroupsSelectableModelsIntoPools() throws {
        let json = """
        {
          "models": {
            "gemini-4-carbon-high": {
              "displayName": "Gemini 4 Carbon",
              "quotaInfo": { "remainingFraction": 0.72, "resetTime": "2023-11-15T00:13:20Z" }
            },
            "gemini-3.5-flash-lite": {
              "displayName": "Gemini Flash Lite",
              "quotaInfo": { "remainingFraction": 0.10 }
            },
            "tab_autocomplete_v2": {
              "displayName": "Autocomplete",
              "quotaInfo": { "remainingFraction": 0.05 }
            },
            "claude-opus-4-6": {
              "displayName": "Claude Opus",
              "quotaInfo": { "remainingFraction": 0.45, "resetTime": "2023-11-15T01:13:20Z" }
            }
          }
        }
        """.data(using: .utf8)!
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let snapshot = try ModelUsageSnapshotBuilder.antigravityModels(
            from: json,
            planName: "Google AI Ultra",
            now: now
        )

        XCTAssertEqual(snapshot.planName, "Ultra")
        XCTAssertEqual(snapshot.headline, "45% left · Claude/GPT")
        XCTAssertEqual(snapshot.remainingFraction ?? -1, 0.45, accuracy: 0.0001)
        XCTAssertEqual(snapshot.meters.map(\.id), ["gemini", "claude-gpt"])
        XCTAssertEqual(snapshot.meters[0].remainingFraction ?? -1, 0.72, accuracy: 0.0001)
    }

    func testCursorSnapshotMapsPlanCountsAndModelPools() throws {
        let json = """
        {
          "membershipType": "pro",
          "isUnlimited": false,
          "billingCycleEnd": "2026-09-14T00:00:00.000Z",
          "individualUsage": {
            "plan": {
              "enabled": true,
              "used": 1240,
              "limit": 2000,
              "remaining": 760,
              "autoPercentUsed": 58,
              "apiPercentUsed": 69,
              "totalPercentUsed": 62
            },
            "onDemand": { "enabled": true, "used": 2309 }
          }
        }
        """.data(using: .utf8)!
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let snapshot = try ModelUsageSnapshotBuilder.cursor(from: json, now: now)

        XCTAssertEqual(snapshot.planName, "Pro")
        XCTAssertEqual(snapshot.headline, "38% left")
        XCTAssertEqual(snapshot.remainingFraction ?? 0, 0.38, accuracy: 0.0001)
        XCTAssertEqual(snapshot.meters[0].usedText, "62% used")
        XCTAssertEqual(snapshot.meters[1].title, "Cursor Models")
        XCTAssertEqual(snapshot.meters[1].remainingText, "42% left")
        XCTAssertEqual(snapshot.meters[2].remainingText, "31% left")
        XCTAssertEqual(snapshot.meters[3].title, "On-demand")
    }

    func testCursorSnapshotPrefersAggregatePercentWhenBaseAllowanceIsExhausted() throws {
        let json = """
        {
          "membershipType": "pro",
          "individualUsage": {
            "plan": {
              "enabled": true,
              "used": 2000,
              "limit": 2000,
              "remaining": 0,
              "totalPercentUsed": 25.504909560723515
            }
          }
        }
        """.data(using: .utf8)!

        let snapshot = try ModelUsageSnapshotBuilder.cursor(from: json, now: Date())

        XCTAssertEqual(snapshot.headline, "74.5% left")
        XCTAssertEqual(snapshot.remainingFraction ?? 0, 0.7449509043927648, accuracy: 0.0001)
        XCTAssertEqual(snapshot.meters[0].usedText, "25.5% used")
    }

    func testCursorUnlimitedPlanHasFullRemainingFraction() throws {
        let json = """
        { "membershipType": "ultra", "isUnlimited": true }
        """.data(using: .utf8)!
        let snapshot = try ModelUsageSnapshotBuilder.cursor(from: json, now: Date())
        XCTAssertEqual(snapshot.headline, "Unlimited")
        XCTAssertEqual(snapshot.remainingFraction, 1.0)
    }

    func testWindowTitlesAndRemainingPercentFormatting() {
        XCTAssertEqual(ModelUsageFormatting.windowTitle(limitWindowSeconds: 18_000), "5h")
        XCTAssertEqual(ModelUsageFormatting.windowTitle(limitWindowSeconds: 604_800), "Weekly")
        XCTAssertEqual(ModelUsageFormatting.remainingPercentText(6), "94% left")
        XCTAssertEqual(ModelUsageFormatting.formattedPercent(12.5), "12.5")
        XCTAssertEqual(
            ModelUsageFormatting.resetsText(
                at: Date(timeIntervalSince1970: 1_700_003_600),
                now: Date(timeIntervalSince1970: 1_700_000_000)
            ),
            "Resets in 1h"
        )
    }

    func testCursorCookieUsesWorkOSUserIDFromJWT() {
        let jwt = Self.jwt(sub: "google-oauth2|user_01ABC")
        XCTAssertEqual(JWTUserIdentifier.cursorUserID(from: jwt), "user_01ABC")
        XCTAssertEqual(
            ModelUsageSessionCookie.cursor(fromJWT: jwt),
            "user_01ABC%3A%3A\(jwt)"
        )
    }

    func testOpenAIAuthFileReadsNestedAccessToken() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("auth.json")
        try Data(#"""
        { "tokens": { "access_token": "tok_live", "account_id": "acct_123" } }
        """#.utf8).write(to: url)

        let file = try XCTUnwrap(ModelUsageAuthFile.openAI(from: url))
        XCTAssertEqual(file.accessToken, "tok_live")
        XCTAssertEqual(file.accountID, "acct_123")
    }

    func testCredentialStorePrefersCodexAndCursorAuthFiles() throws {
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }

        try FileManager.default.createDirectory(
            at: home.appendingPathComponent(".codex"),
            withIntermediateDirectories: true
        )
        try FileManager.default.createDirectory(
            at: home.appendingPathComponent(".cursor"),
            withIntermediateDirectories: true
        )
        try Data(#"""
        { "tokens": { "access_token": "openai-token", "account_id": "acct" } }
        """#.utf8).write(to: home.appendingPathComponent(".codex/auth.json"))

        let jwt = Self.jwt(sub: "auth0|user_99")
        try Data("{\"accessToken\":\"\(jwt)\"}".utf8)
            .write(to: home.appendingPathComponent(".cursor/auth.json"))

        let store = ModelUsageCredentialStore(
            homeDirectory: home,
            environment: [:],
            keychain: StubKeychain()
        )

        let openAI = try XCTUnwrap(store.resolve(.openAI))
        XCTAssertEqual(openAI.credential, .bearer(token: "openai-token", accountID: "acct"))

        let cursor = try XCTUnwrap(store.resolve(.cursor))
        XCTAssertEqual(cursor.credential, .sessionCookie("user_99%3A%3A\(jwt)"))
    }

    func testCredentialStoreResolvesClaudeAndAntigravityKeychainAndFiles() throws {
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }

        let agyJSON = """
        {
          "token": {
            "access_token": "agy-access",
            "token_type": "Bearer",
            "refresh_token": "agy-refresh",
            "expiry": "2026-12-02T12:00:00.123456789Z"
          },
          "auth_method": "consumer"
        }
        """
        let goKeyringEncoded = "go-keyring-base64:" + Data(agyJSON.utf8).base64EncodedString()

        let claudeKeychainJSON = """
        {
          "claudeAiOauth": {
            "accessToken": "sk-ant-oat01-live",
            "subscriptionType": "max",
            "rateLimitTier": "default_claude_max_20x"
          }
        }
        """

        let keychain = StubKeychain(items: [
            "Claude Code-credentials": claudeKeychainJSON,
            "gemini|antigravity": goKeyringEncoded,
        ])
        let store = ModelUsageCredentialStore(
            homeDirectory: home,
            environment: [:],
            keychain: keychain
        )

        let claude = try XCTUnwrap(store.resolve(.claude))
        XCTAssertEqual(
            claude.credential,
            .claudeOAuth(accessToken: "sk-ant-oat01-live", planName: "Max 20x")
        )

        let antigravity = try XCTUnwrap(store.resolve(.antigravity))
        guard case let .antigravityOAuth(agyCred) = antigravity.credential else {
            return XCTFail("Expected Antigravity OAuth credential")
        }
        XCTAssertEqual(agyCred.accessToken, "agy-access")
        XCTAssertEqual(agyCred.refreshToken, "agy-refresh")
        XCTAssertNotNil(agyCred.expiresAt)

        // MCP-only Claude keychain payloads are ignored as unsigned-in.
        let mcpOnlyStore = ModelUsageCredentialStore(
            homeDirectory: home,
            environment: [:],
            keychain: StubKeychain(items: [
                "Claude Code-credentials": #"{"mcpOAuth":{"server":{"accessToken":"mcp-only"}}}"#
            ])
        )
        XCTAssertNil(mcpOnlyStore.resolve(.claude))
    }

    func testAntigravityClientDiscoveryPairsConsumerClientWithoutCrossPairing() {
        let consumerSecret = "GOCSPX-" + String(repeating: "A", count: 28)
        let secondarySecret = "GOCSPX-" + String(repeating: "B", count: 28)
        let bundleJS = """
        "out-build/vs/platform/cloudCode/common/oauthClient.js"(){"use strict";\
        oAe="\(AntigravityOAuthClientDiscovery.consumerClientID)",lAe="\(consumerSecret)",\
        zQe="884354919052-36trc1jjb3tguiac32ov6cod268c5blh.apps.googleusercontent.com",jQe="\(secondarySecret)"}
        """

        let discovered = AntigravityOAuthClientDiscovery.parseClient(
            fromArtifactData: Data(bundleJS.utf8)
        )
        XCTAssertEqual(
            discovered,
            AntigravityOAuthClient(
                clientID: AntigravityOAuthClientDiscovery.consumerClientID,
                clientSecret: consumerSecret
            )
        )
    }

    func testCredentialStoreReadsCursorIDEStateDatabase() throws {
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        let databaseDirectory = home.appendingPathComponent(
            "Library/Application Support/Cursor/User/globalStorage"
        )
        try FileManager.default.createDirectory(at: databaseDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }

        let jwt = Self.jwt(sub: "user_from_db")
        let databaseURL = databaseDirectory.appendingPathComponent("state.vscdb")
        try Self.writeCursorStateDatabase(at: databaseURL, accessToken: jwt)

        let store = ModelUsageCredentialStore(
            homeDirectory: home,
            environment: [:],
            keychain: StubKeychain()
        )
        let cursor = try XCTUnwrap(store.resolve(.cursor))
        XCTAssertEqual(cursor.credential, .sessionCookie("user_from_db%3A%3A\(jwt)"))
    }

    func testUsageClientSendsProviderAuthAndParsesBodies() async throws {
        let protocolClass = ModelUsageURLProtocol.self
        protocolClass.handler = { request in
            let url = request.url!
            if url.path.contains("wham/usage") {
                XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer openai-token")
                XCTAssertEqual(request.value(forHTTPHeaderField: "ChatGPT-Account-Id"), "acct")
                return (
                    Self.response(url, status: 200),
                    Data(#"""
                    { "plan_type": "pro", "rate_limit": { "primary_window": { "used_percent": 10, "limit_window_seconds": 18000 } } }
                    """#.utf8)
                )
            }
            if url.path.contains("api/oauth/usage") {
                XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer claude-token")
                XCTAssertEqual(request.value(forHTTPHeaderField: "anthropic-beta"), "oauth-2025-04-20")
                return (
                    Self.response(url, status: 200),
                    Data(#"""
                    { "five_hour": { "utilization": 22, "resets_at": "2023-11-15T00:13:20Z" } }
                    """#.utf8)
                )
            }
            XCTAssertEqual(
                request.value(forHTTPHeaderField: "Cookie"),
                "WorkosCursorSessionToken=user%3A%3Ajwt"
            )
            return (
                Self.response(url, status: 200),
                Data(#"""
                { "membershipType": "pro", "individualUsage": { "plan": { "used": 1, "limit": 10, "remaining": 9 } } }
                """#.utf8)
            )
        }
        defer {
            protocolClass.handler = nil
        }

        let client = ModelUsageClient(session: Self.session())
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let openAI = try await client.fetchSnapshot(
            for: .openAI,
            credential: .bearer(token: "openai-token", accountID: "acct"),
            now: now
        )
        XCTAssertEqual(openAI.headline, "90% left this session")

        let claude = try await client.fetchSnapshot(
            for: .claude,
            credential: .claudeOAuth(accessToken: "claude-token", planName: "Max"),
            now: now
        )
        XCTAssertEqual(claude.statusText, "Max · 78% left this session")

        let cursor = try await client.fetchSnapshot(
            for: .cursor,
            credential: .sessionCookie("user%3A%3Ajwt"),
            now: now
        )
        XCTAssertEqual(cursor.headline, "9 left")
    }

    func testUsageClientRefreshesExpiredAntigravityTokenAndFetchesQuotaSummary() async throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let fakeSecret = "GOCSPX-" + String(repeating: "C", count: 28)

        ModelUsageURLProtocol.handler = { request in
            let url = request.url!
            if url.host == "oauth2.googleapis.com" {
                return (
                    Self.response(url, status: 200),
                    Data(#"{"access_token":"fresh-google-token","expires_in":3600}"#.utf8)
                )
            }
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer fresh-google-token")
            if url.path.contains("loadCodeAssist") {
                return (
                    Self.response(url, status: 200),
                    Data(#"{"paidTier":{"id":"pro","name":"Google AI Pro"},"cloudaicompanionProject":"proj-123"}"#.utf8)
                )
            }
            if url.path.contains("retrieveUserQuotaSummary") {
                return (
                    Self.response(url, status: 200),
                    Data(#"""
                    {
                      "response": {
                        "groups": [
                          {
                            "displayName": "Gemini Models",
                            "buckets": [
                              { "bucketId": "gemini-5h", "remainingFraction": 0.81, "window": "5h" }
                            ]
                          }
                        ]
                      }
                    }
                    """#.utf8)
                )
            }
            return (Self.response(url, status: 500), Data())
        }
        defer { ModelUsageURLProtocol.handler = nil }

        let client = ModelUsageClient(
            session: Self.session(),
            antigravityClientResolver: {
                AntigravityOAuthClient(
                    clientID: AntigravityOAuthClientDiscovery.consumerClientID,
                    clientSecret: fakeSecret
                )
            }
        )
        let expiredCredential = AntigravityOAuthCredential(
            accessToken: "stale-token",
            refreshToken: "1//refresh-token",
            expiresAt: now.addingTimeInterval(-300)
        )
        let snapshot = try await client.fetchSnapshot(
            for: .antigravity,
            credential: .antigravityOAuth(expiredCredential),
            now: now
        )

        XCTAssertEqual(snapshot.planName, "Pro")
        XCTAssertEqual(snapshot.headline, "81% left this session")
        XCTAssertEqual(snapshot.remainingFraction ?? -1, 0.81, accuracy: 0.0001)
    }

    func testUsageClientMapsUnauthorizedResponses() async {
        ModelUsageURLProtocol.handler = { request in
            (Self.response(request.url!, status: 401), Data())
        }
        defer { ModelUsageURLProtocol.handler = nil }

        let client = ModelUsageClient(session: Self.session())
        do {
            _ = try await client.fetchSnapshot(
                for: .openAI,
                credential: .bearer(token: "expired", accountID: nil),
                now: .now
            )
            XCTFail("Expected unauthorized")
        } catch {
            XCTAssertEqual(error as? ModelUsageFetchError, .unauthorized)
        }
    }

    @MainActor
    func testServiceRefreshesOnlyConnectedProvidersEvenWhenCursorIsSignedIn() async {
        let fetcher = StubUsageFetcher(
            snapshots: [
                .openAI: ModelUsageViewState.preview.openAI.connection.snapshot!,
                .claude: ModelUsageViewState.preview.claude.connection.snapshot!,
                .antigravity: ModelUsageViewState.preview.antigravity.connection.snapshot!,
                .cursor: ModelUsageViewState.preview.cursor.connection.snapshot!,
            ]
        )
        let credentials = StubCredentials(
            resolutions: [
                .openAI: ModelUsageAuthResolution(
                    credential: .bearer(token: "tok", accountID: nil),
                    source: "test"
                ),
                .claude: ModelUsageAuthResolution(
                    credential: .claudeOAuth(accessToken: "claude-tok", planName: "Max"),
                    source: "test"
                ),
                .antigravity: ModelUsageAuthResolution(
                    credential: .antigravityOAuth(AntigravityOAuthCredential(accessToken: "agy-tok")),
                    source: "test"
                ),
                .cursor: ModelUsageAuthResolution(
                    credential: .sessionCookie("cursor-cookie"),
                    source: "test"
                ),
            ],
            onResolve: { provider in
                XCTAssertNotEqual(provider, .cursor, "Disconnected providers must not read credentials")
            }
        )
        let service = ModelUsageService(
            credentials: credentials,
            client: fetcher,
            refreshInterval: .seconds(60)
        )

        await service.refreshNow()

        XCTAssertEqual(service.state.openAI.connection.snapshot?.headline, "68% left this session")
        XCTAssertEqual(service.state.claude.connection.snapshot?.headline, "74% left this session")
        XCTAssertEqual(service.state.antigravity.connection.snapshot?.headline, "82% left · Gemini 5h")
        XCTAssertEqual(service.state.cursor.connection, .notSignedIn)
        XCTAssertEqual(service.state.compactSummary, "OpenAI 68% · Claude 74% · Antigravity 82%")
    }

    @MainActor
    func testAntigravityKeychainCanPromptOnlyFromItsOwnSettingsAction() async throws {
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }

        let snapshot = try XCTUnwrap(ModelUsageViewState.preview.antigravity.connection.snapshot)
        let service = ModelUsageService(
            credentials: ModelUsageCredentialStore(
                homeDirectory: home,
                environment: [:],
                keychain: StubKeychain(
                    items: ["gemini|antigravity": #"{"access_token":"agy-token"}"#],
                    requiresAntigravityPrompt: true
                )
            ),
            client: StubUsageFetcher(snapshots: [.antigravity: snapshot])
        )

        await service.refreshNow()
        XCTAssertEqual(service.state.antigravity.connection, .notSignedIn)

        await service.refreshNow(provider: .openAI)
        XCTAssertEqual(service.state.antigravity.connection, .notSignedIn)

        await service.refreshNow(provider: .antigravity)
        XCTAssertEqual(service.state.antigravity.connection, .loaded(snapshot))

        await service.refreshNow()
        XCTAssertEqual(service.state.antigravity.connection, .notSignedIn)
    }

    @MainActor
    func testServiceRetainsLoadedSnapshotDuringTransientRateLimit() async {
        let initial = ModelUsageViewState.preview.claude.connection.snapshot!
        var initialState = ModelUsageViewState.empty
        initialState.claude = ModelUsageProviderState(connection: .loaded(initial), isRefreshing: false)

        let service = ModelUsageService(
            credentials: StubCredentials(resolutions: [
                .claude: ModelUsageAuthResolution(
                    credential: .claudeOAuth(accessToken: "tok", planName: "Max"),
                    source: "test"
                ),
            ]),
            client: StubUsageFetcher(snapshots: [:], errors: [.claude: .rateLimited]),
            initialState: initialState
        )

        await service.refreshNow()

        XCTAssertEqual(service.state.claude.connection, .loaded(initial))
        XCTAssertFalse(service.state.claude.isRefreshing)
    }

    @MainActor
    func testViewModelForwardsModelUsageRefresh() {
        var refreshed: ModelUsageProvider?
        var hooks = AppViewModel.Hooks()
        hooks.onRefreshModelUsage = { refreshed = $0 }
        let viewModel = AppViewModel(hooks: hooks)
        viewModel.refreshModelUsage(.antigravity)
        XCTAssertEqual(refreshed, .antigravity)
    }

    @MainActor
    func testCompactSummaryAndUtilityMetersIgnoreDisconnectedProviders() {
        var state = ModelUsageViewState.empty
        state.openAI.connection = .loaded(
            ModelUsageSnapshot(
                planName: "Plus",
                headline: "94% left this session",
                detail: "",
                remainingFraction: 0.94,
                meters: [],
                fetchedAt: .now
            )
        )
        state.claude.connection = .loaded(
            ModelUsageSnapshot(
                planName: "Max",
                headline: "74% left this session",
                detail: "",
                remainingFraction: 0.74,
                meters: [],
                fetchedAt: .now
            )
        )
        state.cursor.connection = .loaded(
            ModelUsageSnapshot(
                planName: "Pro",
                headline: "38% left",
                detail: "",
                remainingFraction: 0.38,
                meters: [],
                fetchedAt: .now
            )
        )
        XCTAssertEqual(state.compactSummary, "OpenAI 94% · Claude 74%")
        XCTAssertTrue(state.showsUtilityMeters)

        state.openAI = .empty
        state.claude = .empty
        XCTAssertNil(state.compactSummary)
        XCTAssertFalse(state.showsUtilityMeters)
        XCTAssertFalse(ModelUsageViewState.empty.showsUtilityMeters)
    }

    func testLogoFillTracksAndClampsRemainingAllowance() {
        var state = ModelUsageViewState.preview.openAI
        XCTAssertEqual(ModelUsageLogoFill.level(for: state), 0.68, accuracy: 0.0001)

        var snapshot = state.connection.snapshot!
        snapshot.remainingFraction = -0.25
        state.connection = .loaded(snapshot)
        XCTAssertEqual(ModelUsageLogoFill.level(for: state), 0, accuracy: 0.0001)

        snapshot.remainingFraction = 1.25
        state.connection = .loaded(snapshot)
        XCTAssertEqual(ModelUsageLogoFill.level(for: state), 1, accuracy: 0.0001)

        XCTAssertEqual(ModelUsageLogoFill.level(for: .empty), 0, accuracy: 0.0001)
        XCTAssertEqual(
            ModelUsageLogoFill.ghostOpacity(for: .empty),
            ModelUsageLogoFill.inactiveOpacity,
            accuracy: 0.0001
        )
    }

    @MainActor
    func testBundledProviderLogosLoadAndRasterizeForAllProviders() {
        for provider in ModelUsageProvider.allCases {
            let image = ProviderLogo.image(named: provider.logoResourceName)
            XCTAssertNotNil(image, "Missing bundled SVG logo for \(provider.rawValue)")
            var rect = CGRect(x: 0, y: 0, width: 20, height: 20)
            let cgImage = image?.cgImage(forProposedRect: &rect, context: nil, hints: nil)
            XCTAssertNotNil(cgImage, "SVG logo for \(provider.rawValue) failed to rasterize for mask")
        }
    }

    func testLiquidWaveFillClosesAlongTheBottomEdgeInsteadOfDiagonally() {
        let paths = LiquidWaveGeometry.paths(
            in: CGRect(x: 0, y: 0, width: 20, height: 20),
            level: 0.5,
            phase: 0,
            amplitude: 0
        )

        XCTAssertTrue(paths.fill.contains(CGPoint(x: 1, y: 1)))
        XCTAssertTrue(paths.fill.contains(CGPoint(x: 19, y: 1)))
        XCTAssertFalse(paths.fill.contains(CGPoint(x: 10, y: 19)))
    }

    private static func jwt(sub: String) -> String {
        let header = Data(#"{"alg":"none"}"#.utf8).base64URLEncodedString()
        let payload = Data("{\"sub\":\"\(sub)\"}".utf8).base64URLEncodedString()
        return "\(header).\(payload).sig"
    }

    private static func writeCursorStateDatabase(at url: URL, accessToken: String) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/sqlite3")
        process.arguments = [
            url.path,
            """
            CREATE TABLE ItemTable (key TEXT PRIMARY KEY, value TEXT);
            INSERT INTO ItemTable (key, value) VALUES ('cursorAuth/accessToken', '\(accessToken)');
            """
        ]
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
    }

    private static func session() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ModelUsageURLProtocol.self]
        return URLSession(configuration: configuration)
    }

    private static func response(_ url: URL, status: Int) -> HTTPURLResponse {
        HTTPURLResponse(
            url: url,
            statusCode: status,
            httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "application/json"]
        )!
    }
}

private struct StubCredentials: ModelUsageCredentialReading {
    var resolutions: [ModelUsageProvider: ModelUsageAuthResolution]
    var onResolve: @Sendable (ModelUsageProvider) -> Void = { _ in }

    func resolve(_ provider: ModelUsageProvider, allowAntigravityKeychainPrompt: Bool) -> ModelUsageAuthResolution? {
        onResolve(provider)
        return resolutions[provider]
    }
}

private struct StubUsageFetcher: ModelUsageFetching {
    var snapshots: [ModelUsageProvider: ModelUsageSnapshot]
    var errors: [ModelUsageProvider: ModelUsageFetchError] = [:]

    func fetchSnapshot(
        for provider: ModelUsageProvider,
        credential: ModelUsageCredential,
        now: Date,
        userInitiated: Bool
    ) async throws -> ModelUsageSnapshot {
        if let error = errors[provider] { throw error }
        guard let snapshot = snapshots[provider] else {
            throw ModelUsageFetchError.unavailable
        }
        return snapshot
    }
}

private struct StubKeychain: ModelUsageKeychainReading {
    var items: [String: String] = [:]
    var requiresAntigravityPrompt = false

    func password(service: String, account: String?, allowPrompt: Bool) -> String? {
        if service == "gemini", requiresAntigravityPrompt, !allowPrompt {
            return nil
        }
        if let account {
            return items["\(service)|\(account)"]
        }
        return items[service]
    }
}

private final class ModelUsageURLProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var handler: ((URLRequest) -> (HTTPURLResponse, Data))?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let handler = Self.handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        let (response, data) = handler(request)
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

private extension Data {
    func base64URLEncodedString() -> String {
        base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}
