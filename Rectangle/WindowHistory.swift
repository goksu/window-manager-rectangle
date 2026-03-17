//
//  WindowHistory.swift
//  Rectangle
//
//  Created by Ryan Hanson on 9/6/19.
//  Copyright © 2019 Ryan Hanson. All rights reserved.
//

import Cocoa

class WindowHistory {

    var restoreRects = Dictionary<CGWindowID, CGRect>() // the last window frame that the user positioned

    var lastRectangleActions = Dictionary<CGWindowID, RectangleAction>() // the last window frame that this app positioned

    private let storageKey = "windowLayoutMemoryData"
    private let screenDetection = ScreenDetection()
    private let snapshotDebounceSeconds = 0.75
    private let restoreDebounceSeconds = 1.0
    private let secondaryRestoreDebounceSeconds = 2.25
    private let excludedBundleIdsForLayoutMemory: Set<String> = ["com.apple.loginwindow"]

    private var storedLayouts = StoredLayoutMemory()
    private var screenChangeObserver: NSObjectProtocol?
    private var pendingSnapshot: DispatchWorkItem?
    private var pendingRestore: DispatchWorkItem?
    private var pendingSecondaryRestore: DispatchWorkItem?
    private var restoringLayout = false

    var layoutMemoryEnabled: Bool {
        Defaults.windowLayoutMemory.enabled != false
    }

    var hasSavedLayouts: Bool {
        !storedLayouts.profiles.isEmpty || !storedLayouts.appFallbacks.isEmpty
    }

    init() {
        loadStoredLayouts()
    }

    deinit {
        if let screenChangeObserver {
            NotificationCenter.default.removeObserver(screenChangeObserver)
        }
    }

    func startLayoutMemoryObservation() {
        guard screenChangeObserver == nil else { return }
        screenChangeObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.handleScreenParametersDidChange()
        }
    }

    func setLayoutMemoryEnabled(_ enabled: Bool) {
        Defaults.windowLayoutMemory.enabled = enabled

        if enabled {
            restoreLayoutForCurrentProfileIfNeeded()
            scheduleLayoutSnapshot()
        } else {
            clearPendingWorkItems()
        }
    }

    func resetSavedLayouts() {
        clearPendingWorkItems()
        storedLayouts = StoredLayoutMemory()
        UserDefaults.standard.removeObject(forKey: storageKey)
    }

    func scheduleLayoutSnapshot() {
        guard layoutMemoryEnabled, !restoringLayout else { return }

        pendingSnapshot?.cancel()

        let snapshotWorkItem = DispatchWorkItem { [weak self] in
            self?.captureLayoutSnapshot()
        }
        pendingSnapshot = snapshotWorkItem

        DispatchQueue.main.asyncAfter(deadline: .now() + snapshotDebounceSeconds, execute: snapshotWorkItem)
    }

    func restoreLayoutForCurrentProfileIfNeeded() {
        guard layoutMemoryEnabled, !restoringLayout else { return }

        let screens = NSScreen.screens
        guard !screens.isEmpty else { return }

        let windowReferences = buildWindowReferences(from: AccessibilityElement.getAllWindowElements())
        guard !windowReferences.isEmpty else { return }

        let storedProfile = bestStoredProfile(for: screens)

        var titleGroups = [String: [WindowReference]]()
        var appGroups = [String: [WindowReference]]()
        if let storedProfile, !storedProfile.windows.isEmpty {
            titleGroups = Dictionary(grouping: windowReferences, by: { $0.titleGroupKey })
            for (key, group) in titleGroups {
                titleGroups[key] = group.sorted(by: { $0.windowId < $1.windowId })
            }

            appGroups = Dictionary(grouping: windowReferences, by: { $0.bundleId })
            for (key, group) in appGroups {
                appGroups[key] = group.sorted(by: { $0.windowId < $1.windowId })
            }
        }

        var screensByKey = [String: NSScreen]()
        for screen in screens {
            let key = screenKey(for: screen)
            if screensByKey[key] == nil {
                screensByKey[key] = screen
            }
        }

        restoringLayout = true
        defer {
            restoringLayout = false
            scheduleLayoutSnapshot()
        }

        var matchedWindowIds = Set<CGWindowID>()

        if let storedProfile, !storedProfile.windows.isEmpty {
            for storedWindow in storedProfile.windows {
                let titleGroupKey = WindowReference.titleGroupKey(bundleId: storedWindow.bundleId, title: storedWindow.title)

                var matchedReference = reference(
                    at: storedWindow.titleGroupIndex,
                    in: titleGroups[titleGroupKey],
                    excluding: matchedWindowIds
                )

                if matchedReference == nil {
                    matchedReference = reference(
                        at: storedWindow.appGroupIndex,
                        in: appGroups[storedWindow.bundleId],
                        excluding: matchedWindowIds
                    )
                }

                guard let matchedReference else { continue }

                let detectedScreen = screenDetection.detectScreens(using: matchedReference.element)?.currentScreen
                let targetScreen = screensByKey[storedWindow.screenKey] ?? detectedScreen ?? NSScreen.main ?? screens.first
                guard let targetScreen,
                      let restoredRect = restoredRect(normalizedRect: storedWindow.normalizedRect, in: targetScreen) else {
                    continue
                }

                matchedWindowIds.insert(matchedReference.windowId)
                if matchedReference.element.frame != restoredRect {
                    matchedReference.element.setFrame(restoredRect)
                }
            }
        }

        restoreUnmatchedWindowsFromAppFallback(windowReferences: windowReferences, matchedWindowIds: matchedWindowIds)
    }

    private func handleScreenParametersDidChange() {
        guard layoutMemoryEnabled else { return }

        pendingSnapshot?.cancel()
        pendingRestore?.cancel()
        pendingSecondaryRestore?.cancel()

        let restoreWorkItem = DispatchWorkItem { [weak self] in
            self?.restoreLayoutForCurrentProfileIfNeeded()
        }
        pendingRestore = restoreWorkItem

        DispatchQueue.main.asyncAfter(deadline: .now() + restoreDebounceSeconds, execute: restoreWorkItem)

        let secondaryRestoreWorkItem = DispatchWorkItem { [weak self] in
            self?.restoreLayoutForCurrentProfileIfNeeded()
        }
        pendingSecondaryRestore = secondaryRestoreWorkItem

        DispatchQueue.main.asyncAfter(deadline: .now() + secondaryRestoreDebounceSeconds, execute: secondaryRestoreWorkItem)
    }

    private func captureLayoutSnapshot() {
        guard layoutMemoryEnabled, !restoringLayout else { return }

        let screens = NSScreen.screens
        guard !screens.isEmpty else { return }

        let profileKey = screenProfileKey(for: screens)
        let windowReferences = buildWindowReferences(from: AccessibilityElement.getAllWindowElements())
        guard !windowReferences.isEmpty else { return }
        let sortedWindowReferences = windowReferences.sorted(by: { $0.windowId < $1.windowId })

        let now = Date()
        let existingWindows = storedLayouts.profiles[profileKey]?.windows ?? []
        let existingWindowsByIdentity = Dictionary(uniqueKeysWithValues: existingWindows.map { (windowIdentityKey(for: $0), $0) })

        let titleIndexesByWindowId = makeGroupIndexMap(
            references: sortedWindowReferences,
            groupingBy: { $0.titleGroupKey }
        )

        let appIndexesByWindowId = makeGroupIndexMap(
            references: sortedWindowReferences,
            groupingBy: { $0.bundleId }
        )

        var storedWindows = [StoredWindow]()
        storedWindows.reserveCapacity(sortedWindowReferences.count)
        var changedAppFallbacks = [String: StoredAppFallback]()
        var initialAppFallbacks = [String: StoredAppFallback]()

        for reference in sortedWindowReferences {
            guard let currentScreen = screenDetection.detectScreens(using: reference.element)?.currentScreen else {
                continue
            }

            let currentFrame = reference.element.frame
            let visibleFrame = currentScreen.adjustedVisibleFrame()

            guard isValidFrame(currentFrame),
                  let normalizedRect = NormalizedRect(windowRect: currentFrame, visibleFrame: visibleFrame),
                  let titleGroupIndex = titleIndexesByWindowId[reference.windowId],
                  let appGroupIndex = appIndexesByWindowId[reference.windowId] else {
                continue
            }

            storedWindows.append(
                StoredWindow(
                    bundleId: reference.bundleId,
                    title: reference.title,
                    titleGroupIndex: titleGroupIndex,
                    appGroupIndex: appGroupIndex,
                    screenKey: screenKey(for: currentScreen),
                    normalizedRect: normalizedRect
                )
            )

            guard let storedWindow = storedWindows.last else { continue }

            let fallback = StoredAppFallback(
                title: reference.title,
                titleGroupIndex: titleGroupIndex,
                appGroupIndex: appGroupIndex,
                normalizedRect: normalizedRect,
                updatedAt: now
            )

            if hasMeaningfulLayoutChange(
                previous: existingWindowsByIdentity[windowIdentityKey(for: storedWindow)],
                current: storedWindow
            ) {
                changedAppFallbacks[reference.bundleId] = fallback
            }

            if storedLayouts.appFallbacks[reference.bundleId] == nil {
                initialAppFallbacks[reference.bundleId] = fallback
            }
        }

        guard !storedWindows.isEmpty else { return }

        storedWindows.sort { lhs, rhs in
            if lhs.bundleId != rhs.bundleId {
                return lhs.bundleId < rhs.bundleId
            }
            if lhs.title ?? "" != rhs.title ?? "" {
                return lhs.title ?? "" < rhs.title ?? ""
            }
            return lhs.titleGroupIndex < rhs.titleGroupIndex
        }

        storedLayouts.profiles[profileKey] = StoredProfile(windows: storedWindows, updatedAt: now)

        for (bundleId, fallback) in changedAppFallbacks {
            storedLayouts.appFallbacks[bundleId] = fallback
        }

        for (bundleId, fallback) in initialAppFallbacks where storedLayouts.appFallbacks[bundleId] == nil {
            storedLayouts.appFallbacks[bundleId] = fallback
        }

        persistStoredLayouts()
    }

    private func buildWindowReferences(from windowElements: [AccessibilityElement]) -> [WindowReference] {
        windowElements.compactMap { windowElement in
            guard let windowId = windowElement.windowId,
                  let bundleId = windowElement.bundleIdentifier,
                  shouldIncludeForLayoutMemory(windowElement, windowId: windowId, bundleId: bundleId) else {
                return nil
            }

            return WindowReference(
                element: windowElement,
                windowId: windowId,
                bundleId: bundleId,
                title: windowElement.title
            )
        }
    }

    private func shouldIncludeForLayoutMemory(_ windowElement: AccessibilityElement, windowId: CGWindowID, bundleId: String) -> Bool {
        guard windowElement.isWindow == true,
              windowElement.isSheet != true,
              windowElement.isFullScreen != true,
              windowElement.isMinimized != true,
              windowElement.isHidden != true,
              windowElement.isSystemDialog != true else {
            return false
        }

        if excludedBundleIdsForLayoutMemory.contains(bundleId) {
            return false
        }

        if Defaults.todo.userEnabled, TodoManager.isTodoWindow(windowId) {
            return false
        }

        let frame = windowElement.frame
        return isValidFrame(frame)
    }

    private func restoreUnmatchedWindowsFromAppFallback(windowReferences: [WindowReference], matchedWindowIds: Set<CGWindowID>) {
        guard !storedLayouts.appFallbacks.isEmpty else { return }

        for reference in windowReferences where !matchedWindowIds.contains(reference.windowId) {
            guard let appFallback = storedLayouts.appFallbacks[reference.bundleId],
                  let targetScreen = screenDetection.detectScreens(using: reference.element)?.currentScreen,
                  let fallbackRect = restoredRect(normalizedRect: appFallback.normalizedRect, in: targetScreen) else {
                continue
            }

            if reference.element.frame != fallbackRect {
                reference.element.setFrame(fallbackRect)
            }
        }
    }

    private func bestStoredProfile(for screens: [NSScreen]) -> StoredProfile? {
        let exactProfileKey = screenProfileKey(for: screens)
        if let exactProfile = storedLayouts.profiles[exactProfileKey], !exactProfile.windows.isEmpty {
            return exactProfile
        }

        return nearestStoredProfile(for: screens)
    }

    private func nearestStoredProfile(for screens: [NSScreen]) -> StoredProfile? {
        let targetSizes = screens.map { CGSize(width: $0.frame.width, height: $0.frame.height) }
        let targetScreenCount = targetSizes.count
        let targetTotalArea = targetSizes.reduce(0.0) { total, size in
            total + (Double(size.width) * Double(size.height))
        }

        guard targetScreenCount > 0, targetTotalArea > 0 else { return nil }

        var bestMatch: (score: Double, profile: StoredProfile)?

        for (profileKey, profile) in storedLayouts.profiles {
            guard !profile.windows.isEmpty else { continue }

            let storedSizes = screenSizes(fromProfileKey: profileKey)
            guard storedSizes.count == targetScreenCount else { continue }

            let storedTotalArea = storedSizes.reduce(0.0) { total, size in
                total + (Double(size.width) * Double(size.height))
            }
            let score = abs(storedTotalArea - targetTotalArea) / targetTotalArea

            if let bestMatch {
                if score > bestMatch.score {
                    continue
                }

                if score == bestMatch.score, profile.updatedAt <= bestMatch.profile.updatedAt {
                    continue
                }
            }

            bestMatch = (score, profile)
        }

        return bestMatch?.profile
    }

    private func screenSizes(fromProfileKey profileKey: String) -> [CGSize] {
        profileKey
            .split(separator: "|")
            .compactMap { screenSize(fromScreenKey: String($0)) }
    }

    private func screenSize(fromScreenKey screenKey: String) -> CGSize? {
        guard let dimensions = screenKey.split(separator: ":").last else {
            return nil
        }

        let components = dimensions.split(separator: "x")
        guard components.count == 2,
              let width = Double(components[0]),
              let height = Double(components[1]),
              width > 0,
              height > 0 else {
            return nil
        }

        return CGSize(width: width, height: height)
    }

    private func restoredRect(normalizedRect: NormalizedRect, in targetScreen: NSScreen) -> CGRect? {
        let visibleFrame = targetScreen.adjustedVisibleFrame()
        guard visibleFrame.width > 0, visibleFrame.height > 0 else { return nil }

        let candidateRect = normalizedRect.denormalized(in: visibleFrame)
        return sanitizedRect(candidateRect, in: visibleFrame)
    }

    private func sanitizedRect(_ rect: CGRect, in visibleFrame: CGRect) -> CGRect? {
        guard isValidFrame(rect), isValidFrame(visibleFrame) else { return nil }

        var sanitized = rect
        let minWidth = max(1, Defaults.minimumWindowWidth.cgFloat)
        let minHeight = max(1, Defaults.minimumWindowHeight.cgFloat)

        sanitized.size.width = min(max(sanitized.size.width, minWidth), visibleFrame.width)
        sanitized.size.height = min(max(sanitized.size.height, minHeight), visibleFrame.height)

        let maxX = visibleFrame.maxX - sanitized.size.width
        let maxY = visibleFrame.maxY - sanitized.size.height

        sanitized.origin.x = min(max(sanitized.origin.x, visibleFrame.minX), maxX)
        sanitized.origin.y = min(max(sanitized.origin.y, visibleFrame.minY), maxY)

        return sanitized
    }

    private func hasMeaningfulLayoutChange(previous: StoredWindow?, current: StoredWindow) -> Bool {
        guard let previous else { return true }

        if previous.screenKey != current.screenKey {
            return true
        }

        return !previous.normalizedRect.approximatelyEqual(to: current.normalizedRect)
    }

    private func windowIdentityKey(for storedWindow: StoredWindow) -> String {
        "\(storedWindow.bundleId)||\(storedWindow.title ?? "")||\(storedWindow.titleGroupIndex)||\(storedWindow.appGroupIndex)"
    }

    private func reference(at index: Int, in group: [WindowReference]?, excluding matchedWindowIds: Set<CGWindowID>) -> WindowReference? {
        guard let group else { return nil }

        let unmatched = group.filter { !matchedWindowIds.contains($0.windowId) }
        guard !unmatched.isEmpty else { return nil }

        let boundedIndex = min(max(index, 0), unmatched.count - 1)
        return unmatched[boundedIndex]
    }

    private func makeGroupIndexMap(references: [WindowReference], groupingBy keyer: (WindowReference) -> String) -> [CGWindowID: Int] {
        var indexMap = [CGWindowID: Int]()

        let groups = Dictionary(grouping: references, by: keyer)
        for group in groups.values {
            let sortedGroup = group.sorted { $0.windowId < $1.windowId }
            for (index, reference) in sortedGroup.enumerated() {
                indexMap[reference.windowId] = index
            }
        }

        return indexMap
    }

    private func screenProfileKey(for screens: [NSScreen]) -> String {
        screens
            .map { screenKey(for: $0) }
            .sorted()
            .joined(separator: "|")
    }

    private func screenKey(for screen: NSScreen) -> String {
        let screenNumberKey = NSDeviceDescriptionKey("NSScreenNumber")
        let displayId = (screen.deviceDescription[screenNumberKey] as? NSNumber)?.uint32Value ?? 0
        let frame = screen.frame

        if displayId > 0 {
            return "\(displayId):\(Int(frame.width))x\(Int(frame.height))"
        }

        return "unknown:\(Int(frame.origin.x))x\(Int(frame.origin.y)):\(Int(frame.width))x\(Int(frame.height))"
    }

    private func isValidFrame(_ frame: CGRect) -> Bool {
        !frame.isNull && !frame.isInfinite && frame.width > 0 && frame.height > 0
    }

    private func clearPendingWorkItems() {
        pendingSnapshot?.cancel()
        pendingRestore?.cancel()
        pendingSecondaryRestore?.cancel()
    }

    private func loadStoredLayouts() {
        guard let data = UserDefaults.standard.data(forKey: storageKey),
              let decoded = try? JSONDecoder().decode(StoredLayoutMemory.self, from: data) else {
            storedLayouts = StoredLayoutMemory()
            return
        }

        storedLayouts = decoded
    }

    private func persistStoredLayouts() {
        guard let data = try? JSONEncoder().encode(storedLayouts) else { return }
        UserDefaults.standard.set(data, forKey: storageKey)
    }
}

private struct StoredLayoutMemory: Codable {
    var version: Int = 2
    var profiles: [String: StoredProfile] = [:]
    var appFallbacks: [String: StoredAppFallback] = [:]

    enum CodingKeys: String, CodingKey {
        case version
        case profiles
        case appFallbacks
    }

    init(version: Int = 2, profiles: [String: StoredProfile] = [:], appFallbacks: [String: StoredAppFallback] = [:]) {
        self.version = version
        self.profiles = profiles
        self.appFallbacks = appFallbacks
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        version = try container.decodeIfPresent(Int.self, forKey: .version) ?? 1
        profiles = try container.decodeIfPresent([String: StoredProfile].self, forKey: .profiles) ?? [:]
        appFallbacks = try container.decodeIfPresent([String: StoredAppFallback].self, forKey: .appFallbacks) ?? [:]
    }
}

private struct StoredProfile: Codable {
    let windows: [StoredWindow]
    let updatedAt: Date
}

private struct StoredWindow: Codable {
    let bundleId: String
    let title: String?
    let titleGroupIndex: Int
    let appGroupIndex: Int
    let screenKey: String
    let normalizedRect: NormalizedRect
}

private struct StoredAppFallback: Codable {
    let title: String?
    let titleGroupIndex: Int
    let appGroupIndex: Int
    let normalizedRect: NormalizedRect
    let updatedAt: Date
}

private struct NormalizedRect: Codable {
    let x: Double
    let y: Double
    let width: Double
    let height: Double

    init?(windowRect: CGRect, visibleFrame: CGRect) {
        guard visibleFrame.width > 0, visibleFrame.height > 0 else {
            return nil
        }

        x = Double((windowRect.minX - visibleFrame.minX) / visibleFrame.width)
        y = Double((windowRect.minY - visibleFrame.minY) / visibleFrame.height)
        width = Double(windowRect.width / visibleFrame.width)
        height = Double(windowRect.height / visibleFrame.height)
    }

    func denormalized(in visibleFrame: CGRect) -> CGRect {
        CGRect(
            x: visibleFrame.minX + CGFloat(x) * visibleFrame.width,
            y: visibleFrame.minY + CGFloat(y) * visibleFrame.height,
            width: CGFloat(width) * visibleFrame.width,
            height: CGFloat(height) * visibleFrame.height
        )
    }

    func approximatelyEqual(to other: NormalizedRect, epsilon: Double = 0.001) -> Bool {
        abs(x - other.x) <= epsilon
            && abs(y - other.y) <= epsilon
            && abs(width - other.width) <= epsilon
            && abs(height - other.height) <= epsilon
    }
}

private struct WindowReference {
    let element: AccessibilityElement
    let windowId: CGWindowID
    let bundleId: String
    let title: String?

    var titleGroupKey: String {
        Self.titleGroupKey(bundleId: bundleId, title: title)
    }

    static func titleGroupKey(bundleId: String, title: String?) -> String {
        "\(bundleId)||\(title ?? "")"
    }
}
