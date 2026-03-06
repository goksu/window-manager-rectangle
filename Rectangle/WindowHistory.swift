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

    private var storedLayouts = StoredLayoutMemory()
    private var screenChangeObserver: NSObjectProtocol?
    private var pendingSnapshot: DispatchWorkItem?
    private var pendingRestore: DispatchWorkItem?
    private var restoringLayout = false

    var layoutMemoryEnabled: Bool {
        Defaults.windowLayoutMemory.enabled != false
    }

    var hasSavedLayouts: Bool {
        !storedLayouts.profiles.isEmpty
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

        let profileKey = screenProfileKey(for: screens)
        guard let storedProfile = storedLayouts.profiles[profileKey], !storedProfile.windows.isEmpty else {
            return
        }

        let windowReferences = buildWindowReferences(from: AccessibilityElement.getAllWindowElements())
        guard !windowReferences.isEmpty else { return }

        var titleGroups = Dictionary(grouping: windowReferences, by: { $0.titleGroupKey })
        for (key, group) in titleGroups {
            titleGroups[key] = group.sorted(by: { $0.windowId < $1.windowId })
        }

        var appGroups = Dictionary(grouping: windowReferences, by: { $0.bundleId })
        for (key, group) in appGroups {
            appGroups[key] = group.sorted(by: { $0.windowId < $1.windowId })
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
            matchedWindowIds.insert(matchedReference.windowId)

            let targetScreen = screensByKey[storedWindow.screenKey] ?? NSScreen.main ?? screens.first
            guard let targetScreen else { continue }

            let visibleFrame = targetScreen.adjustedVisibleFrame()
            guard visibleFrame.width > 0, visibleFrame.height > 0 else { continue }

            let restoredRect = storedWindow.normalizedRect.denormalized(in: visibleFrame)
            guard isValidFrame(restoredRect) else { continue }

            if matchedReference.element.frame != restoredRect {
                matchedReference.element.setFrame(restoredRect)
            }
        }
    }

    private func handleScreenParametersDidChange() {
        guard layoutMemoryEnabled else { return }

        pendingRestore?.cancel()

        let restoreWorkItem = DispatchWorkItem { [weak self] in
            self?.restoreLayoutForCurrentProfileIfNeeded()
        }
        pendingRestore = restoreWorkItem

        DispatchQueue.main.asyncAfter(deadline: .now() + restoreDebounceSeconds, execute: restoreWorkItem)
    }

    private func captureLayoutSnapshot() {
        guard layoutMemoryEnabled, !restoringLayout else { return }

        let screens = NSScreen.screens
        guard !screens.isEmpty else { return }

        let profileKey = screenProfileKey(for: screens)
        let windowReferences = buildWindowReferences(from: AccessibilityElement.getAllWindowElements())
        guard !windowReferences.isEmpty else { return }

        let titleIndexesByWindowId = makeGroupIndexMap(
            references: windowReferences,
            groupingBy: { $0.titleGroupKey }
        )

        let appIndexesByWindowId = makeGroupIndexMap(
            references: windowReferences,
            groupingBy: { $0.bundleId }
        )

        var storedWindows = [StoredWindow]()
        storedWindows.reserveCapacity(windowReferences.count)

        for reference in windowReferences {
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

        storedLayouts.profiles[profileKey] = StoredProfile(windows: storedWindows, updatedAt: Date())
        persistStoredLayouts()
    }

    private func buildWindowReferences(from windowElements: [AccessibilityElement]) -> [WindowReference] {
        windowElements.compactMap { windowElement in
            guard shouldIncludeForLayoutMemory(windowElement),
                  let windowId = windowElement.windowId,
                  let bundleId = windowElement.bundleIdentifier else {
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

    private func shouldIncludeForLayoutMemory(_ windowElement: AccessibilityElement) -> Bool {
        guard let windowId = windowElement.windowId,
              windowElement.isWindow == true,
              windowElement.isSheet != true,
              windowElement.isFullScreen != true,
              windowElement.isMinimized != true,
              windowElement.isHidden != true,
              windowElement.isSystemDialog != true else {
            return false
        }

        if Defaults.todo.userEnabled, TodoManager.isTodoWindow(windowId) {
            return false
        }

        let frame = windowElement.frame
        return isValidFrame(frame)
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
    var version: Int = 1
    var profiles: [String: StoredProfile] = [:]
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
