import AppKit
import MdrKit

/// 탭을 어디에 둘지 정하는 한 곳입니다. 탭은 macOS 기본 창 탭(`NSWindow` tabbing)을 씁니다.
///
/// - 새 문서는 늘 지금 창의 새 탭으로, 지금 탭 바로 오른쪽에 엽니다. 창이 없으면 새 창입니다.
/// - 자동화 실행은 앱이 활성 상태가 아닐 수 있어서 key 창이 없습니다. 그래서 "지금 창"은 key 창에만 기대지 않고,
///   마지막으로 보여 주거나 고른 탭을 따로 기억해 정합니다.
final class TabRouter {
    static let shared = TabRouter()
    static let tabbingIdentifier = "kim.two.mdr.reader"

    /// 새 탭을 붙일 자리입니다.
    struct Placement {
        weak var host: NSWindow?
        var ordering: NSWindow.OrderingMode = .above
        /// 새 탭이 자리를 잡으면 닫을 자리 표시 창(⌘T의 빈 탭, 시작 화면)
        weak var replaces: TabPlaceholder?
        /// 문서 안 링크로 연 탭인지. 그러면 `host`가 그 탭을 연 탭입니다(⌘[로 돌아갈 곳).
        var isFromLink = false
    }

    /// 아직 창이 뜨지 않은 문서의 자리(문서 키 → 자리). 로컬 파일은 백그라운드에서 읽은 뒤에 창이 뜹니다.
    private var pending: [String: Placement] = [:]
    /// 창마다 마지막으로 앞에 온 순번(클수록 최근)
    private var activations: [ObjectIdentifier: Int] = [:]
    private var activationCounter = 0
    private var recentWindows: [WeakWindow] = []
    /// 열어 둔 빈 탭들(창이 닫힐 때까지 붙잡아 둡니다)
    private var blankTabs: [BlankTabWindowController] = []
    /// 닫은 탭(⌘⇧T로 다시 엽니다). 마지막 것이 가장 최근입니다.
    private var closedTabs: [ClosedTab] = []

    struct WeakWindow { weak var window: NSWindow? }

    struct ClosedTab {
        var source: DocumentSource
        /// 닫을 때 탭 묶음 안에서의 순번과, 그 묶음에 남은 창들
        var index: Int
        var siblings: [WeakWindow]
    }

    // MARK: Current window

    static func isTabWindow(_ window: NSWindow?) -> Bool {
        window?.windowController is ReaderWindowController || window?.windowController is BlankTabWindowController
            || window?.windowController is StartWindowController
    }

    /// 창이 앞에 왔습니다(key가 됐거나, 탭을 골랐거나, 새로 떴습니다).
    func touch(_ window: NSWindow) {
        activationCounter += 1
        activations[ObjectIdentifier(window)] = activationCounter
        recentWindows.removeAll { $0.window == nil || $0.window === window }
        recentWindows.append(WeakWindow(window: window))
    }

    func activation(of window: NSWindow) -> Int {
        activations[ObjectIdentifier(window)] ?? 0
    }

    /// 지금 사용자가 보고 있는 탭입니다. key 창 → main 창 → 마지막으로 앞에 온 탭 순으로 찾습니다.
    var currentWindow: NSWindow? {
        if let key = NSApp.keyWindow, Self.isTabWindow(key) { return key }
        if let main = NSApp.mainWindow, Self.isTabWindow(main) { return main }
        for entry in recentWindows.reversed() {
            guard let window = entry.window, Self.isTabWindow(window), window.isVisible || window.tabGroup != nil else { continue }
            // 이 창이 속한 탭 묶음에서 지금 골라져 있는 탭
            if let selected = window.tabGroup?.selectedWindow, Self.isTabWindow(selected) { return selected }
            if window.isVisible { return window }
        }
        return nil
    }

    var currentReader: ReaderWindowController? {
        currentWindow?.windowController as? ReaderWindowController
    }

    /// 탭을 고르고 앞으로 가져옵니다.
    func select(_ window: NSWindow) {
        window.tabGroup?.selectedWindow = window
        window.makeKeyAndOrderFront(nil)
        touch(window)
    }

    /// ⌘1~⌘8은 그 번호의 탭, ⌘9는 마지막 탭입니다. 그런 탭이 없으면 소리만 냅니다.
    func selectTab(number: Int) {
        guard let current = currentWindow else { NSSound.beep(); return }
        let windows = current.tabGroup?.windows ?? [current]
        let target = number >= 9 ? windows.last : (windows.indices.contains(number - 1) ? windows[number - 1] : nil)
        guard let target else { NSSound.beep(); return }
        select(target)
    }

    /// 다음(`offset` 1)이나 이전(-1) 탭으로 갑니다. 끝에서는 반대쪽 끝으로 돕니다.
    func selectAdjacentTab(_ offset: Int) {
        guard let current = currentWindow, let windows = current.tabGroup?.windows, windows.count > 1,
              let index = windows.firstIndex(of: current) else { NSSound.beep(); return }
        select(windows[(index + offset + windows.count) % windows.count])
    }

    // MARK: Placement

    static func key(for source: DocumentSource) -> String {
        switch source {
        case .file(let url): return "file:" + url.standardizedFileURL.resolvingSymlinksInPath().path
        case .remote(let location): return "remote:" + location.url.absoluteString
        }
    }

    /// 곧 열릴 문서의 자리를 정해 둡니다.
    func expect(_ source: DocumentSource, at placement: Placement) {
        pending[Self.key(for: source)] = placement
    }

    func forget(_ source: DocumentSource) {
        pending.removeValue(forKey: Self.key(for: source))
    }

    /// 새 문서 창을 처음 띄우기 직전에 부릅니다. 정해 둔 자리가 있으면 거기에, 없으면 지금 탭 오른쪽에 붙입니다.
    /// 시작 화면이 떠 있으면 어느 길로 열었든(시작 화면, ⌘O, Finder, `mdr` 명령, `mdr://` 링크) 그 자리에 들어가고
    /// 시작 화면은 닫힙니다. 정해 둔 자리를 돌려줍니다.
    @discardableResult
    func place(_ window: NSWindow, for source: DocumentSource?) -> Placement? {
        window.tabbingIdentifier = Self.tabbingIdentifier
        let placement = source.flatMap { pending.removeValue(forKey: Self.key(for: $0)) }
        if let host = placement?.host ?? currentWindow, host !== window, host.tabGroup?.windows.contains(window) != true {
            host.addTabbedWindow(window, ordered: placement?.ordering ?? .above)
        }
        placement?.replaces?.placeholderWasReplaced()
        StartScreen.shared.documentDidArrive()
        touch(window)
        return placement
    }

    // MARK: Closed tabs

    /// 닫히기 직전 탭의 자리(묶음 안 순번과 남을 창들)입니다. `windowWillClose` 때는 창이 이미 묶음에서 빠져 있어
    /// 순번을 알 수 없으므로(2026-12-02 확인), 닫기를 묻는 때(`windowShouldClose`)에 미리 재 둡니다.
    struct TabSlot {
        var index: Int
        var siblings: [WeakWindow]
    }

    static func slot(of window: NSWindow) -> TabSlot {
        let windows = window.tabGroup?.windows ?? [window]
        let index = windows.firstIndex(of: window) ?? windows.count
        return TabSlot(index: index, siblings: windows.filter { $0 !== window }.map { WeakWindow(window: $0) })
    }

    func recordClosed(_ source: DocumentSource, slot: TabSlot) {
        closedTabs.append(ClosedTab(source: source, index: slot.index, siblings: slot.siblings))
        if closedTabs.count > 30 { closedTabs.removeFirst() }
    }

    var canReopenClosedTab: Bool { !closedTabs.isEmpty }

    /// 마지막으로 닫은 탭을 다시 엽니다. 그 탭이 있던 묶음이 남아 있으면 원래 순번 자리에 엽니다.
    /// 로컬 문서는 경로로, 원격 문서는 원래 링크로 엽니다(링크가 만료됐으면 문서 창이 그 안내를 보여 줍니다).
    func reopenClosedTab() {
        guard let closed = closedTabs.popLast() else { NSSound.beep(); return }
        let siblings = closed.siblings.compactMap(\.window).filter { $0.isVisible || $0.tabGroup != nil }
        var placement = Placement()
        if let anchor = siblings.first {
            let windows = anchor.tabGroup?.windows ?? siblings
            if closed.index == 0, let first = windows.first {
                placement.host = first
                placement.ordering = .below
            } else if let previous = windows[safe: min(closed.index, windows.count) - 1] {
                placement.host = previous
            }
        }
        DocumentOpener.open(closed.source, at: placement)
    }

    // MARK: New tab (⌘T)

    /// 빈 탭을 지금 탭 오른쪽에 열고 런처를 띄웁니다. 런처를 닫으면 빈 탭도 닫힙니다.
    func openBlankTab() {
        // 런처가 이미 떠 있으면 먼저 닫습니다(그 런처의 빈 탭도 닫히고, 떠나온 탭으로 돌아갑니다).
        Launcher.shared.dismiss()
        let origin = currentWindow
        let blank = BlankTabWindowController(frameLike: origin)
        blankTabs.append(blank)
        guard let window = blank.window else { return }
        if let origin {
            origin.addTabbedWindow(window, ordered: .above)
        }
        blank.showWindow(nil)
        select(window)
        // 빈 탭에서 띄운 런처의 "지금 문서"는 떠나온 탭의 문서입니다.
        let context = (origin?.windowController as? ReaderWindowController) ?? (origin?.windowController as? BlankTabWindowController)?.origin
        blank.origin = context
        Launcher.shared.show(host: window, context: context, blankTab: blank)
    }

    func blankTabDidClose(_ blank: BlankTabWindowController) {
        blankTabs.removeAll { $0 === blank }
    }
}

extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}

/// 문서 탭이 들어오면 닫히는 자리 표시 창입니다(⌘T의 빈 탭, 시작 화면).
protocol TabPlaceholder: AnyObject {
    /// 이 자리에 문서 탭이 들어왔습니다(이미 열려 있던 문서의 탭으로 간 경우도 포함).
    func placeholderWasReplaced()
    /// 이 자리에 열려던 문서를 열지 못했습니다.
    func placeholderOpenFailed()
}

/// ⌘T가 여는 빈 탭입니다. 문서가 없고, 런처를 닫거나 문서를 고르면 닫힙니다.
final class BlankTabWindowController: NSWindowController, NSWindowDelegate, NSToolbarDelegate, TabPlaceholder {
    /// 이 빈 탭을 열기 전에 보던 문서 탭
    weak var origin: ReaderWindowController?
    private let split = NSSplitViewController()

    init(frameLike reference: NSWindow?) {
        let size = reference?.frame.size ?? Automation.shared.windowSize ?? NSSize(width: 1040, height: 760)
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: true
        )
        super.init(window: window)
        window.title = "새 탭"
        window.isRestorable = false
        window.isReleasedWhenClosed = false
        window.tabbingMode = .preferred
        window.tabbingIdentifier = TabRouter.tabbingIdentifier
        window.titlebarAppearsTransparent = true
        // 문서 탭과 제목 막대 높이가 같도록 빈 도구 막대를 둡니다. 탭을 오갈 때 본문이 위아래로 튀지 않습니다.
        let toolbar = NSToolbar(identifier: "BlankTabToolbar")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        window.toolbar = toolbar
        window.toolbarStyle = .unified
        // 문서 탭과 같은 자리에 빈 사이드바를 둡니다. 사이드바가 없으면 탭 막대가 창 전체 폭으로 펼쳐져, 탭을 오갈 때 옆으로 튑니다.
        let content = NSViewController()
        content.view = NSView()
        content.view.wantsLayer = true
        let palette = StyleStore.shared.resolvedStyle(script: .hangul, appearance: NSApp.effectiveAppearance).palette
        content.view.layer?.backgroundColor = palette.background.cgColor
        let sidebar = NSViewController()
        sidebar.view = NSView()
        let sidebarItem = NSSplitViewItem(sidebarWithViewController: sidebar)
        sidebarItem.minimumThickness = 180
        sidebarItem.maximumThickness = 360
        sidebarItem.preferredThicknessFraction = 0.22
        sidebarItem.canCollapse = true
        let contentItem = NSSplitViewItem(viewController: content)
        contentItem.minimumThickness = 320
        split.addSplitViewItem(sidebarItem)
        split.addSplitViewItem(contentItem)
        split.splitView.autosaveName = Automation.shared.isActive ? nil : "ReaderSplit"
        window.contentViewController = split
        if let reader = reference?.windowController as? ReaderWindowController {
            sidebarItem.isCollapsed = reader.isSidebarCollapsed
        } else if let visible = Automation.shared.sidebarVisible {
            sidebarItem.isCollapsed = !visible
        }
        window.delegate = self
        if let reference {
            window.setFrame(reference.frame, display: false)
        } else if Automation.shared.isActive {
            window.setFrameOrigin(NSPoint(x: 80, y: 20))
        } else {
            window.center()
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func windowDidBecomeKey(_ notification: Notification) {
        if let window { TabRouter.shared.touch(window) }
    }

    func windowWillClose(_ notification: Notification) {
        Launcher.shared.hostWillClose(window)
        TabRouter.shared.blankTabDidClose(self)
    }

    func placeholderWasReplaced() {
        close()
    }

    /// 열지 못했으면 빈 탭을 닫고 떠나온 탭으로 돌아갑니다.
    func placeholderOpenFailed() {
        let back = origin?.window
        close()
        if let back { TabRouter.shared.select(back) }
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.toggleSidebar, .sidebarTrackingSeparator, .flexibleSpace]
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar)
    }
}
