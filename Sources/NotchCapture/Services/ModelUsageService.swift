import Foundation
import os

@MainActor
protocol ModelUsageControlling: AnyObject {
    var state: ModelUsageViewState { get }
    var onChange: (@MainActor (ModelUsageViewState) -> Void)? { get set }

    func start()
    func stop()
    func refresh(_ provider: ModelUsageProvider)
}

@MainActor
final class ModelUsageService: ModelUsageControlling {
    static let refreshInterval: Duration = .seconds(120)

    private let logger = Logger(
        subsystem: "com.lipe.notchcapture",
        category: "ModelUsage"
    )

    private let credentials: any ModelUsageCredentialReading
    private let client: any ModelUsageFetching
    private let now: @Sendable () -> Date
    private let refreshInterval: Duration

    private(set) var state: ModelUsageViewState {
        didSet {
            guard state != oldValue else { return }
            onChange?(state)
        }
    }

    var onChange: (@MainActor (ModelUsageViewState) -> Void)?
    private var refreshTask: Task<Void, Never>?
    private var isStarted = false

    init(
        credentials: any ModelUsageCredentialReading = ModelUsageCredentialStore(),
        client: any ModelUsageFetching = ModelUsageClient(),
        now: @escaping @Sendable () -> Date = { .now },
        refreshInterval: Duration = ModelUsageService.refreshInterval,
        initialState: ModelUsageViewState = .empty
    ) {
        self.credentials = credentials
        self.client = client
        self.now = now
        self.refreshInterval = refreshInterval
        self.state = initialState
    }

    func start() {
        guard !isStarted else { return }
        isStarted = true
        refreshTask?.cancel()
        refreshTask = Task { [weak self] in
            while let self, self.isStarted, !Task.isCancelled {
                await self.refreshNow()
                do {
                    try await Task.sleep(for: self.refreshInterval)
                } catch {
                    break
                }
            }
        }
    }

    func stop() {
        isStarted = false
        refreshTask?.cancel()
        refreshTask = nil
    }

    func refresh(_ provider: ModelUsageProvider) {
        Task { [weak self] in
            await self?.refreshNow(provider: provider)
        }
    }

    func refreshNow(provider selectedProvider: ModelUsageProvider? = nil) async {
        let userInitiated = selectedProvider != nil
        var scheduled: [(provider: ModelUsageProvider, credential: ModelUsageCredential, hadSnapshot: Bool)] = []
        for provider in ModelUsageProvider.connectedProviders {
            guard selectedProvider == nil || selectedProvider == provider else { continue }
            guard !state[provider].isRefreshing else { continue }
            guard let resolution = credentials.resolve(
                provider,
                allowAntigravityKeychainPrompt: selectedProvider == .antigravity
            ) else {
                update(provider, connection: .notSignedIn, isRefreshing: false)
                continue
            }
            let hadSnapshot = state[provider].connection.snapshot != nil
            if hadSnapshot {
                update(provider, isRefreshing: true)
            } else {
                update(provider, connection: .loading, isRefreshing: true)
            }
            scheduled.append((provider, resolution.credential, hadSnapshot))
        }

        guard !scheduled.isEmpty else { return }
        let client = self.client
        let timestamp = self.now()

        await withTaskGroup(
            of: (ModelUsageProvider, Bool, Result<ModelUsageSnapshot, Error>).self
        ) { group in
            for item in scheduled {
                group.addTask {
                    let result: Result<ModelUsageSnapshot, Error>
                    do {
                        let snapshot = try await client.fetchSnapshot(
                            for: item.provider,
                            credential: item.credential,
                            now: timestamp,
                            userInitiated: userInitiated
                        )
                        result = .success(snapshot)
                    } catch {
                        result = .failure(error)
                    }
                    return (item.provider, item.hadSnapshot, result)
                }
            }

            for await (provider, hadSnapshot, result) in group {
                apply(result: result, for: provider, hadSnapshot: hadSnapshot)
            }
        }
    }

    private func apply(
        result: Result<ModelUsageSnapshot, Error>,
        for provider: ModelUsageProvider,
        hadSnapshot: Bool
    ) {
        switch result {
        case let .success(snapshot):
            update(provider, connection: .loaded(snapshot), isRefreshing: false)
        case let .failure(error as ModelUsageFetchError):
            logger.error("\(provider.displayName, privacy: .public) usage failed: \(error.statusText(for: provider), privacy: .public)")
            if error == .rateLimited, hadSnapshot {
                // Keep the last measured allowance visible during a transient 429 cooldown.
                update(provider, isRefreshing: false)
                return
            }
            update(
                provider,
                connection: .failed(error.statusText(for: provider)),
                isRefreshing: false
            )
        case let .failure(error):
            logger.error("\(provider.displayName, privacy: .public) usage failed: \(error.localizedDescription, privacy: .public)")
            update(
                provider,
                connection: .failed(ModelUsageFetchError.unavailable.statusText(for: provider)),
                isRefreshing: false
            )
        }
    }

    private func update(
        _ provider: ModelUsageProvider,
        connection: ModelUsageConnectionState? = nil,
        isRefreshing: Bool? = nil
    ) {
        var next = state[provider]
        if let connection {
            next.connection = connection
        }
        if let isRefreshing {
            next.isRefreshing = isRefreshing
        }
        state[provider] = next
    }
}
