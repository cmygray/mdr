import AppKit
import MdrKit

/// 런처(빠른 전환, ⌘⇧P)입니다. 창 위쪽에 떠 있는 입력창에서 문서를 퍼지 검색해 엽니다.
///
/// 후보 모으기와 검색은 `LauncherSearch`, 입력칸·결과 목록·키보드는 `LauncherList`가 맡고, 이 클래스는 떠 있는
/// 패널과 고른 줄로 가는 일만 합니다. 시작 화면(`StartScreen`)도 같은 `LauncherSearch`와 `LauncherList`를 씁니다.
final class Launcher: NSObject, NSWindowDelegate {
    static let shared = Launcher()

    /// 후보 한 줄입니다.
    enum Target {
        case tab(NSWindow)
        case file(URL)
        case heading(Int)
        case chooseFile
    }

    struct Row {
        var target: Target
        var title: String
        var titlePositions: [Int]
        var detail: String
        var tag: String
        var indent: Int = 0
    }

    private var panel: LauncherPanel?
    private let search = LauncherSearch(searchesHeadings: true)
    private(set) lazy var list = LauncherList(search: search)
    private var heightConstraint: NSLayoutConstraint?

    private weak var host: NSWindow?
    private weak var blankTab: BlankTabWindowController?
    private var didBecomeKey = false

    private static let maxVisibleRows = 10

    var isVisible: Bool { panel?.isVisible == true }
    var query: String { list.query }
    var selectedRow: Int { list.selectedRow }
    var rows: [Row] { list.rows }
    var footerText: String { list.footerText }
    /// 마지막으로 띄우는 데 걸린 시간과 마지막으로 결과를 다시 고르는 데 걸린 시간(ms, 메인 스레드, 검증용)
    private(set) var lastShowMs: Double = 0
    var lastRefreshMs: Double { list.lastRefreshMs }
    var candidateCount: Int { search.candidateCount }
    var scanSummary: [String: Any] { search.scanSummary }

    // MARK: Show and dismiss

    /// 런처를 띄웁니다. `host`는 런처가 붙을 창, `context`는 지금 문서의 탭입니다. `blankTab`이 있으면(⌘T)
    /// 런처를 닫을 때 그 빈 탭도 닫습니다.
    func show(host: NSWindow?, context: ReaderWindowController?, blankTab: BlankTabWindowController? = nil) {
        if isVisible { dismiss() }
        let started = Date()
        defer { lastShowMs = (Date().timeIntervalSince(started) * 10000).rounded() / 10 }
        self.host = host
        search.context = context
        self.blankTab = blankTab
        let panel = self.panel ?? makePanel()
        self.panel = panel
        didBecomeKey = false
        list.reset()
        position(panel)
        if let host {
            host.addChildWindow(panel, ordered: .above)
        }
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(list.field)
    }

    /// 이미 떠 있는 런처의 입력창으로 돌아갑니다.
    func focus() {
        guard let panel, panel.isVisible else { return }
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(list.field)
    }

    /// 고르지 않고 닫습니다. ⌘T로 연 빈 탭이면 그 탭도 닫고 떠나온 탭으로 돌아갑니다.
    func dismiss() {
        guard let panel, panel.isVisible else { return }
        close(panel)
        if let blank = blankTab {
            blankTab = nil
            let origin = blank.origin?.window
            blank.close()
            if let origin { TabRouter.shared.select(origin) }
        }
    }

    private func close(_ panel: NSPanel) {
        panel.parent?.removeChildWindow(panel)
        panel.orderOut(nil)
    }

    /// 런처가 붙어 있던 창이 닫힙니다.
    func hostWillClose(_ window: NSWindow?) {
        guard let window, window === host, let panel, panel.isVisible else { return }
        blankTab = nil
        close(panel)
    }

    func windowDidBecomeKey(_ notification: Notification) {
        didBecomeKey = true
    }

    /// 다른 곳을 누르면(런처가 key를 잃으면) 닫습니다. Spotlight와 같습니다.
    func windowDidResignKey(_ notification: Notification) {
        guard didBecomeKey else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, let panel = self.panel, panel.isVisible, !panel.isKeyWindow else { return }
            self.dismiss()
        }
    }

    // MARK: Panel

    private func makePanel() -> LauncherPanel {
        let panel = LauncherPanel(contentRect: NSRect(x: 0, y: 0, width: 620, height: 400),
                                  styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: true)
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.isMovable = false
        panel.isReleasedWhenClosed = false
        // 앱이 비활성이 되면 key를 잃으며 닫히므로 따로 숨기지 않습니다(자동화 실행은 앱이 활성이 아닐 수 있습니다).
        panel.hidesOnDeactivate = false
        panel.tabbingMode = .disallowed
        panel.isRestorable = false
        panel.animationBehavior = .utilityWindow
        for button in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            panel.standardWindowButton(button)?.isHidden = true
        }
        panel.delegate = self
        panel.onCancel = { [weak self] in self?.dismiss() }
        list.onActivate = { [weak self] row in self?.activate(row) }
        list.onCancel = { [weak self] in self?.dismiss() }
        list.onReload = { [weak self] in self?.fitPanel() }

        let background = NSVisualEffectView()
        background.material = .popover
        background.blendingMode = .behindWindow
        background.state = .active

        let field = list.field
        field.font = .systemFont(ofSize: 20)
        field.placeholderString = "문서 이름으로 찾기  ·  #으로 시작하면 제목"
        field.setAccessibilityLabel("빠르게 열기")

        let separator = NSBox()
        separator.boxType = .separator
        separator.translatesAutoresizingMaskIntoConstraints = false

        let scrollView = list.scrollView
        let footer = list.footer
        background.addSubview(field)
        background.addSubview(separator)
        background.addSubview(scrollView)
        background.addSubview(footer)
        let height = scrollView.heightAnchor.constraint(equalToConstant: LauncherList.rowHeight)
        heightConstraint = height
        NSLayoutConstraint.activate([
            field.topAnchor.constraint(equalTo: background.topAnchor, constant: 14),
            field.leadingAnchor.constraint(equalTo: background.leadingAnchor, constant: 18),
            field.trailingAnchor.constraint(equalTo: background.trailingAnchor, constant: -18),
            separator.topAnchor.constraint(equalTo: field.bottomAnchor, constant: 12),
            separator.leadingAnchor.constraint(equalTo: background.leadingAnchor),
            separator.trailingAnchor.constraint(equalTo: background.trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: separator.bottomAnchor, constant: 4),
            scrollView.leadingAnchor.constraint(equalTo: background.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: background.trailingAnchor),
            height,
            footer.topAnchor.constraint(equalTo: scrollView.bottomAnchor, constant: 4),
            footer.leadingAnchor.constraint(equalTo: background.leadingAnchor, constant: 18),
            footer.trailingAnchor.constraint(equalTo: background.trailingAnchor, constant: -18),
            footer.bottomAnchor.constraint(equalTo: background.bottomAnchor, constant: -8),
        ])
        panel.contentView = background
        return panel
    }

    private func position(_ panel: NSPanel) {
        let width: CGFloat
        let top: NSPoint
        if let host {
            width = min(620, max(360, host.frame.width - 48))
            // 제목 막대와 탭 막대 아래에 둡니다.
            let titlebar = host.frame.height - host.contentLayoutRect.height
            top = NSPoint(x: host.frame.midX - width / 2, y: host.frame.maxY - titlebar - 24)
        } else {
            width = 620
            let screen = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
            top = NSPoint(x: screen.midX - width / 2, y: screen.maxY - screen.height * 0.22)
        }
        panel.setContentSize(NSSize(width: width, height: panel.contentView?.fittingSize.height ?? 400))
        panel.setFrameTopLeftPoint(top)
    }

    /// 결과 줄 수에 맞춰 패널 높이를 바꿉니다(위쪽 끝은 그대로).
    private func fitPanel() {
        let visible = max(1, min(list.rows.count, Self.maxVisibleRows))
        heightConstraint?.constant = CGFloat(visible) * LauncherList.rowHeight + 8
        if let panel, panel.isVisible || host != nil {
            let top = NSPoint(x: panel.frame.minX, y: panel.frame.maxY)
            panel.setContentSize(NSSize(width: panel.frame.width, height: panel.contentView?.fittingSize.height ?? panel.frame.height))
            panel.setFrameTopLeftPoint(top)
        }
    }

    // MARK: Keys (자동화 검증도 이 경로로 합니다)

    /// 입력창의 글자를 바꿉니다(자동화 검증용). 사용자가 친 것과 같게 결과를 다시 고릅니다.
    func setQuery(_ text: String) {
        list.setQuery(text)
    }

    func moveSelection(by offset: Int) {
        list.moveSelection(by: offset)
    }

    func activateSelection() {
        list.activateSelection()
    }

    /// 고른 줄로 갑니다. 열린 탭이면 그 탭, 아니면 새 탭입니다.
    private func activate(_ row: Row) {
        guard let panel else { return }
        let context = search.context
        let blank = blankTab
        blankTab = nil
        close(panel)
        let origin = blank?.origin?.window ?? context?.window
        switch row.target {
        case .tab(let window):
            blank?.close()
            TabRouter.shared.select(window)
        case .file(let url):
            var placement = TabRouter.Placement(host: blank?.window ?? context?.window ?? TabRouter.shared.currentWindow)
            placement.replaces = blank
            DocumentOpener.open(.file(url), at: placement)
        case .heading(let index):
            blank?.close()
            guard let context, let item = context.readerController.rendered?.outline[safe: index] else { return }
            if let window = context.window { TabRouter.shared.select(window) }
            // 목차에서 제목을 고른 것과 같게 이동합니다.
            context.readerController.scroll(toCharacterIndex: item.location)
        case .chooseFile:
            blank?.close()
            if let origin { TabRouter.shared.select(origin) }
            NSDocumentController.shared.openDocument(nil)
        }
    }
}

/// 런처의 검색 후보를 모으고, 입력에 맞는 줄을 고릅니다. 런처 패널과 시작 화면이 함께 씁니다.
///
/// 후보는 열린 탭, 최근 연 로컬 문서, 지금 문서가 있는 폴더와 그 하위 폴더의 `.md`입니다. 원격 문서는 열린 탭만
/// 후보입니다(링크마다 token이 있고 서버가 다시 뜨면 링크가 만료되므로). 입력이 `#`으로 시작하면 지금 문서의
/// 제목을 찾습니다. 지금 문서(`context`)가 없으면 폴더 후보가 빠지고, 시작 화면은 제목 검색도 끕니다.
/// 검색과 정렬은 `LauncherRanking`(MdrKit)이 합니다.
final class LauncherSearch {
    /// "지금 문서"의 탭(제목 검색과 폴더 후보의 기준)
    weak var context: ReaderWindowController?
    /// `#`으로 시작하는 입력을 제목 검색으로 볼지
    let searchesHeadings: Bool

    private var entries: [LauncherEntry<String>] = []
    private var targets: [String: Launcher.Target] = [:]
    private var details: [String: String] = [:]
    private var tags: [String: String] = [:]
    private var folderRoot: URL?
    private var folderStatus = ""

    init(searchesHeadings: Bool) {
        self.searchesHeadings = searchesHeadings
    }

    var candidateCount: Int { entries.count }
    var scanSummary: [String: Any] {
        guard let root = folderRoot, let result = FolderIndex.shared.cached(root) else { return [:] }
        return ["files": result.files.count, "truncated": result.isTruncated, "elapsedMs": (result.elapsed * 10000).rounded() / 10]
    }

    private static func abbreviated(_ path: String) -> String {
        (path as NSString).abbreviatingWithTildeInPath
    }

    /// 열린 탭, 최근 문서, 폴더의 파일을 모아 검색 후보를 만듭니다. 같은 문서는 한 번만 넣습니다(열린 탭이 먼저).
    func rebuild() {
        var seen: Set<String> = []
        var items: [(id: String, kind: LauncherSourceKind, order: Int, name: String, folders: [String], searchPath: String, prefix: String)] = []
        targets = [:]
        details = [:]
        tags = [:]

        // 열린 탭: 최근에 본 순서. 지금 문서는 빈 입력일 때 맨 뒤로 보냅니다(Enter가 직전 탭으로 가게).
        let readers = NSDocumentController.shared.documents
            .compactMap { $0 as? Document }
            .flatMap { $0.windowControllers.compactMap { $0 as? ReaderWindowController } }
        let sortedReaders = readers.sorted { a, b in
            let lhs = a.window.map(TabRouter.shared.activation(of:)) ?? 0
            let rhs = b.window.map(TabRouter.shared.activation(of:)) ?? 0
            return lhs > rhs
        }
        for (order, reader) in sortedReaders.enumerated() {
            guard let window = reader.window, let document = reader.document as? Document, let source = document.source else { continue }
            let id = TabRouter.key(for: source)
            guard seen.insert(id).inserted else { continue }
            let rank = reader === context ? Int.max / 2 : order
            switch source {
            case .file(let url):
                let folders = Self.abbreviated(url.deletingLastPathComponent().path).split(separator: "/").map(String.init)
                items.append((id, .openTab, rank, url.lastPathComponent, folders, Self.abbreviated(url.path), ""))
            case .remote(let location):
                let host = document.remoteHostName ?? location.host
                let folders = Array(location.components.dropLast())
                items.append((id, .openTab, rank, location.fileName, folders, ([host] + location.components).joined(separator: "/"), host))
            }
            targets[id] = .tab(window)
        }

        // 최근 연 로컬 문서(AppKit이 기록하는 최근 사용 목록, 최근 것이 먼저). 자동화 실행은 사용자의 실제 최근 목록을
        // 측정값에 남기지 않도록, 이번 실행에서 연 문서만 씁니다.
        let recents = Automation.shared.isActive ? DocumentOpener.openedThisRun : NSDocumentController.shared.recentDocumentURLs
        for (order, url) in recents.enumerated() where url.isFileURL {
            let id = TabRouter.key(for: .file(url))
            guard DocumentSource.isMarkdown(fileName: url.lastPathComponent),
                  FileManager.default.fileExists(atPath: url.path), seen.insert(id).inserted else { continue }
            let folders = Self.abbreviated(url.deletingLastPathComponent().path).split(separator: "/").map(String.init)
            items.append((id, .recent, order, url.lastPathComponent, folders, Self.abbreviated(url.path), ""))
            targets[id] = .file(url)
        }

        // 지금 문서가 있는 폴더와 그 하위 폴더
        folderRoot = nil
        if case .file(let url) = (context?.document as? Document)?.source {
            let root = url.deletingLastPathComponent().standardizedFileURL
            folderRoot = root
            if let result = FolderIndex.shared.cached(root) {
                let rootPath = root.path
                for (order, file) in result.files.enumerated() {
                    let id = TabRouter.key(for: .file(file))
                    guard seen.insert(id).inserted else { continue }
                    let folders = Self.abbreviated(file.deletingLastPathComponent().path).split(separator: "/").map(String.init)
                    let relative = file.path.hasPrefix(rootPath + "/") ? String(file.path.dropFirst(rootPath.count + 1)) : file.path
                    items.append((id, .folder, order, file.lastPathComponent, folders, relative, ""))
                    targets[id] = .file(file)
                }
                folderStatus = result.isTruncated
                    ? "\(Self.abbreviated(rootPath)) 아래가 커서 가까운 폴더의 \(result.files.count)개만 찾았습니다"
                    : "\(Self.abbreviated(rootPath)) 아래 \(result.files.count)개"
            } else {
                folderStatus = "\(Self.abbreviated(root.path)) 아래를 찾는 중…"
            }
        } else {
            folderStatus = ""
        }

        let labels = PathDisambiguator.labels(names: items.map(\.name), folders: items.map(\.folders))
        entries = zip(items, labels).map { item, label in
            let folder = label.joined(separator: "/")
            details[item.id] = item.prefix.isEmpty ? folder : (folder.isEmpty ? item.prefix : "\(item.prefix) · \(folder)")
            tags[item.id] = item.kind == .openTab ? "열린 탭" : (item.kind == .recent ? "최근" : "")
            return LauncherEntry(id: item.id, kind: item.kind, order: item.order, name: item.name, path: item.searchPath)
        }
    }

    /// 지금 문서의 폴더를 뒤에서 훑습니다. 새 결과가 오면 후보를 다시 모은 뒤 `didUpdate`를 부릅니다.
    func scanFolderIfNeeded(_ didUpdate: @escaping () -> Void) {
        guard let root = folderRoot else { return }
        FolderIndex.shared.scan(root) { [weak self] in
            guard let self, self.folderRoot == root else { return }
            self.rebuild()
            didUpdate()
        }
    }

    /// 입력에 맞는 줄들과, 아래 줄에 보일 글입니다. `hint`는 문서 검색일 때 아래 줄 끝에 붙는 키 안내입니다.
    func rows(for text: String, hint: String) -> (rows: [Launcher.Row], footer: String) {
        if searchesHeadings, text.hasPrefix("#") {
            let outline = context?.readerController.rendered?.outline ?? []
            let rows = LauncherRanking.headings(outline.map(\.title), query: text).map { index, positions in
                let item = outline[index]
                return Launcher.Row(target: .heading(index), title: item.title, titlePositions: positions,
                                    detail: String(repeating: "#", count: item.level), tag: "", indent: min(item.level - 1, 4))
            }
            let footer = outline.isEmpty
                ? "지금 문서에 제목이 없습니다"
                : "지금 문서의 제목 \(rows.count)개  ·  ↩ 그 제목으로 이동  ·  esc 닫기"
            return (rows, footer)
        }
        var rows = LauncherRanking.rank(entries, query: text, limit: 100).map { result in
            let id = result.entry.id
            return Launcher.Row(target: targets[id] ?? .chooseFile, title: result.entry.name, titlePositions: result.namePositions,
                                detail: details[id] ?? "", tag: tags[id] ?? "")
        }
        rows.append(Launcher.Row(target: .chooseFile, title: "파일 선택 창 열기…", titlePositions: [], detail: "⌘O", tag: ""))
        return (rows, folderStatus.isEmpty ? hint : "\(folderStatus)  ·  \(hint)")
    }
}

/// 런처의 입력칸, 결과 목록, 아래 안내 줄입니다. ↑↓·↩·esc와 마우스 고르기를 받아 `onActivate`와 `onCancel`로
/// 넘깁니다. 놓을 자리와 글자 크기는 쓰는 쪽(런처 패널, 시작 화면)이 정합니다.
final class LauncherList: NSObject, NSTextFieldDelegate, NSTableViewDataSource, NSTableViewDelegate {
    static let rowHeight: CGFloat = 34

    let field = NSTextField()
    let tableView = NSTableView()
    let scrollView = NSScrollView()
    let footer = NSTextField(labelWithString: "")
    let search: LauncherSearch
    /// 문서 검색일 때 아래 줄 끝에 붙는 키 안내
    var hint = "↑↓ 고르기  ·  ↩ 열기  ·  esc 닫기"

    var onActivate: ((Launcher.Row) -> Void)?
    var onCancel: (() -> Void)?
    /// 결과를 다시 골랐습니다(런처 패널은 줄 수에 맞춰 높이를 바꿉니다).
    var onReload: (() -> Void)?

    private(set) var rows: [Launcher.Row] = []
    /// 마지막으로 결과를 다시 고르는 데 걸린 시간(ms, 메인 스레드, 검증용)
    private(set) var lastRefreshMs: Double = 0

    var query: String { field.stringValue }
    var selectedRow: Int { tableView.selectedRow }
    var footerText: String { footer.stringValue }

    init(search: LauncherSearch) {
        self.search = search
        super.init()
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.delegate = self
        field.cell?.usesSingleLineMode = true
        field.cell?.isScrollable = true
        field.translatesAutoresizingMaskIntoConstraints = false

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("row"))
        column.resizingMask = .autoresizingMask
        tableView.addTableColumn(column)
        tableView.headerView = nil
        tableView.style = .inset
        tableView.rowSizeStyle = .custom
        tableView.rowHeight = Self.rowHeight
        tableView.intercellSpacing = NSSize(width: 0, height: 0)
        tableView.backgroundColor = .clear
        tableView.allowsEmptySelection = false
        tableView.dataSource = self
        tableView.delegate = self
        tableView.target = self
        tableView.action = #selector(rowClicked)
        tableView.refusesFirstResponder = true
        scrollView.documentView = tableView
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.translatesAutoresizingMaskIntoConstraints = false

        footer.font = .systemFont(ofSize: 11)
        footer.textColor = .secondaryLabelColor
        footer.lineBreakMode = .byTruncatingTail
        footer.translatesAutoresizingMaskIntoConstraints = false
    }

    /// 입력을 비우고 후보를 새로 모읍니다. 지금 문서의 폴더를 훑는 중이면 끝났을 때 결과를 다시 고릅니다.
    func reset() {
        field.stringValue = ""
        search.rebuild()
        reload()
        search.scanFolderIfNeeded { [weak self] in
            guard let self else { return }
            self.reload(keepingSelection: self.tableView.selectedRow)
        }
    }

    /// 지금 입력으로 결과를 다시 고릅니다.
    func reload(keepingSelection previous: Int? = nil) {
        let started = Date()
        defer { lastRefreshMs = (Date().timeIntervalSince(started) * 10000).rounded() / 10 }
        let result = search.rows(for: field.stringValue, hint: hint)
        rows = result.rows
        footer.stringValue = result.footer
        tableView.reloadData()
        onReload?()
        let row = min(max(previous ?? 0, 0), rows.count - 1)
        if row >= 0 {
            tableView.selectRowIndexes([row], byExtendingSelection: false)
            tableView.scrollRowToVisible(row)
        }
    }

    func controlTextDidChange(_ notification: Notification) {
        reload()
    }

    /// 입력창의 글자를 바꿉니다(자동화 검증용). 사용자가 친 것과 같게 결과를 다시 고릅니다.
    func setQuery(_ text: String) {
        field.stringValue = text
        reload()
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.moveUp(_:)): moveSelection(by: -1)
        case #selector(NSResponder.moveDown(_:)): moveSelection(by: 1)
        case #selector(NSResponder.insertNewline(_:)): activateSelection()
        case #selector(NSResponder.cancelOperation(_:)): onCancel?()
        default: return false
        }
        return true
    }

    /// 위아래 화살표입니다. 끝에서 더 가면 반대쪽 끝으로 돕니다.
    func moveSelection(by offset: Int) {
        guard !rows.isEmpty else { return }
        let row = (tableView.selectedRow + offset + rows.count) % rows.count
        tableView.selectRowIndexes([row], byExtendingSelection: false)
        tableView.scrollRowToVisible(row)
    }

    @objc private func rowClicked() {
        guard tableView.clickedRow >= 0 else { return }
        tableView.selectRowIndexes([tableView.clickedRow], byExtendingSelection: false)
        activateSelection()
    }

    /// 고른 줄을 쓰는 쪽에 넘깁니다.
    func activateSelection() {
        guard rows.indices.contains(tableView.selectedRow) else { return }
        onActivate?(rows[tableView.selectedRow])
    }

    // MARK: Table

    func numberOfRows(in tableView: NSTableView) -> Int {
        rows.count
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let identifier = NSUserInterfaceItemIdentifier("launcherRow")
        let cell = tableView.makeView(withIdentifier: identifier, owner: self) as? LauncherCellView ?? {
            let cell = LauncherCellView()
            cell.identifier = identifier
            return cell
        }()
        cell.configure(rows[row])
        return cell
    }
}

/// 런처 창입니다. 제목 막대 없이 떠 있지만 키 입력은 받습니다.
final class LauncherPanel: NSPanel {
    var onCancel: (() -> Void)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func cancelOperation(_ sender: Any?) {
        onCancel?()
    }
}

private final class LauncherCellView: NSTableCellView {
    private let title = NSTextField(labelWithString: "")
    private let detail = NSTextField(labelWithString: "")
    private let tagLabel = NSTextField(labelWithString: "")
    private var leading: NSLayoutConstraint!
    private var row: Launcher.Row?

    init() {
        super.init(frame: .zero)
        for label in [title, detail, tagLabel] {
            label.translatesAutoresizingMaskIntoConstraints = false
            label.lineBreakMode = .byTruncatingMiddle
            addSubview(label)
        }
        title.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        detail.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        tagLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        tagLabel.setContentHuggingPriority(.required, for: .horizontal)
        textField = title
        leading = title.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10)
        NSLayoutConstraint.activate([
            leading,
            title.centerYAnchor.constraint(equalTo: centerYAnchor),
            detail.leadingAnchor.constraint(equalTo: title.trailingAnchor, constant: 10),
            detail.firstBaselineAnchor.constraint(equalTo: title.firstBaselineAnchor),
            tagLabel.leadingAnchor.constraint(greaterThanOrEqualTo: detail.trailingAnchor, constant: 10),
            tagLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            tagLabel.firstBaselineAnchor.constraint(equalTo: title.firstBaselineAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func configure(_ row: Launcher.Row) {
        self.row = row
        leading.constant = 10 + CGFloat(row.indent) * 14
        applyStyle()
    }

    /// 선택된 줄은 배경이 강조색이므로 글자를 흰색 계열로 바꿉니다(목차와 같은 이유).
    override var backgroundStyle: NSView.BackgroundStyle {
        didSet { applyStyle() }
    }

    private func applyStyle() {
        guard let row else { return }
        let emphasized = backgroundStyle == .emphasized
        let base: NSColor = emphasized ? .alternateSelectedControlTextColor : .labelColor
        let secondary: NSColor = emphasized ? .alternateSelectedControlTextColor.withAlphaComponent(0.75) : .secondaryLabelColor
        let font = NSFont.systemFont(ofSize: 14)
        let text = NSMutableAttributedString(string: row.title, attributes: [.font: font, .foregroundColor: base])
        // 맞은 글자를 굵게(선택되지 않은 줄은 강조색으로도) 보여 줍니다.
        let characters = Array(row.title)
        var offset = 0
        var utf16Offsets: [Int] = []
        for character in characters {
            utf16Offsets.append(offset)
            offset += character.utf16.count
        }
        for position in row.titlePositions where characters.indices.contains(position) {
            let range = NSRange(location: utf16Offsets[position], length: characters[position].utf16.count)
            text.addAttribute(.font, value: NSFont.systemFont(ofSize: 14, weight: .bold), range: range)
            if !emphasized { text.addAttribute(.foregroundColor, value: NSColor.controlAccentColor, range: range) }
        }
        title.attributedStringValue = text
        detail.stringValue = row.detail
        detail.font = .systemFont(ofSize: 12)
        detail.textColor = secondary
        tagLabel.stringValue = row.tag
        tagLabel.font = .systemFont(ofSize: 11, weight: .medium)
        tagLabel.textColor = secondary
    }
}

/// 폴더 탐색 결과를 잠깐 기억합니다. 런처를 띄울 때마다 뒤에서 다시 훑고, 그동안은 기억한 결과를 보여 줍니다.
final class FolderIndex {
    static let shared = FolderIndex()

    private var results: [URL: FolderScanner.Result] = [:]
    private var scannedAt: [URL: Date] = [:]
    private var scanning: Set<URL> = []
    private var waiters: [URL: [() -> Void]] = [:]
    private let queue = DispatchQueue(label: "kim.two.mdr.folder-scan", qos: .userInitiated)

    func cached(_ root: URL) -> FolderScanner.Result? {
        results[root]
    }

    /// 최근 10초 안에 훑었으면 그대로 두고, 아니면 뒤에서 훑습니다. 끝나면 메인 스레드에서 `completion`을 부릅니다.
    func scan(_ root: URL, completion: @escaping () -> Void) {
        if let date = scannedAt[root], Date().timeIntervalSince(date) < 10 { return }
        waiters[root, default: []].append(completion)
        guard scanning.insert(root).inserted else { return }
        queue.async { [weak self] in
            let result = FolderScanner().scan(root)
            DispatchQueue.main.async {
                guard let self else { return }
                self.results[root] = result
                self.scannedAt[root] = Date()
                self.scanning.remove(root)
                let waiting = self.waiters.removeValue(forKey: root) ?? []
                waiting.forEach { $0() }
            }
        }
    }
}
