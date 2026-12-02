import AppKit
import Foundation
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class AppViewModel: ObservableObject {
    enum ItemKind: String, Codable, Hashable {
        case note
        case task
    }

    enum ComposerCommand: String, CaseIterable, Identifiable, Hashable {
        case folder
        case clear

        var id: String { rawValue }
        var completion: String {
            switch self {
            case .folder: "/folder "
            case .clear: "/clear"
            }
        }
        var title: String {
            switch self {
            case .folder: "Create folder"
            case .clear: "Clear completed tasks"
            }
        }
        var detail: String {
            switch self {
            case .folder: "Create a folder here"
            case .clear: "Move all completed tasks to Trash"
            }
        }
        var icon: String {
            switch self {
            case .folder: "folder.badge.plus"
            case .clear: "checkmark.circle"
            }
        }
    }

    enum ReorderPlacement: Hashable {
        case before
        case after
    }

    @Published var surfaceState: SurfaceState
    @Published var items: [LedgerItem] {
        didSet {
            invalidateDerivedLedger()
            reconcileSelectionForCurrentView()
        }
    }
    @Published var selectedItemID: UUID?
    @Published var selectedFolderID: UUID?
    @Published private(set) var keyboardFocus: KeyboardFocus = .composer
    @Published private(set) var isNavigatingToParent = false
    @Published var browseLocation: BrowseLocation = .root {
        didSet {
            invalidateDerivedLedger()
            reconcileSelectionForCurrentView()
        }
    }
    @Published var filter: InboxFilter = .all {
        didSet {
            invalidateDerivedLedger()
            guard oldValue != filter else { return }
            reconcileSelectionForCurrentView()
        }
    }
    @Published var composerText = "" {
        didSet {
            invalidateDerivedLedger()
            reconcileSelectionForCurrentView()
        }
    }
    /// Search scope is intentionally session state. Root and global filter
    /// routes search every folder; entering a folder resets the composer to
    /// that folder until the user explicitly broadens the scope.
    @Published var composerSearchesAllFolders: Bool {
        didSet {
            invalidateDerivedLedger()
            reconcileSelectionForCurrentView()
        }
    }
    /// Shared with the expanded inbox's folder disclosure state so keyboard
    /// navigation follows the rows that are actually rendered. The UI may
    /// persist its preference separately; this value is the current session
    /// snapshot used by the navigation model.
    @Published var isFolderSectionExpanded: Bool {
        didSet {
            guard oldValue != isFolderSectionExpanded else { return }
            invalidateDerivedLedger()
            reconcileSelectionForCurrentView()
        }
    }
    @Published private(set) var composerImages: [ComposerImage] = []
    @Published var confirmation: Confirmation?
    @Published var itemEditSession: ItemEditSession?
    @Published var errorMessage: String?
    @Published var folders: [FolderSummary] {
        didSet {
            invalidateDerivedLedger()
            reconcileSelectionForCurrentView()
        }
    }
    @Published var tags: [TagSummary] {
        didSet { invalidateDerivedLedger() }
    }
    @Published var newFolderName = ""
    @Published private(set) var selectedTagSuggestionIndex = 0
    @Published private(set) var selectedComposerCommandIndex = 0
    @Published private(set) var isTagAutocompleteDismissed = false
    @Published var autoHideExternalPill: Bool
    @Published var isScreenSharePrivacyEnabled: Bool {
        didSet {
            guard oldValue != isScreenSharePrivacyEnabled else { return }
            if isScreenSharePrivacyEnabled {
                privacyAliasSeed = UInt64.random(in: UInt64.min...UInt64.max)
                // An inline editor contains the original item text, so it must
                // not remain visible after privacy mode is enabled.
                cancelEditing()
            }
        }
    }
    @Published var launchAtLogin: Bool {
        didSet { hooks.onSetLaunchAtLogin(launchAtLogin) }
    }
    @Published var timeFormat: TimeFormat {
        didSet { hooks.onSetTimeFormat(timeFormat) }
    }
    @Published var compactPresentationSize: CompactPresentationSize {
        didSet {
            hooks.onSetCompactPresentationSize(compactPresentationSize)
            refreshEffectiveCompactPresentationSize()
        }
    }
    /// The size currently rendered by passive pills. Full-screen content can
    /// temporarily reduce this without rewriting the user's saved preference.
    @Published private(set) var effectiveCompactPresentationSize: CompactPresentationSize
    /// False when Sparkle is inert (bare `swift run`, design previews).
    @Published var updatesEnabled = false
    @Published private(set) var notification: NotchNotification?
    @Published var nowPlaying: NowPlayingSnapshot?
    @Published var nowPlayingPresentation: NowPlayingPresentation?
    @Published var mediaConnectionStates: [NowPlayingSource: NowPlayingConnectionState] = [:]
    @Published var nowPlayingArtwork: NSImage?
    @Published var nowPlayingWaveform = MusicWaveformLevels.silent
    @Published var audioOutputState: AudioOutputViewState
    @Published var studioLightState: StudioLightViewState
    @Published var modelUsageState: ModelUsageViewState
    @Published var cameraPreview: CameraService.PreviewState = .idle
    @Published var cameraControls: CameraControlService.Capabilities = .none
    /// In the device's own units, where 100 is 1x — the same scale as
    /// `cameraControls.zoomRange`, so the two are always comparable.
    @Published var cameraZoom: Double = 100
    /// The gimbal's aim in arcseconds, matching `cameraControls.panRange` and
    /// `tiltRange`.
    @Published var cameraPan: Double = 0
    @Published var cameraTilt: Double = 0
    @Published private(set) var cameraPresets: [CameraPresetSlot: CameraPreset] = [:]
    @Published private(set) var selectedCameraPresetSlot: CameraPresetSlot?
    @Published var compactSurfaceLayout = CompactSurfaceLayout.external
    @Published var onboardingStep: OnboardingStep = .capture

    /// True while the user has not finished onboarding; every attempt to open
    /// the expanded surface resumes onboarding at the current step instead.
    private(set) var needsOnboarding: Bool
    @Published private(set) var isIdlePillHidden = false
    private var forcesMinimalCompactPresentation = false
    @Published var shortcuts: [Shortcut]
    @Published var shortcutRecordingRequest: ShortcutRecordingRequest?
    /// Items whose completion is committed but still "held" in place so the
    /// completion choreography (check pop + wash) can land before the row
    /// reorders or leaves the filtered list. Held items keep their pre-completion
    /// filter/sort behavior; persistence is not deferred.
    @Published private(set) var completionHoldIDs: Set<UUID> = [] {
        didSet { invalidateDerivedLedger() }
    }
    private var completionHoldTasks: [UUID: Task<Void, Never>] = [:]
    @Published private(set) var pendingLedgerUndo: LedgerUndoPresentation?
    private var ledgerUndoDismissTask: Task<Void, Never>?

    var hooks: Hooks
    private let now: () -> Date
    private var composerDraftID = UUID()
    private var privacyAliasSeed: UInt64
    private struct PendingNotification {
        var notification: NotchNotification
        var isEligibleForPresentation: Bool
    }
    private var pendingNotifications: [String: PendingNotification] = [:]
    private var pendingNotificationOrder: [String] = []
    private var notificationResumeState: SurfaceState?

    /// Memoized derived state. The filter/sort pipeline over all items runs
    /// often (several times per render pass), so it is computed at most once
    /// per mutation of the inputs instead of on every access.
    private var cachedVisibleItems: [LedgerItem]?
    private var cachedVisibleFolders: [FolderSummary]?
    private var cachedVisibleTagGroups: [TagGroup]?
    private var cachedParsedQuery: (source: String, parsed: ParsedTagText)?

    private func invalidateDerivedLedger() {
        cachedVisibleItems = nil
        cachedVisibleFolders = nil
        cachedVisibleTagGroups = nil
    }

    init(
        surfaceState: SurfaceState = .collapsed,
        items: [LedgerItem] = [],
        folders: [FolderSummary] = [],
        tags: [TagSummary] = [],
        autoHideExternalPill: Bool = false,
        isScreenSharePrivacyEnabled: Bool = false,
        launchAtLogin: Bool = false,
        timeFormat: TimeFormat = .twelveHour,
        compactPresentationSize: CompactPresentationSize = .minimal,
        nowPlaying: NowPlayingSnapshot? = nil,
        nowPlayingPresentation: NowPlayingPresentation? = nil,
        nowPlayingArtwork: NSImage? = nil,
        audioOutputState: AudioOutputViewState = .empty,
        studioLightState: StudioLightViewState = .empty,
        modelUsageState: ModelUsageViewState = .empty,
        composerSearchesAllFolders: Bool = true,
        isFolderSectionExpanded: Bool = false,
        shortcuts: [Shortcut] = [
            Shortcut(action: .openComposer, title: "Open composer", displayValue: "⌃⇧N")
        ],
        hooks: Hooks = Hooks(),
        now: @escaping () -> Date = { .now },
        privacyAliasSeed: UInt64 = UInt64.random(in: UInt64.min...UInt64.max)
    ) {
        self.surfaceState = surfaceState
        self.needsOnboarding = surfaceState == .onboarding
        self.items = items
        self.itemEditSession = nil
        self.folders = folders
        self.tags = tags
        self.autoHideExternalPill = autoHideExternalPill
        self.isScreenSharePrivacyEnabled = isScreenSharePrivacyEnabled
        self.privacyAliasSeed = privacyAliasSeed
        self.launchAtLogin = launchAtLogin
        self.timeFormat = timeFormat
        self.compactPresentationSize = compactPresentationSize
        self.effectiveCompactPresentationSize = compactPresentationSize
        self.nowPlaying = nowPlaying
        self.nowPlayingPresentation = nowPlayingPresentation
        self.nowPlayingArtwork = nowPlayingArtwork
        self.audioOutputState = audioOutputState
        self.studioLightState = studioLightState
        self.modelUsageState = modelUsageState
        self.composerSearchesAllFolders = composerSearchesAllFolders
        self.isFolderSectionExpanded = isFolderSectionExpanded
        self.shortcuts = shortcuts
        self.hooks = hooks
        self.now = now
        self.pendingLedgerUndo = nil
    }

    var visibleItems: [LedgerItem] {
        if let cachedVisibleItems { return cachedVisibleItems }
        let query = parsedComposerQuery
        let visible = items
            .filter(matchesFilter)
            .filter(matchesBrowseLocation)
            .filter { item in
                matchesQuery(item, query: query)
            }
            .sorted { lhs, rhs in
                if lhs.isPinned != rhs.isPinned { return lhs.isPinned }
                return itemComesBefore(lhs, rhs)
            }
        cachedVisibleItems = visible
        return visible
    }

    var pinnedItems: [LedgerItem] { visibleItems.filter(\.isPinned) }
    var unpinnedItems: [LedgerItem] { visibleItems.filter { !$0.isPinned } }

    var visibleFolders: [FolderSummary] {
        if let cachedVisibleFolders { return cachedVisibleFolders }
        let visible = computeVisibleFolders()
        cachedVisibleFolders = visible
        return visible
    }

    private func computeVisibleFolders() -> [FolderSummary] {
        let query = parsedComposerQuery
        guard query.tagNames.isEmpty else { return [] }
        return folders
            .filter { isShowingGlobalSearchResults || $0.parentID == currentFolder?.id }
            .filter { folder in
                filter == .all || matchingItemCount(in: folder.id) > 0
            }
            .filter { folder in
                let name = isShowingGlobalSearchResults ? folderPath(for: folder, privacyMasked: false) : folder.name
                return query.text.isEmpty || name.localizedCaseInsensitiveContains(query.text)
            }
            .sorted {
                if $0.sortOrder != $1.sortOrder { return $0.sortOrder < $1.sortOrder }
                return $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
            }
    }

    var currentFolder: FolderSummary? {
        guard case let .folder(id) = browseLocation else { return nil }
        return folders.first { $0.id == id }
    }

    var navigationTitle: String { currentFolder.map(displayName(for:)) ?? "Inbox" }
    var captureDestinationID: UUID? { currentFolder?.id }
    var captureDestinationName: String { currentFolder.map(displayName(for:)) ?? "Inbox" }
    var isAtRoot: Bool { browseLocation == .root }
    var isShowingGlobalSearchResults: Bool {
        composerHasQuery && (isAtRoot || composerSearchesAllFolders)
    }
    var canReorderVisibleItems: Bool {
        !isShowingGlobalSearchResults && itemEditSession == nil
    }
    var hasVisibleContent: Bool {
        !visibleTagGroups.isEmpty || !visibleFolders.isEmpty || !visibleItems.isEmpty
    }
    var showsInboxSection: Bool { isAtRoot && !composerHasQuery && !visibleItems.isEmpty }

    func displayTitle(for item: LedgerItem) -> String {
        guard isScreenSharePrivacyEnabled else { return item.title }
        return ScreenSharePrivacyAlias.title(
            for: item.id,
            seed: privacyAliasSeed,
            kind: .item
        )
    }

    func displayName(for folder: FolderSummary) -> String {
        displayFolderName(id: folder.id, fallback: folder.name) ?? folder.name
    }

    func displayFolderName(id: UUID?, fallback: String?) -> String? {
        guard let id else { return fallback }
        guard isScreenSharePrivacyEnabled else { return fallback }
        return ScreenSharePrivacyAlias.title(
            for: id,
            seed: privacyAliasSeed,
            kind: .folder
        )
    }

    func displayFolderPath(id: UUID?, fallback: String?) -> String? {
        guard let folder = folders.first(where: { $0.id == id }) else {
            return displayFolderName(id: id, fallback: fallback)
        }
        return folderPath(for: folder)
    }

    var parentFolder: FolderSummary? {
        guard let parentID = currentFolder?.parentID else { return nil }
        return folders.first { $0.id == parentID }
    }

    var parentDestinationName: String { parentFolder.map(displayName(for:)) ?? "Inbox" }

    func folderPath(for folder: FolderSummary, privacyMasked: Bool = true) -> String {
        let byID = Dictionary(uniqueKeysWithValues: folders.map { ($0.id, $0) })
        var components: [String] = []
        var current: FolderSummary? = folder
        var visited: Set<UUID> = []
        while let node = current, visited.insert(node.id).inserted {
            components.append(privacyMasked ? displayName(for: node) : node.name)
            current = node.parentID.flatMap { byID[$0] }
        }
        return components.reversed().joined(separator: " / ")
    }

    var folderDestinations: [FolderSummary] {
        folders.sorted {
            let comparison = folderPath(for: $0, privacyMasked: false)
                .localizedCaseInsensitiveCompare(folderPath(for: $1, privacyMasked: false))
            return comparison == .orderedSame ? $0.id.uuidString < $1.id.uuidString : comparison == .orderedAscending
        }
    }

    func descendantFolderIDs(of id: UUID) -> Set<UUID> {
        let children = Dictionary(grouping: folders, by: \.parentID)
        var result: Set<UUID> = []
        var pending = [id]
        while let parentID = pending.popLast() {
            for child in children[parentID] ?? [] where child.id != id {
                if result.insert(child.id).inserted { pending.append(child.id) }
            }
        }
        return result
    }

    func moveDestinations(for folder: FolderSummary) -> [FolderSummary] {
        let excluded = descendantFolderIDs(of: folder.id).union([folder.id])
        return folderDestinations.filter { !excluded.contains($0.id) }
    }

    /// Whether the current inbox mutation has a reversible action available.
    /// Only one operation is retained; unrelated edits can happen while it is
    /// available because undo applies status fields to the current row.
    var pendingLedgerUndoAction: LedgerUndoAction? { pendingLedgerUndo?.action }
    var canUndoLedgerAction: Bool { pendingLedgerUndo != nil }
    var undoLedgerActionTitle: String? { pendingLedgerUndo?.title }

    /// `/folder` is deliberately a complete command rather than search text.
    /// It must begin the composer text and be followed by whitespace or end of input,
    /// so `/folderish` remains an ordinary capture/search query.
    private var folderCommandName: String? {
        let command = "/folder"
        guard composerText.count >= command.count,
              composerText.prefix(command.count).caseInsensitiveCompare(command) == .orderedSame else {
            return nil
        }
        let remainder = composerText.dropFirst(command.count)
        guard remainder.isEmpty || remainder.first?.isWhitespace == true else { return nil }
        return String(remainder)
    }

    /// A recognized leading slash starts command mode. Two leading slashes are
    /// an escape for a literal slash query, so `//foo` searches for `/foo` and
    /// can still be captured as `/foo` when there are no matches.
    private var isEscapedSlashQuery: Bool {
        normalizedComposerText.hasPrefix("//")
    }

    private var slashCommandQuery: String? {
        guard composerText.first == "/", !isEscapedSlashQuery else { return nil }
        let query = String(composerText.dropFirst())
        guard !query.contains(where: \.isWhitespace) else { return nil }
        return query
    }

    /// True while the composer is offering slash commands. Keeping this
    /// separate from the query parser prevents `/folder` and `/clear` from
    /// accidentally becoming ordinary ledger searches while they are typed.
    var isComposerCommandMode: Bool {
        guard let query = slashCommandQuery else { return false }
        return query.isEmpty || ComposerCommand.allCases.contains {
            $0.rawValue.hasPrefix(query.lowercased())
        }
    }

    var isFolderCommandActive: Bool { folderCommandName != nil }
    var isClearCommandActive: Bool {
        normalizedComposerText.caseInsensitiveCompare("/clear") == .orderedSame
    }
    var composerCommandSuggestions: [ComposerCommand] {
        guard let query = slashCommandQuery else { return [] }
        guard !query.isEmpty else { return ComposerCommand.allCases }
        return ComposerCommand.allCases.filter {
            $0.rawValue.range(
                of: query,
                options: [.caseInsensitive, .anchored]
            ) != nil
        }
    }
    var composerHasQuery: Bool {
        !isFolderCommandActive
            && !isClearCommandActive
            && !isComposerCommandMode
            && !normalizedComposerText.isEmpty
    }
    var composerHasImages: Bool { !composerImages.isEmpty }
    var composerHasDraft: Bool {
        !normalizedComposerText.isEmpty || composerHasImages
    }
    var searchMatchCount: Int {
        visibleFolders.count + visibleItems.count
    }
    var composerHasMatches: Bool { composerHasQuery && searchMatchCount > 0 }
    var canCreateStandaloneTag: Bool {
        guard !composerHasImages else { return false }
        let query = parsedComposerQuery
        guard query.isTagOnly, query.tagNames.count == 1 else { return false }
        let normalized = CaptureTagParser.normalize(query.tagNames[0])
        return !tags.contains { CaptureTagParser.normalize($0.name) == normalized }
    }
    var composerIsTagOnly: Bool { parsedComposerQuery.isTagOnly }
    var exactComposerTagExists: Bool {
        let query = parsedComposerQuery
        guard query.isTagOnly, query.tagNames.count == 1 else { return false }
        let normalized = CaptureTagParser.normalize(query.tagNames[0])
        return tags.contains { CaptureTagParser.normalize($0.name) == normalized }
    }
    var canAddComposerText: Bool {
        !isFolderCommandActive && !isClearCommandActive
            && composerHasQuery && searchMatchCount == 0 && !parsedComposerQuery.isTagOnly
    }
    var canSubmitComposer: Bool {
        isFolderCommandActive || isClearCommandActive || composerHasImages || canAddComposerText || canCreateStandaloneTag
    }
    var composerActionLabel: String {
        if isFolderCommandActive { return "Create folder" }
        if isClearCommandActive { return "Clear" }
        if canCreateStandaloneTag { return "Create tag" }
        return "Add"
    }

    var completedTaskCount: Int {
        clearableCompletedTaskIDs.count
    }

    var visibleTagGroups: [TagGroup] {
        if let cachedVisibleTagGroups { return cachedVisibleTagGroups }
        let groups = computeVisibleTagGroups()
        cachedVisibleTagGroups = groups
        return groups
    }

    private func computeVisibleTagGroups() -> [TagGroup] {
        guard isAtRoot, !composerHasQuery else { return [] }
        return tags.compactMap { tag in
            let count = filteredItemCount(for: tag.id)
            guard filter == .all || count > 0 else { return nil }
            return TagGroup(tag: tag, count: count)
        }.sorted {
            if $0.count != $1.count { return $0.count > $1.count }
            return $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
    }

    var tagSuggestions: [TagSuggestion] {
        guard !isFolderCommandActive,
              !isTagAutocompleteDismissed,
              let fragment = CaptureTagParser.activeTagFragment(in: composerText) else { return [] }
        let normalized = CaptureTagParser.normalize(fragment)
        let matches = tags
            .filter { normalized.isEmpty || CaptureTagParser.normalize($0.name).hasPrefix(normalized) }
            .map { TagGroup(tag: $0, count: filteredItemCount(for: $0.id)) }
            .sorted {
                if $0.count != $1.count { return $0.count > $1.count }
                return $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
            }
        let canCreate = !fragment.isEmpty &&
            !tags.contains(where: { CaptureTagParser.normalize($0.name) == normalized })
        let existingLimit = canCreate ? 4 : 5
        var suggestions = matches.prefix(existingLimit).map(TagSuggestion.existing)
        if canCreate {
            suggestions.append(.create(fragment))
        }
        return Array(suggestions.prefix(5))
    }

    func openExpanded() {
        errorMessage = nil
        guard !needsOnboarding else {
            surfaceState = .onboarding
            return
        }
        keyboardFocus = .composer
        surfaceState = .expanded
    }

    func collapseExpanded() {
        guard surfaceState == .expanded else { return }
        handleDismissalRequest(.externalClick)
    }

    /// One step is a tenth of the camera's own travel, which lands on tidy
    /// stops for the common 1x–4x range without hard-coding that range.
    var cameraZoomStep: Double {
        guard let range = cameraControls.zoomRange else { return 0 }
        return (range.upperBound - range.lowerBound) / 10
    }

    var canZoomIn: Bool {
        guard let range = cameraControls.zoomRange else { return false }
        return cameraZoom < range.upperBound - 0.001
    }

    var canZoomOut: Bool {
        guard let range = cameraControls.zoomRange else { return false }
        return cameraZoom > range.lowerBound + 0.001
    }

    /// The multiplier a person reads off the screen: 100 native units is 1x.
    var cameraZoomFactor: Double { cameraZoom / 100 }

    func stepCameraZoom(by steps: Int) {
        guard let range = cameraControls.zoomRange else { return }
        let target = cameraZoom + (Double(steps) * cameraZoomStep)
        let clamped = min(max(target, range.lowerBound), range.upperBound)
        guard clamped != cameraZoom else { return }
        cameraZoom = clamped
        hooks.onSetCameraZoom(clamped)
    }

    func recenterCamera() {
        guard cameraControls.canRecenter else { return }
        cameraPan = 0
        cameraTilt = 0
        hooks.onRecenterCamera()
    }

    /// One degree. The gimbal quantises to whole degrees, so finer updates are
    /// pure traffic — this is what keeps a drag from flooding the motor.
    static let cameraPanTiltStep: Double = 3600

    /// Aims the gimbal at an absolute position, clamped to its travel. Both
    /// axes move together because the device writes them as a single pair.
    func moveCamera(toPan pan: Double, tilt: Double) {
        guard let panRange = cameraControls.panRange,
              let tiltRange = cameraControls.tiltRange else { return }
        let steppedPan = Self.quantized(pan, to: panRange)
        let steppedTilt = Self.quantized(tilt, to: tiltRange)
        guard steppedPan != cameraPan || steppedTilt != cameraTilt else { return }
        cameraPan = steppedPan
        cameraTilt = steppedTilt
        hooks.onMoveCamera(steppedPan, steppedTilt)
    }

    /// Re-applies persisted framing even when it matches the last value held by
    /// the view model: the physical camera may have moved while the app was not
    /// running. Persisted values still pass through current device travel.
    func restoreCameraAim(toPan pan: Double, tilt: Double) {
        guard let panRange = cameraControls.panRange,
              let tiltRange = cameraControls.tiltRange else { return }
        let steppedPan = Self.quantized(pan, to: panRange)
        let steppedTilt = Self.quantized(tilt, to: tiltRange)
        cameraPan = steppedPan
        cameraTilt = steppedTilt
        hooks.onMoveCamera(steppedPan, steppedTilt)
    }

    func configureCameraPresets(_ state: CameraPresetState) {
        cameraPresets = state.presetsBySlot
        selectedCameraPresetSlot = state.selectedSlot
    }

    func saveCameraPreset(in slot: CameraPresetSlot) {
        guard cameraControls.canMove else { return }
        let preset = CameraPreset(
            pan: cameraPan,
            tilt: cameraTilt,
            zoom: cameraControls.zoomRange == nil ? nil : cameraZoom
        )
        cameraPresets[slot] = preset
        selectedCameraPresetSlot = slot
        hooks.onSaveCameraPreset(slot, preset)
    }

    func recallCameraPreset(in slot: CameraPresetSlot) {
        guard let preset = cameraPresets[slot] else { return }
        applyCameraPreset(preset)
        selectedCameraPresetSlot = slot
        hooks.onSelectCameraPreset(slot)
    }

    /// Used both for a live recall and for the concealed startup restore.
    /// Unsupported axes are ignored and every supported value is clamped to
    /// the capabilities reported by the currently attached camera.
    func applyCameraPreset(_ preset: CameraPreset) {
        restoreCameraAim(toPan: preset.pan, tilt: preset.tilt)
        guard let zoom = preset.zoom,
              let range = cameraControls.zoomRange else { return }
        let clampedZoom = min(max(zoom, range.lowerBound), range.upperBound)
        cameraZoom = clampedZoom
        hooks.onSetCameraZoom(clampedZoom)
    }

    private static func quantized(_ value: Double, to range: ClosedRange<Double>) -> Double {
        let clamped = min(max(value, range.lowerBound), range.upperBound)
        return (clamped / cameraPanTiltStep).rounded() * cameraPanTiltStep
    }

    /// Opens or closes the webcam mirror. Closing returns to whichever idle
    /// surface the pill would otherwise be showing, so the mirror never leaves
    /// a live activity stranded behind it.
    func toggleMirror() {
        guard surfaceState != .mirror else {
            surfaceState = isIdlePillHidden ? .dormant : idleSurfaceState
            return
        }
        errorMessage = nil
        surfaceState = .mirror
    }

    func advanceOnboarding() {
        guard let next = OnboardingStep(rawValue: onboardingStep.rawValue + 1) else { return }
        onboardingStep = next
    }

    func retreatOnboarding() {
        guard let previous = OnboardingStep(rawValue: onboardingStep.rawValue - 1) else { return }
        onboardingStep = previous
    }

    func finishOnboarding() {
        guard surfaceState == .onboarding else { return }
        needsOnboarding = false
        hooks.onCompleteOnboarding()
        openExpanded()
    }

    func setIdlePillHidden(_ isHidden: Bool) {
        isIdlePillHidden = isHidden
        guard [.dormant, .collapsed, .collapsedActivity].contains(surfaceState) else { return }
        surfaceState = isHidden ? .dormant : idleSurfaceState
    }

    func setFullScreenCompactOverride(_ isActive: Bool) {
        guard forcesMinimalCompactPresentation != isActive else { return }
        forcesMinimalCompactPresentation = isActive
        refreshEffectiveCompactPresentationSize()
    }

    private func refreshEffectiveCompactPresentationSize() {
        let resolvedSize: CompactPresentationSize = forcesMinimalCompactPresentation
            ? .minimal
            : compactPresentationSize
        guard effectiveCompactPresentationSize != resolvedSize else { return }
        effectiveCompactPresentationSize = resolvedSize
    }

    func dismiss() {
        itemEditSession = nil
        flushCompletionHolds()
        clearSelection()
        resetComposerDraft()
        errorMessage = nil
        surfaceState = isIdlePillHidden ? .dormant : idleSurfaceState
        hooks.onDismiss()
    }

    // MARK: - Notch notifications

    /// Delivers keyed content to the reusable notch notification host. Active
    /// content is always replaced in place; automatic delivery waits until the
    /// current surface is idle instead of interrupting user work.
    func postNotification(
        _ newNotification: NotchNotification,
        delivery: NotchNotificationDelivery
    ) {
        if notification?.id == newNotification.id {
            notification = newNotification
            if surfaceState != .notification, delivery == .immediate {
                revealNotification(newNotification)
            }
            return
        }

        if var pending = pendingNotifications[newNotification.id] {
            pending.notification = newNotification
            if delivery == .whenIdle || delivery == .immediate {
                pending.isEligibleForPresentation = true
            }
            pendingNotifications[newNotification.id] = pending
        } else {
            pendingNotifications[newNotification.id] = PendingNotification(
                notification: newNotification,
                isEligibleForPresentation: delivery != .backgroundUpdate
            )
            pendingNotificationOrder.append(newNotification.id)
        }

        switch delivery {
        case .immediate:
            removePendingNotification(id: newNotification.id)
            revealNotification(newNotification)
        case .whenIdle:
            _ = presentPendingNotificationIfIdle()
        case .backgroundUpdate:
            break
        }
    }

    /// Called when a busy surface returns to its passive state. Returns true
    /// when it presented a notification and superseded the incoming idle state.
    @discardableResult
    func presentPendingNotificationIfIdle() -> Bool {
        guard [.dormant, .collapsed, .collapsedActivity].contains(surfaceState) else {
            return false
        }
        guard let id = pendingNotificationOrder.first(where: {
            pendingNotifications[$0]?.isEligibleForPresentation == true
        }), let pending = pendingNotifications[id] else {
            return false
        }
        removePendingNotification(id: id)
        revealNotification(pending.notification)
        return true
    }

    func performNotificationAction(_ actionID: String) {
        guard let notification else { return }
        let action = notification.actions.first { $0.id == actionID }
        let isImplicitDismissal = notification.dismissalActionID == actionID
            || notification.autoDismissActionID == actionID
        if action?.dismissesNotification == true || isImplicitDismissal {
            removeNotification(id: notification.id)
        }
        hooks.onNotificationAction(notification.id, actionID)
    }

    func removeNotification(id: String) {
        removePendingNotification(id: id)
        guard notification?.id == id else { return }
        notification = nil
        restoreSurfaceAfterNotification()
    }

    private func handleNotificationDismissal() {
        guard let notification else {
            restoreSurfaceAfterNotification()
            return
        }
        if let actionID = notification.dismissalActionID {
            performNotificationAction(actionID)
        } else {
            pendingNotifications[notification.id] = PendingNotification(
                notification: notification,
                isEligibleForPresentation: false
            )
            if !pendingNotificationOrder.contains(notification.id) {
                pendingNotificationOrder.append(notification.id)
            }
            self.notification = nil
            restoreSurfaceAfterNotification()
        }
    }

    private func revealNotification(_ notification: NotchNotification) {
        if surfaceState != .notification {
            notificationResumeState = surfaceState
        }
        self.notification = notification
        surfaceState = .notification
    }

    private func restoreSurfaceAfterNotification() {
        guard surfaceState == .notification else { return }
        let target = notificationResumeState ?? (isIdlePillHidden ? .dormant : idleSurfaceState)
        notificationResumeState = nil
        surfaceState = target == .notification
            ? (isIdlePillHidden ? .dormant : idleSurfaceState)
            : target
    }

    private func removePendingNotification(id: String) {
        pendingNotifications[id] = nil
        pendingNotificationOrder.removeAll { $0 == id }
    }

    /// Pass `capturingAnyway` (⌘Return) to create a new item even when the
    /// text matches existing items; plain Return selects the first match.
    func submitComposer(capturingAnyway: Bool = false) {
        if let proposedFolderName = folderCommandName {
            guard let folderID = createFolderAndReturnID(named: proposedFolderName) else { return }
            openCreatedFolder(id: folderID)
            return
        }

        let text = composerCaptureText
        if composerHasImages {
            errorMessage = nil
            if let persistenceError = hooks.onCaptureComposerImages(
                text,
                composerImages,
                captureDestinationID
            ) {
                errorMessage = persistenceError
                return
            }
            filter = .all
            resetComposerDraft()
            return
        }
        guard !text.isEmpty else {
            return
        }
        if canCreateStandaloneTag {
            let name = parsedComposerQuery.tagNames[0]
            errorMessage = nil
            hooks.onCreateTag(name)
            resetComposerDraft()
            return
        }
        let capturesDespiteMatches = capturingAnyway
            && composerHasQuery
            && !parsedComposerQuery.isTagOnly
        guard canAddComposerText || capturesDespiteMatches else {
            if let folder = visibleFolders.first {
                openFolder(folder)
            } else if let item = visibleItems.first {
                select(item)
            }
            return
        }
        errorMessage = nil
        filter = .all
        hooks.onCaptureText(text, captureDestinationID)
        resetComposerDraft()
    }

    @discardableResult
    func acceptPastedImages(_ providers: [NSItemProvider]) -> Bool {
        let imageProviders = providers.filter {
            $0.hasItemConformingToTypeIdentifier(UTType.image.identifier) ||
                $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier)
        }
        guard !imageProviders.isEmpty else { return false }
        errorMessage = nil
        hooks.onPastedImageProviders(imageProviders, composerDraftID)
        return true
    }

    func appendComposerImages(_ images: [ComposerImage]) {
        guard !images.isEmpty else { return }
        composerImages.append(contentsOf: images)
        errorMessage = nil
        keyboardFocus = .composer
    }

    func appendComposerImages(_ images: [ComposerImage], toComposerDraft draftID: UUID) {
        guard draftID == composerDraftID else { return }
        appendComposerImages(images)
    }

    func showComposerPasteError(_ message: String, forComposerDraft draftID: UUID) {
        guard draftID == composerDraftID else { return }
        errorMessage = message
    }

    func removeComposerImage(id: UUID) {
        composerImages.removeAll { $0.id == id }
        keyboardFocus = .composer
    }

    func composerTextDidChange(from _: String, to _: String) {
        selectedTagSuggestionIndex = 0
        selectedComposerCommandIndex = 0
        isTagAutocompleteDismissed = false
    }

    @discardableResult
    func acceptSelectedComposerCommand() -> Bool {
        let commands = composerCommandSuggestions
        guard !commands.isEmpty else { return false }
        let index = min(selectedComposerCommandIndex, commands.count - 1)
        acceptComposerCommand(commands[index])
        return true
    }

    func acceptComposerCommand(_ command: ComposerCommand) {
        composerText = command.completion
        selectedComposerCommandIndex = 0
    }

    func moveComposerCommandSelection(by offset: Int) {
        let count = composerCommandSuggestions.count
        guard count > 0 else { return }
        selectedComposerCommandIndex = (selectedComposerCommandIndex + offset + count) % count
    }

    @discardableResult
    func acceptSelectedTagSuggestion() -> Bool {
        let suggestions = tagSuggestions
        guard !suggestions.isEmpty else { return false }
        let index = min(selectedTagSuggestionIndex, suggestions.count - 1)
        acceptTagSuggestion(suggestions[index])
        return true
    }

    func handleComposerReturn() {
        if acceptSelectedComposerCommand() { return }
        if isFolderCommandActive {
            submitComposer()
            return
        }
        if composerIsTagOnly && (canCreateStandaloneTag || exactComposerTagExists) {
            submitComposer()
            return
        }
        if !acceptSelectedTagSuggestion() {
            submitComposer()
        }
    }

    func acceptTagSuggestion(_ suggestion: TagSuggestion) {
        guard let at = composerText.lastIndex(of: "@") else { return }
        composerText.replaceSubrange(at..., with: "@\(suggestion.name) ")
        selectedTagSuggestionIndex = 0
        isTagAutocompleteDismissed = true
    }

    func moveTagSuggestionSelection(by offset: Int) {
        let count = tagSuggestions.count
        guard count > 0 else { return }
        selectedTagSuggestionIndex = (selectedTagSuggestionIndex + offset + count) % count
    }

    func dismissTagAutocomplete() {
        isTagAutocompleteDismissed = true
    }

    func search(for tag: TagSummary) {
        clearSelection()
        browseLocation = .root
        composerSearchesAllFolders = true
        filter = .all
        resetComposerDraft()
        composerText = "@\(tag.name) "
        isTagAutocompleteDismissed = true
        keyboardFocus = .composer
    }

    func renameTag(_ tag: TagSummary, to proposedName: String) {
        let name = CaptureTagParser.normalizedDisplayName(proposedName)
        guard !name.isEmpty else {
            errorMessage = "Give the tag a name."
            return
        }
        hooks.onRenameTag(tag.id, name)
    }

    func deleteTag(_ tag: TagSummary) {
        hooks.onDeleteTag(tag.id)
    }

    func totalItemCount(for tagID: UUID) -> Int {
        items.count { item in item.tags.contains { $0.id == tagID } }
    }

    func openFolder(_ folder: FolderSummary, navigatingToParent: Bool = false) {
        guard folders.contains(where: { $0.id == folder.id }) else { return }
        guard saveEditing() else { return }
        clearSelection()
        resetComposerDraft()
        errorMessage = nil
        filter = .all
        composerSearchesAllFolders = false
        isNavigatingToParent = navigatingToParent
        browseLocation = .folder(folder.id)
    }

    /// Opens a newly created folder without resetting attachment state. This keeps
    /// an in-flight paste tied to the same draft while the command text clears.
    private func openCreatedFolder(id: UUID) {
        clearSelection()
        composerText = ""
        errorMessage = nil
        filter = .all
        composerSearchesAllFolders = false
        isNavigatingToParent = false
        browseLocation = .folder(id)
        keyboardFocus = .composer
    }

    func openParent() {
        if let parent = parentFolder {
            openFolder(parent, navigatingToParent: true)
        } else {
            openRoot()
        }
    }

    func openRoot() {
        guard saveEditing() else { return }
        clearSelection()
        resetComposerDraft()
        errorMessage = nil
        filter = .all
        composerSearchesAllFolders = true
        isNavigatingToParent = true
        browseLocation = .root
    }

    /// Selects one of the six global inbox routes and reconciles all state
    /// owned by the previous route. Returning false means an active edit could
    /// not be saved, so callers can leave the user on the current page.
    @discardableResult
    func selectInboxFilter(_ newFilter: InboxFilter) -> Bool {
        guard saveEditing() else { return false }
        clearSelection()
        resetComposerDraft()
        errorMessage = nil
        filter = newFilter
        browseLocation = .root
        composerSearchesAllFolders = true
        keyboardFocus = .composer
        return true
    }

    func reconcileBrowsingLocation() {
        guard case let .folder(id) = browseLocation,
              !folders.contains(where: { $0.id == id }) else { return }
        openRoot()
    }

    func focusComposer() {
        keyboardFocus = .composer
    }

    /// Mirrors the expanded inbox disclosure state into the keyboard model.
    /// Collapsing the folder section also clears a folder row selection so the
    /// next arrow key starts from the visible item list.
    func setFolderRowsExpanded(_ isExpanded: Bool) {
        isFolderSectionExpanded = isExpanded
    }

    /// The user-configured display value for a shortcut, for labels that must
    /// not go stale when shortcuts are rebound in Settings.
    func shortcutDisplayValue(for action: Shortcut.Action) -> String {
        if let display = shortcuts.first(where: { $0.action == action })?.displayValue,
           !display.isEmpty {
            return display
        }
        return "⌃⇧N"
    }

    func beginEditing(_ item: LedgerItem) {
        guard !isScreenSharePrivacyEnabled else {
            errorMessage = "Turn off screen-share privacy to edit item content."
            return
        }
        // Attachment-only items are editable too: the draft starts empty and
        // becomes the item's caption (saveEditing allows empty text when
        // attachments exist).
        guard !item.text.isEmpty || !item.attachments.isEmpty else { return }
        selectedFolderID = nil
        selectedItemID = item.id
        keyboardFocus = .itemEditor
        errorMessage = nil
        itemEditSession = ItemEditSession(
            itemID: item.id,
            originalText: item.text,
            draft: item.text
        )
    }

    func updateEditingDraft(_ draft: String) {
        guard var session = itemEditSession else { return }
        session.draft = draft
        itemEditSession = session
    }

    @discardableResult
    func saveEditing(resumeRowFocus: Bool = true) -> Bool {
        guard let session = itemEditSession,
              let item = items.first(where: { $0.id == session.itemID }) else {
            itemEditSession = nil
            return true
        }
        guard !session.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !item.attachments.isEmpty else {
            errorMessage = ItemRepositoryError.emptyCapture.localizedDescription
            selectedItemID = session.itemID
            keyboardFocus = .itemEditor
            return false
        }

        errorMessage = nil
        if let persistenceError = hooks.onUpdateText(session.itemID, session.draft) {
            errorMessage = persistenceError
            selectedItemID = session.itemID
            keyboardFocus = .itemEditor
            return false
        }

        applyEditedText(session.draft, to: session.itemID)
        itemEditSession = nil
        if resumeRowFocus {
            selectedItemID = session.itemID
            keyboardFocus = .selectedRow
        } else if keyboardFocus == .itemEditor {
            keyboardFocus = .none
        }
        return true
    }

    func cancelEditing() {
        guard let session = itemEditSession else { return }
        itemEditSession = nil
        selectedItemID = session.itemID
        keyboardFocus = .selectedRow
        errorMessage = nil
    }

    func handleDismissalRequest(_ reason: PanelDismissalReason) {
        if surfaceState == .notification {
            handleNotificationDismissal()
            return
        }
        if surfaceState == .volume {
            closeVolumeControl()
            return
        }
        switch reason {
        case .escape:
            if itemEditSession != nil {
                cancelEditing()
            } else if !tagSuggestions.isEmpty {
                dismissTagAutocomplete()
            } else if keyboardFocus == .selectedRow,
                      selectedItemID != nil || selectedFolderID != nil {
                clearSelection()
                focusComposer()
            } else if composerHasDraft {
                clearComposerQuery()
            } else if !isAtRoot {
                openParent()
                focusComposer()
            } else {
                dismiss()
            }
        case .externalClick where itemEditSession != nil:
            if saveEditing() { dismiss() }
        case .externalClick, .automatic:
            dismiss()
        }
    }

    func select(_ item: LedgerItem) {
        guard selectedItemID != item.id else {
            clearSelection()
            return
        }
        selectedFolderID = nil
        selectedItemID = item.id
        keyboardFocus = .selectedRow
    }

    private enum LedgerKeyboardRow: Equatable {
        case folder(UUID)
        case item(UUID)
    }

    /// The rows arrow keys walk, in rendered order: folders, then pinned,
    /// then unpinned items.
    private var keyboardNavigationRows: [LedgerKeyboardRow] {
        let folders = isFolderSectionExpanded
            ? visibleFolders.map { LedgerKeyboardRow.folder($0.id) }
            : []
        return folders + (pinnedItems + unpinnedItems).map { .item($0.id) }
    }

    private var selectedKeyboardRow: LedgerKeyboardRow? {
        if let selectedFolderID { return .folder(selectedFolderID) }
        if let selectedItemID { return .item(selectedItemID) }
        return nil
    }

    private func applyKeyboardSelection(_ row: LedgerKeyboardRow) {
        switch row {
        case let .folder(id):
            selectedFolderID = id
            selectedItemID = nil
        case let .item(id):
            selectedItemID = id
            selectedFolderID = nil
        }
        keyboardFocus = .selectedRow
    }

    /// Arrow-key navigation over the visible rows in their rendered order.
    /// Moving down from the composer enters the ledger at the first row;
    /// moving up past the first row returns focus to the composer. Returns
    /// false when there is nothing to navigate.
    @discardableResult
    func moveLedgerSelection(by offset: Int) -> Bool {
        let rows = keyboardNavigationRows
        guard !rows.isEmpty else { return false }

        guard keyboardFocus == .selectedRow,
              let selectedKeyboardRow,
              let index = rows.firstIndex(of: selectedKeyboardRow) else {
            guard offset > 0 else { return false }
            applyKeyboardSelection(rows[0])
            return true
        }

        let next = index + offset
        if next < 0 {
            clearSelection()
            focusComposer()
            return true
        }
        guard next < rows.count else { return true }
        applyKeyboardSelection(rows[next])
        return true
    }

    func emptyTrash() {
        // The hook reloads the ledger synchronously, so the trash page's rows
        // leave inside this transaction rather than vanishing.
        withAnimation(ledgerRemovalAnimation) {
            hooks.onEmptyTrash()
        }
    }

    func clearCompletedTasks() {
        let targetIDs = clearableCompletedTaskIDs
        composerText = ""

        guard !targetIDs.isEmpty else {
            errorMessage = "No completed tasks to clear."
            return
        }

        errorMessage = nil
        let snapshots = items.compactMap { item -> LedgerStatusSnapshot? in
            guard targetIDs.contains(item.id) else { return nil }
            return LedgerStatusSnapshot(
                id: item.id,
                isArchived: item.isArchived,
                isTrashed: item.isTrashed,
                resultingIsArchived: item.isArchived,
                resultingIsTrashed: true
            )
        }
        for id in targetIDs { cancelCompletionHold(id) }
        withAnimation(ledgerRemovalAnimation) {
            for index in items.indices where targetIDs.contains(items[index].id) {
                items[index].isTrashed = true
            }
        }
        presentLedgerUndo(.clear(snapshots))
        if selectedItemID.map(targetIDs.contains) == true {
            clearSelection()
        }
        focusComposer()
        hooks.onClearCompletedTasks()
    }

    @discardableResult
    func performSelectedRowKeyboardCommand(_ command: LedgerRowKeyboardCommand) -> Bool {
        guard keyboardFocus == .selectedRow else { return false }

        switch command {
        case .activateSelection:
            return activateSelectedRow()
        case .editSelection:
            guard let item = selectedVisibleItem,
                  !item.text.isEmpty || !item.attachments.isEmpty else { return false }
            beginEditing(item)
            return true
        case .showActions:
            guard let item = selectedVisibleItem else { return false }
            NotificationCenter.default.post(
                name: .notchLedgerRowActionsRequested,
                object: item.id
            )
            return true
        case .moveSelectionUp:
            return moveLedgerSelection(by: -1)
        case .moveSelectionDown:
            return moveLedgerSelection(by: 1)
        case .toggleCompletion:
            if let folder = selectedVisibleFolder {
                openFolder(folder)
                focusComposer()
                return true
            }
            guard let item = selectedVisibleItem else { return false }
            toggleComplete(item)
            return true
        case .moveToTrash:
            // Deleting a folder needs its confirmation dialog; a bare delete
            // key on a selected folder is swallowed rather than destructive.
            if selectedVisibleFolder != nil { return true }
            guard let item = selectedVisibleItem else { return false }
            guard !item.isTrashed else { return true }
            let removedIndex = keyboardNavigationRows.firstIndex(of: .item(item.id))
            trash(item)
            let remainingRows = keyboardNavigationRows
            if let removedIndex, !remainingRows.isEmpty {
                // The row after the deletion slides into the same index. When
                // the last row is removed, keep navigating from its predecessor.
                applyKeyboardSelection(remainingRows[min(removedIndex, remainingRows.count - 1)])
            } else {
                focusComposer()
            }
            return true
        }
    }

    /// Activates the currently selected ledger row. Link-only captures open in
    /// the user's browser; text-backed rows enter the inline editor. Folders
    /// remain browse targets so Return is consistent across the whole feed.
    @discardableResult
    func activateSelectedRow() -> Bool {
        guard keyboardFocus == .selectedRow else { return false }
        if let folder = selectedVisibleFolder {
            openFolder(folder)
            focusComposer()
            return true
        }
        guard let item = selectedVisibleItem else { return false }
        if item.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           item.attachments.count == 1,
           item.tags.isEmpty,
           let attachment = item.attachments.first,
           attachment.kind == .link,
           let url = attachment.previewURL {
            hooks.onOpenLink(url)
            return true
        }
        guard !item.text.isEmpty || !item.attachments.isEmpty else { return false }
        beginEditing(item)
        return true
    }

    /// Replays the latest archive, trash, or clear action against the current
    /// rows. The persistence hook runs first; if it reports a failure the
    /// snapshot stays available and the optimistic state is left to the
    /// coordinator's reload path.
    @discardableResult
    func undoLastLedgerAction() -> Bool {
        guard let action = pendingLedgerUndoAction else { return false }
        if let error = hooks.onUndoLedgerAction(action) {
            errorMessage = error
            // Keep the failed recovery action on screen for retry instead of
            // letting the banner timer dismiss it underneath the error.
            setLedgerUndoBannerPaused(true)
            return false
        }
        applyUndo(action)
        dismissPendingLedgerUndo()
        errorMessage = nil
        reconcileSelectionForCurrentView()
        return true
    }

    /// Hides the undo banner without reversing the last change. The timer,
    /// the dismiss control, and hover-pause all land here.
    func dismissPendingLedgerUndo() {
        cancelLedgerUndoDismissal()
        pendingLedgerUndo = nil
    }

    /// Internal so tests can expire the banner against an injected clock
    /// instead of waiting on the real dismiss task.
    func expirePendingLedgerUndoIfNeeded() {
        guard let pendingLedgerUndo, !pendingLedgerUndo.isPaused else { return }
        guard pendingLedgerUndo.remaining(at: now()) <= 0 else { return }
        dismissPendingLedgerUndo()
    }

    func setLedgerUndoBannerPaused(_ paused: Bool) {
        guard var presentation = pendingLedgerUndo else { return }
        let date = now()

        if paused {
            guard presentation.pausedRemaining == nil else { return }
            presentation.pausedRemaining = presentation.remaining(at: date)
            pendingLedgerUndo = presentation
            cancelLedgerUndoDismissal()
            return
        }

        guard let remaining = presentation.pausedRemaining else { return }
        presentation.pausedRemaining = nil
        presentation.expiresAt = date.addingTimeInterval(remaining)
        pendingLedgerUndo = presentation
        scheduleLedgerUndoDismissal()
    }

    /// Persistence uses this after a failed optimistic operation. It is
    /// scoped to the affected IDs so an older unrelated Undo remains usable.
    func discardPendingLedgerUndo(for itemID: UUID? = nil) {
        guard let pendingLedgerUndo else { return }
        guard let itemID else {
            dismissPendingLedgerUndo()
            return
        }
        if pendingLedgerUndo.itemIDs.contains(itemID) {
            dismissPendingLedgerUndo()
        }
    }

    private func presentLedgerUndo(_ action: LedgerUndoAction) {
        cancelLedgerUndoDismissal()
        pendingLedgerUndo = LedgerUndoPresentation(
            action: action,
            expiresAt: now().addingTimeInterval(LedgerUndoPresentation.duration)
        )
        scheduleLedgerUndoDismissal()
    }

    private func scheduleLedgerUndoDismissal() {
        cancelLedgerUndoDismissal()
        guard let presentation = pendingLedgerUndo, !presentation.isPaused else { return }
        let delay = presentation.remaining(at: now())
        if delay <= 0 {
            expirePendingLedgerUndoIfNeeded()
            return
        }
        ledgerUndoDismissTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            guard self?.pendingLedgerUndo?.isPaused != true else { return }
            self?.dismissPendingLedgerUndo()
        }
    }

    private func cancelLedgerUndoDismissal() {
        ledgerUndoDismissTask?.cancel()
        ledgerUndoDismissTask = nil
    }

    private func applyUndo(_ action: LedgerUndoAction) {
        switch action {
        case let .archive(snapshot):
            guard let index = items.firstIndex(where: { $0.id == snapshot.id }),
                  items[index].isArchived == snapshot.resultingIsArchived,
                  items[index].isTrashed == snapshot.resultingIsTrashed else { return }
            items[index].isArchived = snapshot.isArchived
            items[index].isTrashed = snapshot.isTrashed
        case let .trash(snapshot):
            guard let index = items.firstIndex(where: { $0.id == snapshot.id }),
                  items[index].isTrashed == snapshot.resultingIsTrashed else { return }
            // Trash owns only the trashed bit. An archive or any other edit
            // made after the trash action must survive Undo.
            items[index].isTrashed = snapshot.isTrashed
        case let .clear(snapshots):
            for snapshot in snapshots {
                guard let index = items.firstIndex(where: { $0.id == snapshot.id }),
                      items[index].isTrashed == snapshot.resultingIsTrashed else { continue }
                items[index].isTrashed = snapshot.isTrashed
            }
        }
    }

    private var selectedVisibleFolder: FolderSummary? {
        guard isFolderSectionExpanded, let selectedFolderID else { return nil }
        return visibleFolders.first { $0.id == selectedFolderID }
    }

    private var selectedVisibleItem: LedgerItem? {
        guard let selectedItemID else { return nil }
        return visibleItems.first { $0.id == selectedItemID }
    }

    func showCaptureFeedback(
        for item: LedgerItem,
        feedback: CaptureFeedback,
        destination: String = "Inbox"
    ) {
        errorMessage = nil
        switch feedback {
        case .stayExpanded:
            confirmation = nil
            surfaceState = .expanded
        case .transientConfirmation:
            confirmation = Confirmation(
                itemID: item.id,
                title: item.title,
                destination: destination,
                expiresAt: now().addingTimeInterval(Confirmation.duration)
            )
            surfaceState = .confirmation
        }
    }

    func showConfirmation(for item: LedgerItem, destination: String = "Inbox") {
        showCaptureFeedback(for: item, feedback: .transientConfirmation, destination: destination)
    }

    func undoConfirmation() {
        if let error = hooks.onUndoCapture(confirmation?.itemID) {
            errorMessage = error
            // Keep the failed recovery action available for retry instead of
            // letting the confirmation timer dismiss it underneath the error.
            setConfirmationPaused(true)
            return
        }
        errorMessage = nil
        confirmation = nil
        dismiss()
    }

    func setConfirmationPaused(_ paused: Bool) {
        guard var confirmation else { return }
        let date = now()

        if paused {
            guard confirmation.pausedRemaining == nil else { return }
            confirmation.pausedRemaining = confirmation.remaining(at: date)
        } else {
            guard let remaining = confirmation.pausedRemaining else { return }
            confirmation.pausedRemaining = nil
            confirmation.expiresAt = date.addingTimeInterval(remaining)
        }

        let remaining = confirmation.remaining(at: date)
        self.confirmation = confirmation
        hooks.onConfirmationPauseChanged(paused, remaining)
    }

    func toggleComplete(_ item: LedgerItem) {
        let willComplete = !item.isCompleted
        let animation = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            ? NotchMotion.reducedMotion
            : (willComplete ? NotchMotion.completion : NotchMotion.completionReopen)

        // Undo during the hold is a clean cancel: the row never moved, so its
        // visuals just retract in place within this transaction.
        if !willComplete { cancelCompletionHold(item.id) }

        withAnimation(animation) {
            mutateItem(item.id) {
                $0.isCompleted.toggle()
                $0.completedAt = $0.isCompleted ? .now : nil
            }
            if willComplete { completionHoldIDs.insert(item.id) }
        }
        hooks.onToggleComplete(item.id)

        if willComplete { scheduleCompletionHoldRelease(item.id) }
    }

    private func scheduleCompletionHoldRelease(_ id: UUID) {
        completionHoldTasks[id]?.cancel()
        completionHoldTasks[id] = Task { [weak self] in
            try? await Task.sleep(for: .seconds(NotchMotion.completionHoldDuration))
            guard !Task.isCancelled else { return }
            self?.releaseCompletionHold(id)
        }
    }

    /// Internal rather than private so tests can drive the release
    /// deterministically instead of awaiting the hold timer.
    func releaseCompletionHold(_ id: UUID) {
        completionHoldTasks[id]?.cancel()
        completionHoldTasks[id] = nil
        guard completionHoldIDs.contains(id) else { return }
        let staysVisible = items.first { $0.id == id }
            .map { matchesFilter($0, ignoringCompletionHold: true) } ?? false
        let animation = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            ? NotchMotion.reducedMotion
            : (staysVisible ? NotchMotion.completionSettle : NotchMotion.completionExit)
        withAnimation(animation) {
            _ = completionHoldIDs.remove(id)
        }
    }

    private func cancelCompletionHold(_ id: UUID) {
        completionHoldTasks[id]?.cancel()
        completionHoldTasks[id] = nil
        completionHoldIDs.remove(id)
    }

    private func flushCompletionHolds() {
        for task in completionHoldTasks.values { task.cancel() }
        completionHoldTasks.removeAll()
        completionHoldIDs.removeAll()
    }

    func togglePin(_ item: LedgerItem) {
        let destinationPinned = !item.isPinned
        let topOrder = (items
            .filter { $0.isPinned == destinationPinned && $0.folderID == item.folderID }
            .compactMap(\.sortOrder)
            .min() ?? 0) - 1
        mutateItem(item.id) {
            $0.isPinned = destinationPinned
            $0.sortOrder = topOrder
        }
        hooks.onTogglePin(item.id)
    }

    @discardableResult
    func reorder(
        itemID: UUID,
        relativeTo targetID: UUID?,
        placement: ReorderPlacement,
        destinationPinned: Bool
    ) -> Bool {
        guard let dragged = items.first(where: { $0.id == itemID }) else { return false }
        guard canReorderVisibleItems else { return false }
        let sourcePinned = dragged.isPinned
        guard targetID != itemID else { return false }
        if let targetID,
           items.first(where: { $0.id == targetID })?.folderID != dragged.folderID {
            return false
        }

        var destination = items
            .filter {
                $0.folderID == dragged.folderID && $0.isPinned == destinationPinned && $0.id != itemID
            }
            .sorted(by: itemComesBefore)

        let insertionIndex: Int
        if let targetID,
           let targetIndex = destination.firstIndex(where: { $0.id == targetID }) {
            insertionIndex = targetIndex + (placement == .after ? 1 : 0)
        } else {
            insertionIndex = placement == .before ? 0 : destination.endIndex
        }

        var moved = dragged
        moved.isPinned = destinationPinned
        destination.insert(moved, at: insertionIndex)

        let affectedPinnedStates = sourcePinned == destinationPinned
            ? [destinationPinned]
            : [sourcePinned, destinationPinned]
        var assignments: [ItemOrderAssignment] = []
        for pinnedState in affectedPinnedStates {
            let ordered = pinnedState == destinationPinned
                ? destination
                : items
                    .filter {
                        $0.folderID == dragged.folderID && $0.isPinned == pinnedState && $0.id != itemID
                    }
                    .sorted(by: itemComesBefore)
            assignments.append(contentsOf: ordered.enumerated().map { index, item in
                ItemOrderAssignment(id: item.id, isPinned: pinnedState, sortOrder: index)
            })
        }

        let changed = assignments.contains { assignment in
            guard let item = items.first(where: { $0.id == assignment.id }) else { return true }
            return item.isPinned != assignment.isPinned || item.sortOrder != assignment.sortOrder
        }
        guard changed else { return false }

        let assignmentByID = Dictionary(uniqueKeysWithValues: assignments.map { ($0.id, $0) })
        for index in items.indices {
            guard let assignment = assignmentByID[items[index].id] else { continue }
            items[index].isPinned = assignment.isPinned
            items[index].sortOrder = assignment.sortOrder
        }
        hooks.onReorder(assignments)
        return true
    }

    func moveUp(_ item: LedgerItem) {
        let group = visibleItems.filter { $0.isPinned == item.isPinned }
        guard let index = group.firstIndex(where: { $0.id == item.id }), index > 0 else { return }
        _ = reorder(
            itemID: item.id,
            relativeTo: group[index - 1].id,
            placement: .before,
            destinationPinned: item.isPinned
        )
    }

    func moveDown(_ item: LedgerItem) {
        let group = visibleItems.filter { $0.isPinned == item.isPinned }
        guard let index = group.firstIndex(where: { $0.id == item.id }), index < group.count - 1 else { return }
        _ = reorder(
            itemID: item.id,
            relativeTo: group[index + 1].id,
            placement: .after,
            destinationPinned: item.isPinned
        )
    }

    func canMoveUp(_ item: LedgerItem) -> Bool {
        visibleItems.filter { $0.isPinned == item.isPinned }.first?.id != item.id
    }

    func canMoveDown(_ item: LedgerItem) -> Bool {
        visibleItems.filter { $0.isPinned == item.isPinned }.last?.id != item.id
    }

    /// Folder ordering is local to the current parent.
    var canReorderFolders: Bool {
        filter == .all && !composerHasQuery && !isComposerCommandMode
    }

    @discardableResult
    func reorderFolder(
        folderID: UUID,
        relativeTo targetID: UUID,
        placement: ReorderPlacement
    ) -> Bool {
        guard canReorderFolders, folderID != targetID else { return false }
        var ordered = folders.filter { $0.parentID == currentFolder?.id }.sorted {
            if $0.sortOrder != $1.sortOrder { return $0.sortOrder < $1.sortOrder }
            return $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
        guard let sourceIndex = ordered.firstIndex(where: { $0.id == folderID }),
              let originalTargetIndex = ordered.firstIndex(where: { $0.id == targetID }) else { return false }

        let dragged = ordered.remove(at: sourceIndex)
        let targetIndex = originalTargetIndex > sourceIndex ? originalTargetIndex - 1 : originalTargetIndex
        ordered.insert(dragged, at: targetIndex + (placement == .after ? 1 : 0))

        let assignments = ordered.enumerated().map { index, folder in
            FolderOrderAssignment(id: folder.id, sortOrder: index)
        }
        guard assignments.contains(where: { assignment in
            folders.first(where: { $0.id == assignment.id })?.sortOrder != assignment.sortOrder
        }) else { return false }

        let orderByID = Dictionary(uniqueKeysWithValues: assignments.map { ($0.id, $0.sortOrder) })
        for index in folders.indices {
            if let order = orderByID[folders[index].id] { folders[index].sortOrder = order }
        }
        hooks.onReorderFolders(assignments)
        return true
    }

    func archive(_ item: LedgerItem) {
        guard let current = items.first(where: { $0.id == item.id }) else { return }
        let snapshot = LedgerStatusSnapshot(
            id: current.id,
            isArchived: current.isArchived,
            isTrashed: current.isTrashed,
            resultingIsArchived: true,
            resultingIsTrashed: false
        )
        guard current.isArchived != snapshot.resultingIsArchived
                || current.isTrashed != snapshot.resultingIsTrashed else { return }
        withAnimation(ledgerRemovalAnimation) {
            cancelCompletionHold(item.id)
            mutateItem(item.id) {
                $0.isArchived = true
                $0.isTrashed = false
            }
        }
        clearSelection()
        presentLedgerUndo(.archive(snapshot))
        // Publish the pending operation before the persistence hook. A failed
        // coordinator save can reload and discard this snapshot in its catch
        // path; assigning it afterwards would falsely advertise Undo.
        hooks.onArchive(item.id)
    }

    func setDueDate(_ date: Date?, for item: LedgerItem) {
        mutateItem(item.id) {
            $0.kind = .task
            $0.dueDate = date
        }
        hooks.onSetDueDate(item.id, date)
    }

    func updateShortcut(_ action: Shortcut.Action, displayValue: String) {
        guard let index = shortcuts.firstIndex(where: { $0.action == action }) else { return }
        shortcuts[index].displayValue = displayValue
    }

    func move(_ item: LedgerItem, to folderID: UUID?) {
        guard item.folderID != folderID else { return }
        let destinationName = folderID.flatMap { id in folders.first(where: { $0.id == id })?.name }
        let topOrder = (items
            .filter { $0.folderID == folderID && $0.isPinned == item.isPinned }
            .compactMap(\.sortOrder)
            .min() ?? 0) - 1
        withAnimation(ledgerRemovalAnimation) {
            mutateItem(item.id) {
                $0.folderID = folderID
                $0.folderName = destinationName
                $0.sortOrder = topOrder
            }
        }
        clearSelection()
        hooks.onMove(item.id, folderID)
    }

    @discardableResult
    func createFolder() -> Bool {
        createFolder(named: newFolderName)
    }

    @discardableResult
    func createFolder(named proposedName: String) -> Bool {
        createFolderAndReturnID(named: proposedName) != nil
    }

    private func createFolderAndReturnID(named proposedName: String) -> UUID? {
        let name = proposedName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else {
            errorMessage = "Give the folder a name."
            return nil
        }
        let parentID = currentFolder?.id
        guard !folders.contains(where: {
            $0.parentID == parentID && $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame
        }) else {
            errorMessage = "That folder already exists."
            return nil
        }
        errorMessage = nil
        guard let folderID = hooks.onCreateFolder(name, parentID) else {
            if errorMessage == nil {
                errorMessage = "Could not create the folder."
            }
            return nil
        }
        // The coordinator reloads synchronously. Keep test and alternate hook
        // implementations coherent if they return an ID before updating folders.
        if !folders.contains(where: { $0.id == folderID }) {
            let nextOrder = (folders.filter { $0.parentID == parentID }.map(\.sortOrder).max() ?? -1) + 1
            folders.append(FolderSummary(id: folderID, name: name, sortOrder: nextOrder, parentID: parentID))
        }
        newFolderName = ""
        return folderID
    }

    @discardableResult
    func renameFolder(_ folder: FolderSummary, to proposedName: String) -> Bool {
        let name = proposedName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else {
            errorMessage = "Give the folder a name."
            return false
        }
        guard !folders.contains(where: {
            $0.id != folder.id && $0.parentID == folder.parentID
                && $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame
        }) else {
            errorMessage = "That folder already exists."
            return false
        }
        if let error = hooks.onRenameFolder(folder.id, name) {
            errorMessage = error
            return false
        }
        if let index = folders.firstIndex(where: { $0.id == folder.id }) {
            folders[index].name = name
        }
        for index in items.indices where items[index].folderID == folder.id {
            items[index].folderName = name
        }
        errorMessage = nil
        return true
    }

    @discardableResult
    func moveFolder(_ folder: FolderSummary, to parentID: UUID?) -> Bool {
        guard let folder = folders.first(where: { $0.id == folder.id }) else { return false }
        guard folder.parentID != parentID else { return true }
        if let parentID {
            guard folders.contains(where: { $0.id == parentID }) else {
                errorMessage = ItemRepositoryError.listNotFound(parentID).localizedDescription
                return false
            }
            guard parentID != folder.id, !descendantFolderIDs(of: folder.id).contains(parentID) else {
                errorMessage = ItemRepositoryError.invalidFolderMove.localizedDescription
                return false
            }
        }
        guard !folders.contains(where: {
            $0.id != folder.id && $0.parentID == parentID
                && $0.name.localizedCaseInsensitiveCompare(folder.name) == .orderedSame
        }) else {
            errorMessage = "That folder already exists."
            return false
        }
        if let error = hooks.onMoveFolder(folder.id, parentID) {
            errorMessage = error
            return false
        }
        let nextOrder = (folders.filter { $0.id != folder.id && $0.parentID == parentID }
            .map(\.sortOrder).max() ?? -1) + 1
        if let index = folders.firstIndex(where: { $0.id == folder.id }) {
            folders[index].parentID = parentID
            folders[index].sortOrder = nextOrder
        }
        clearSelection()
        errorMessage = nil
        return true
    }

    @discardableResult
    func deleteFolder(_ folder: FolderSummary) -> Bool {
        let wasCurrentFolder = currentFolder?.id == folder.id
        let parent = folders.first { $0.id == folder.parentID }
        if let error = hooks.onDeleteFolder(folder.id) {
            errorMessage = error
            return false
        }
        // Production hooks reload synchronously; also support hooks that leave projection updates to us.
        if folders.contains(where: { $0.id == folder.id }) {
            for isPinned in [true, false] {
                let contained = items.filter { $0.folderID == folder.id && $0.isPinned == isPinned }
                    .sorted(by: itemComesBefore)
                let destinationTop = (items.filter { $0.folderID == parent?.id && $0.isPinned == isPinned }
                    .compactMap(\.sortOrder).min() ?? 0) - 1
                for (offset, item) in contained.enumerated() {
                    mutateItem(item.id) {
                        $0.folderID = parent?.id
                        $0.folderName = parent?.name
                        $0.sortOrder = destinationTop - contained.count + offset
                    }
                }
            }
            let children = folders.filter { $0.parentID == folder.id }.sorted {
                if $0.sortOrder != $1.sortOrder { return $0.sortOrder < $1.sortOrder }
                return $0.id.uuidString < $1.id.uuidString
            }
            let siblings = folders.filter { $0.id != folder.id && $0.parentID == parent?.id }
            var names = siblings.map(\.name)
            let nextOrder = (siblings.map(\.sortOrder).max() ?? -1) + 1
            for (offset, child) in children.enumerated() {
                let name = FolderNamePolicy.availableName(child.name, among: names)
                names.append(name)
                if let index = folders.firstIndex(where: { $0.id == child.id }) {
                    folders[index].parentID = parent?.id
                    folders[index].name = name
                    folders[index].sortOrder = nextOrder + offset
                }
                for index in items.indices where items[index].folderID == child.id {
                    items[index].folderName = name
                }
            }
            folders.removeAll { $0.id == folder.id }
        }
        if wasCurrentFolder {
            if let parent { openFolder(parent, navigatingToParent: true) } else { openRoot() }
        }
        errorMessage = nil
        return true
    }

    func totalItemCount(in folderID: UUID) -> Int {
        items.count { $0.folderID == folderID }
    }

    func matchingItemCount(in folderID: UUID) -> Int {
        items.count { $0.folderID == folderID && matchesFilter($0) }
    }

    func trash(_ item: LedgerItem) {
        guard let current = items.first(where: { $0.id == item.id }), !current.isTrashed else { return }
        let snapshot = LedgerStatusSnapshot(
            id: current.id,
            isArchived: current.isArchived,
            isTrashed: current.isTrashed,
            resultingIsArchived: current.isArchived,
            resultingIsTrashed: true
        )
        withAnimation(ledgerRemovalAnimation) {
            cancelCompletionHold(item.id)
            mutateItem(item.id) { $0.isTrashed = true }
        }
        clearSelection()
        presentLedgerUndo(.trash(snapshot))
        // See archive(_:): failure recovery needs to be able to consume the
        // snapshot while the persistence callback is still on the stack.
        hooks.onTrash(item.id)
    }

    func restore(_ item: LedgerItem) {
        guard items.contains(where: { $0.id == item.id }) else { return }
        withAnimation(ledgerRemovalAnimation) {
            mutateItem(item.id) {
                $0.isArchived = false
                $0.isTrashed = false
            }
        }
        discardPendingLedgerUndo(for: item.id)
        hooks.onRestore(item.id)
        reconcileSelectionForCurrentView()
    }

    func deletePermanently(_ item: LedgerItem) {
        withAnimation(ledgerRemovalAnimation) {
            cancelCompletionHold(item.id)
            items.removeAll { $0.id == item.id }
        }
        discardPendingLedgerUndo(for: item.id)
        clearSelection()
        hooks.onDeletePermanently(item.id)
    }

    /// Removals share one motion so a row leaving for any non-completion reason
    /// (trash, archive, move, restore) dissolves while the list closes the gap.
    private var ledgerRemovalAnimation: Animation {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            ? NotchMotion.reducedMotion
            : NotchMotion.ledgerRemoval
    }

    func beginDrop() {
        if surfaceState == .expanded { surfaceState = .drop }
    }

    func endDrop() {
        if surfaceState == .drop { surfaceState = .expanded }
    }

    func acceptDrop(_ providers: [NSItemProvider]) -> Bool {
        guard !providers.isEmpty else { return false }
        hooks.onDroppedProviders(providers)
        endDrop()
        return true
    }

    var hasLiveActivity: Bool {
        nowPlaying != nil
    }

    var idleSurfaceState: SurfaceState {
        hasLiveActivity ? .collapsedActivity : .collapsed
    }

    var collapsedActivityContent: CollapsedActivityContent? {
        nowPlaying.map(CollapsedActivityContent.musicOnly)
    }

    var isNowPlayingRecovering: Bool { nowPlayingPresentation?.isRecovery == true }

    func mediaConnectionState(for source: NowPlayingSource) -> NowPlayingConnectionState {
        mediaConnectionStates[source] ?? .notRunning
    }

    func musicPlayPause() { hooks.onMusicPlayPause() }
    func musicNext() { hooks.onMusicNext() }
    func musicPrevious() { hooks.onMusicPrevious() }
    func musicSeek(to position: TimeInterval) { hooks.onMusicSeek(position) }
    func reconnectMedia(_ source: NowPlayingSource) { hooks.onReconnectMedia(source) }
    func openMediaAutomationSettings() { hooks.onOpenMediaAutomationSettings() }

    func startStudioLightPairing() { hooks.onStartStudioLightPairing() }
    func cancelStudioLightPairing() { hooks.onCancelStudioLightPairing() }
    func pairStudioLight(_ device: StudioLightDevice) {
        hooks.onPairStudioLight(device.id)
    }
    func retryStudioLight() { hooks.onRetryStudioLight() }
    func forgetStudioLight() { hooks.onForgetStudioLight() }
    func refreshStudioLight() { hooks.onRefreshStudioLight() }
    func refreshModelUsage(_ provider: ModelUsageProvider) { hooks.onRefreshModelUsage(provider) }
    func setStudioLightPower(_ isOn: Bool) {
        hooks.onSetStudioLightPower(isOn)
    }
    func setStudioLightBrightness(_ brightness: Double, final: Bool) {
        hooks.onSetStudioLightBrightness(brightness, final)
    }
    func setStudioLightColorTemperature(_ colorTemperature: Int, final: Bool) {
        hooks.onSetStudioLightColorTemperature(colorTemperature, final)
    }
    func openBluetoothSettings() { hooks.onOpenBluetoothSettings() }

    func refreshAudioOutputs() { hooks.onRefreshAudioOutputs() }
    func selectAudioOutput(_ target: AudioOutputTarget) {
        hooks.onSelectAudioOutput(target)
    }
    func setOutputVolume(_ volume: Double) {
        let clamped = min(1, max(0, volume))
        audioOutputState.volume.value = clamped
        hooks.onSetOutputVolume(clamped)
    }
    func setOutputMuted(_ isMuted: Bool) {
        audioOutputState.volume.isMuted = isMuted
        hooks.onSetOutputMuted(isMuted)
    }
    func openVolumeControl() {
        guard [.collapsed, .collapsedActivity].contains(surfaceState) else { return }
        surfaceState = .volume
    }
    func closeVolumeControl() {
        guard surfaceState == .volume else { return }
        surfaceState = isIdlePillHidden ? .dormant : idleSurfaceState
    }

    private var normalizedComposerText: String {
        composerText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Removes the one-character query escape before feeding text into the
    /// normal tag/search parser. The stored capture therefore contains `/foo`,
    /// while a command such as `/folder` remains untouched and is handled by
    /// `submitComposer` above.
    private var composerSearchText: String {
        guard isEscapedSlashQuery else { return normalizedComposerText }
        return String(normalizedComposerText.dropFirst())
    }

    private var composerCaptureText: String {
        composerSearchText
    }

    private var parsedComposerQuery: ParsedTagText {
        guard !isFolderCommandActive, !isClearCommandActive, !isComposerCommandMode else {
            return CaptureTagParser.parse("")
        }
        let source = composerSearchText
        if let cachedParsedQuery, cachedParsedQuery.source == source {
            return cachedParsedQuery.parsed
        }
        let parsed = CaptureTagParser.parse(source)
        cachedParsedQuery = (source, parsed)
        return parsed
    }

    private func matchesQuery(_ item: LedgerItem, query: ParsedTagText) -> Bool {
        let textMatches = query.text.isEmpty ||
            item.searchableText.localizedCaseInsensitiveContains(query.text) ||
            item.attachments.contains {
                $0.name.localizedCaseInsensitiveContains(query.text) ||
                    ($0.subtitle?.localizedCaseInsensitiveContains(query.text) ?? false) ||
                    ($0.previewURL?.absoluteString.localizedCaseInsensitiveContains(query.text) ?? false)
            }
        guard textMatches else { return false }
        guard !query.tagNames.isEmpty else { return true }
        let requested = Set(query.tagNames.map(CaptureTagParser.normalize))
        return item.tags.contains { requested.contains(CaptureTagParser.normalize($0.name)) }
    }

    private func filteredItemCount(for tagID: UUID) -> Int {
        items.count { item in
            matchesFilter(item) && item.tags.contains { $0.id == tagID }
        }
    }

    private func matchesBrowseLocation(_ item: LedgerItem) -> Bool {
        switch browseLocation {
        case .root:
            // Every non-Inbox filter is global, so a task or recovery item in
            // a folder must still appear when that route is selected. Plain
            // Inbox browsing keeps folders collapsed until the user searches.
            if filter != .all { return true }
            if composerHasQuery && composerSearchesAllFolders { return true }
            return item.folderID == nil
        case let .folder(id):
            if composerHasQuery && composerSearchesAllFolders { return true }
            return item.folderID == id
        }
    }

    private func matchesFilter(_ item: LedgerItem) -> Bool {
        matchesFilter(item, ignoringCompletionHold: false)
    }

    private func matchesFilter(_ item: LedgerItem, ignoringCompletionHold: Bool) -> Bool {
        // A held item stays on completion-excluding pages until the completion
        // choreography releases it; the release itself asks where the item
        // truly belongs by ignoring the hold.
        let heldOpen = !ignoringCompletionHold && completionHoldIDs.contains(item.id)
        return switch filter {
        case .all:
            !item.isArchived && !item.isTrashed && (
                !item.isCompleted || item.completedAt.map {
                    CompletionVisibility.remainsOnMainPage(completedAt: $0)
                } == true
            )
        case .tasks:
            item.kind == .task && !item.isArchived && !item.isTrashed
                && (!item.isCompleted || heldOpen)
        case .due:
            item.dueDate != nil && !item.isArchived && !item.isTrashed
                && (!item.isCompleted || heldOpen)
        case .completed:
            item.kind == .task && item.isCompleted && !item.isTrashed
        case .archive:
            item.isArchived && !item.isTrashed
        case .trash:
            item.isTrashed
        }
    }

    private func activityDate(for item: LedgerItem) -> Date {
        // Freeze the sort key while the completion hold is active so the row
        // doesn't jump position until the choreography releases it.
        if completionHoldIDs.contains(item.id) { return item.createdAt }
        return item.completedAt ?? item.createdAt
    }

    private func itemComesBefore(_ lhs: LedgerItem, _ rhs: LedgerItem) -> Bool {
        switch (lhs.sortOrder, rhs.sortOrder) {
        case let (left?, right?) where left != right:
            return left < right
        case (nil, _?):
            return true
        case (_?, nil):
            return false
        default:
            let leftDate = activityDate(for: lhs)
            let rightDate = activityDate(for: rhs)
            if leftDate != rightDate { return leftDate > rightDate }
            return lhs.id.uuidString < rhs.id.uuidString
        }
    }

    private func mutateItem(_ id: UUID, mutation: (inout LedgerItem) -> Void) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        mutation(&items[index])
    }

    private var clearableCompletedTaskIDs: Set<UUID> {
        Set(items.lazy.filter {
            $0.kind == .task && $0.isCompleted && !$0.isTrashed
        }.map(\.id))
    }

    private func applyEditedText(_ text: String, to itemID: UUID) {
        guard let itemIndex = items.firstIndex(where: { $0.id == itemID }) else { return }
        let parsed = CaptureTagParser.parse(text)
        var resolvedTags: [TagSummary] = []

        for proposedName in parsed.tagNames {
            let normalized = CaptureTagParser.normalize(proposedName)
            if let existing = tags.first(where: { CaptureTagParser.normalize($0.name) == normalized }) {
                resolvedTags.append(existing)
            } else {
                let created = TagSummary(name: CaptureTagParser.normalizedDisplayName(proposedName))
                tags.append(created)
                resolvedTags.append(created)
            }
        }

        let lines = text
            .split(whereSeparator: \Character.isNewline)
            .map(String.init)
            .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        let attachments = items[itemIndex].attachments
        let title = lines.first?.trimmingCharacters(in: .whitespacesAndNewlines)
            ?? attachments.first?.name
            ?? "Untitled capture"

        items[itemIndex].text = text
        items[itemIndex].title = title
        items[itemIndex].detail = lines.dropFirst().joined(separator: "\n")
        items[itemIndex].tags = resolvedTags
        items[itemIndex].searchableText = CaptureTagParser.removingTagMentions(
            in: text,
            matching: resolvedTags.map(\.name)
        )
    }

    private func clearSelection() {
        selectedItemID = nil
        selectedFolderID = nil
        keyboardFocus = .none
    }

    /// Filter and persistence updates can remove the selected row between two
    /// render passes. Keep the keyboard state attached to a row that still
    /// exists, or return focus to the composer when the route has no target.
    private func reconcileSelectionForCurrentView() {
        guard selectedItemID != nil || selectedFolderID != nil else { return }
        if let selectedFolderID {
            guard isFolderSectionExpanded,
                  visibleFolders.contains(where: { $0.id == selectedFolderID }) else {
                self.selectedFolderID = nil
                if keyboardFocus == .selectedRow { keyboardFocus = .composer }
                return
            }
            selectedItemID = nil
            return
        }
        if let selectedItemID {
            guard visibleItems.contains(where: { $0.id == selectedItemID }) else {
                self.selectedItemID = nil
                if keyboardFocus == .selectedRow { keyboardFocus = .composer }
                return
            }
            selectedFolderID = nil
        }
    }

    private func clearComposerQuery() {
        clearSelection()
        resetComposerDraft()
        errorMessage = nil
        keyboardFocus = .composer
    }

    private func resetComposerDraft() {
        composerText = ""
        composerImages = []
        composerDraftID = UUID()
        selectedTagSuggestionIndex = 0
        selectedComposerCommandIndex = 0
        isTagAutocompleteDismissed = false
    }
}

extension AppViewModel {
    static var preview: AppViewModel {
        let calendar = Calendar.current
        let today = Date.now
        let thumbnailURL = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent("Design/reference-thumbnail.png")
        let projectsFolder = FolderSummary(name: "Projects", sortOrder: 0)
        let lipeTag = TagSummary(name: "Lipe", colorSeed: 0.02)
        let launchTag = TagSummary(name: "Launch", colorSeed: 0.34)
        let ideasTag = TagSummary(name: "Ideas", colorSeed: 0.70)
        let friendlyFollowUp = LedgerItem(
            title: "Friendly follow-up",
            detail: "Hey! Just checking in on this. Let me know if you need anything from me.",
            text: "Friendly follow-up\nHey! Just checking in on this. Let me know if you need anything from me.",
            createdAt: today.addingTimeInterval(-420)
        )
        let reviewChecklist = LedgerItem(
            title: "PR review checklist",
            detail: "- [ ] Tests pass\n- [ ] Lint clean\n- [ ] Docs updated",
            text: "PR review checklist\n- [ ] Tests pass\n- [ ] Lint clean\n- [ ] Docs updated",
            createdAt: today.addingTimeInterval(-520)
        )
        let apiDocs = LedgerItem(
            title: "OpenAI API docs",
            text: "",
            createdAt: today.addingTimeInterval(-620),
            attachments: [
                LedgerAttachment(
                    kind: .link,
                    name: "OpenAI API docs",
                    previewURL: URL(string: "https://platform.openai.com/docs")
                )
            ]
        )
        let pinned = LedgerItem(
            title: "Review launch notes",
            detail: "Selected from Safari",
            createdAt: calendar.date(bySettingHour: 10, minute: 32, second: 0, of: today) ?? today,
            isPinned: true,
            tags: [lipeTag, launchTag]
        )
        let selectedTask = LedgerItem(
            kind: .task,
            title: "Book studio time @Lipe",
            createdAt: calendar.date(bySettingHour: 9, minute: 42, second: 0, of: today) ?? today,
            dueDate: today,
            tags: [lipeTag]
        )
        let model = AppViewModel(
            surfaceState: .expanded,
            items: [
                friendlyFollowUp,
                reviewChecklist,
                apiDocs,
            ] + [
                pinned,
                LedgerItem(
                    title: "Projects capture flow",
                    detail: "Folder organization pass",
                    folderID: projectsFolder.id,
                    folderName: projectsFolder.name,
                    sortOrder: 0
                ),
                LedgerItem(
                    title: "IMG_2147.jpg",
                    text: "",
                    createdAt: calendar.date(bySettingHour: 9, minute: 36, second: 0, of: today) ?? today,
                    attachments: [
                        LedgerAttachment(
                            kind: .image,
                            name: "IMG_2147.jpg",
                            subtitle: "1.2 MB",
                            previewURL: thumbnailURL
                        )
                    ]
                ),
                LedgerItem(
                    title: "cal.com/studio",
                    text: "",
                    createdAt: calendar.date(bySettingHour: 9, minute: 28, second: 0, of: today) ?? today,
                    attachments: [
                        LedgerAttachment(
                            kind: .link,
                            name: "cal.com/studio",
                            previewURL: URL(string: "https://cal.com/studio")
                        )
                    ]
                ),
                selectedTask
            ],
            folders: [projectsFolder],
            tags: [lipeTag, launchTag, ideasTag],
            nowPlaying: NowPlayingSnapshot(
                source: .spotify,
                trackKey: "preview-night-drive",
                title: "Night Drive",
                artist: "Cannons",
                album: "Fever Dream",
                duration: 214,
                isPlaying: true,
                position: 82,
                positionAnchor: .now,
                artworkURL: nil
            ),
            nowPlayingArtwork: NSImage(contentsOf: thumbnailURL),
            audioOutputState: .preview,
            modelUsageState: .preview
        )
        model.nowPlayingWaveform = MusicWaveformLevels(values: [0.22, 0.78, 0.46, 0.9, 0.58])
        if let compactSizeArgument = CommandLine.arguments.first(where: {
            $0.hasPrefix("--preview-compact-size=")
        }) {
            let value = String(compactSizeArgument.dropFirst("--preview-compact-size=".count))
            model.compactPresentationSize = CompactPresentationSize.fromStoredValue(value)
        }
        model.selectedItemID = selectedTask.id
        if CommandLine.arguments.contains("--preview-music-paused"),
           var snapshot = model.nowPlaying {
            snapshot.isPlaying = false
            snapshot.positionAnchor = .now
            model.nowPlaying = snapshot
        }
        if CommandLine.arguments.contains("--preview-music-recovery"),
           let snapshot = model.nowPlaying {
            model.nowPlayingPresentation = NowPlayingPresentation(
                source: snapshot.source,
                state: .disconnected,
                snapshot: snapshot.frozen()
            )
        }
        if CommandLine.arguments.contains("--preview-volume-muted") {
            model.audioOutputState.volume.isMuted = true
        }
        if CommandLine.arguments.contains("--preview-volume-unsupported") {
            model.audioOutputState.volume = AudioVolumeViewState(
                value: nil,
                isMuted: false,
                canSetVolume: false,
                canSetMute: false,
                deviceName: AudioOutputTarget.headphones.systemDeviceName
            )
        }
        if CommandLine.arguments.contains("--preview-completed-item"),
           let index = model.items.firstIndex(where: { $0.id == selectedTask.id }) {
            model.items[index].isCompleted = true
            model.items[index].completedAt = .now
        }
        if CommandLine.arguments.contains("--preview-nested-folders") {
            let research = FolderSummary(name: "Research", parentID: projectsFolder.id)
            let drafts = FolderSummary(name: "Drafts", parentID: research.id)
            model.folders += [research, drafts]
            model.items.append(LedgerItem(title: "Review the first draft", folderID: drafts.id, folderName: drafts.name))
            model.isFolderSectionExpanded = true
        }
        if CommandLine.arguments.contains("--preview-empty-search") {
            model.composerText = "No matching capture"
        } else if CommandLine.arguments.contains("--preview-folder-search") {
            model.composerText = "Projects"
        } else if CommandLine.arguments.contains("--preview-folder") {
            model.openFolder(projectsFolder)
        }
        return model
    }
}
