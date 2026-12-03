import AppKit
import MdrKit
import UniformTypeIdentifiers

/// 문서 없이 켰을 때, 그리고 창이 없을 때 Dock 아이콘을 누를 때 뜨는 시작 화면입니다. 한 번에 하나만 띄웁니다.
///
/// 시작 화면은 문서가 없는 탭 창입니다. 문서 탭이 자리를 잡으면(어느 길로 열었든) 그 문서가 시작 화면 자리에
/// 들어가고 시작 화면은 닫힙니다(`TabRouter.place`). 검색은 런처와 같은 `LauncherSearch`와 `LauncherList`를
/// 씁니다. 지금 문서가 없으므로 후보는 열린 탭과 최근 문서이고, 폴더 후보와 제목 검색(`#`)은 없습니다.
final class StartScreen {
    static let shared = StartScreen()

    private(set) var controller: StartWindowController?
    /// 이번 실행에서 시작 화면을 띄운 횟수(검증용: 문서나 링크로 켰을 때 0이어야 합니다)
    private(set) var showCount = 0

    var isVisible: Bool { controller?.window?.isVisible == true }

    /// 시작 화면을 띄웁니다. 이미 떠 있으면 앞으로 가져와 입력칸으로 갑니다.
    func show() {
        showCount += 1
        let controller = self.controller ?? StartWindowController()
        self.controller = controller
        controller.present()
        Automation.shared.startScreenDidShow()
    }

    /// 문서 탭이 자리를 잡았습니다. 시작 화면이 떠 있으면 닫습니다.
    func documentDidArrive() {
        controller?.close()
    }

    /// 지금 창이 시작 화면이면 그 입력칸으로 가고 true를 돌려줍니다. 시작 화면에서 누른 ⇧⌘P와 ⌘T가 씁니다.
    /// 시작 화면이 곧 런처이므로, 그 위에 런처나 빈 탭을 하나 더 띄우지 않습니다.
    func focusIfCurrent() -> Bool {
        guard let controller, let window = controller.window, window.isVisible,
              TabRouter.shared.currentWindow === window else { return false }
        controller.focusSearch()
        return true
    }

    fileprivate func controllerDidClose(_ closed: StartWindowController) {
        if controller === closed { controller = nil }
    }
}

final class StartWindowController: NSWindowController, NSWindowDelegate, TabPlaceholder {
    private let search = LauncherSearch(searchesHeadings: false)
    private(set) lazy var list = LauncherList(search: search)
    private let sectionLabel = NSTextField(labelWithString: "")
    private let backgroundView = StartBackgroundView()

    /// 검색 결과 위의 제목 글(검증용)
    var sectionText: String { sectionLabel.stringValue }

    /// 입력칸에 커서가 있는지(검증용)
    var isSearchFocused: Bool {
        guard let editor = window?.firstResponder as? NSTextView else { return false }
        return editor.delegate === list.field
    }

    init() {
        let size = Automation.shared.windowSize ?? NSSize(width: 1040, height: 760)
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: true
        )
        super.init(window: window)
        window.title = "mdr"
        window.isRestorable = false
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 480, height: 320)
        // 문서 탭과 같은 탭 묶음 이름을 씁니다. 문서는 이 창의 탭 묶음에 들어온 뒤 이 창이 닫히므로, 같은 자리와 크기로 뜹니다.
        window.tabbingMode = .preferred
        window.tabbingIdentifier = TabRouter.tabbingIdentifier
        window.titlebarAppearsTransparent = true
        // 문서 탭과 제목 막대 높이가 같도록 빈 도구 막대를 둡니다. 문서가 들어올 때 위아래로 튀지 않습니다.
        let toolbar = NSToolbar(identifier: "StartToolbar")
        toolbar.displayMode = .iconOnly
        window.toolbar = toolbar
        window.toolbarStyle = .unified
        window.delegate = self

        let content = NSViewController()
        content.view = backgroundView
        window.contentViewController = content
        window.setContentSize(size)
        buildLayout()
        backgroundView.onDrop = { [weak self] urls in self?.open(urls) }

        if Automation.shared.isActive {
            window.setFrameOrigin(NSPoint(x: 80, y: 20))
        } else if !window.setFrameUsingName("ReaderWindow") {
            // 마지막 문서 창의 자리와 크기를 씁니다(자리를 저장하지는 않습니다. 저장은 문서 창이 합니다).
            window.center()
        }
        window.initialFirstResponder = list.field

        list.hint = "↑↓ 고르기  ·  ↩ 열기  ·  esc 입력 지우기"
        list.onActivate = { [weak self] row in self?.activate(row) }
        list.onCancel = { [weak self] in self?.clearSearch() }
        list.onReload = { [weak self] in self?.updateSection() }

        NotificationCenter.default.addObserver(self, selector: #selector(styleDidChange),
                                               name: StyleStore.didChange, object: nil)
        styleDidChange()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    // MARK: Layout

    private func buildLayout() {
        let view = backgroundView

        let title = NSTextField(labelWithString: "문서 열기")
        title.font = .systemFont(ofSize: 22, weight: .semibold)

        // 검색 입력칸: 둥근 상자 안에 돋보기와 입력칸
        let box = NSBox()
        box.boxType = .custom
        box.cornerRadius = 10
        box.borderWidth = 1
        box.borderColor = .separatorColor
        box.fillColor = .controlBackgroundColor
        box.contentViewMargins = .zero
        box.titlePosition = .noTitle
        box.translatesAutoresizingMaskIntoConstraints = false
        let glass = NSImageView(image: NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: nil) ?? NSImage())
        glass.symbolConfiguration = .init(pointSize: 16, weight: .regular)
        glass.contentTintColor = .secondaryLabelColor
        glass.translatesAutoresizingMaskIntoConstraints = false
        let field = list.field
        field.font = .systemFont(ofSize: 18)
        field.placeholderString = "최근 문서와 열린 탭에서 이름으로 찾기"
        field.setAccessibilityLabel("문서 찾기")
        box.addSubview(glass)
        box.addSubview(field)

        // 할 수 있는 일 안내. 처음 보는 사람도 입력칸 바로 아래에서 다른 여는 방법을 알 수 있게 합니다.
        let hints = NSTextField(wrappingLabelWithString: "")
        hints.attributedStringValue = Self.hintsText()
        hints.translatesAutoresizingMaskIntoConstraints = false

        // 목록 제목 줄: 왼쪽은 "최근 문서"처럼 지금 보이는 것, 오른쪽은 키 안내
        sectionLabel.font = .systemFont(ofSize: 12, weight: .semibold)
        sectionLabel.textColor = .secondaryLabelColor
        let footer = list.footer
        footer.alignment = .right
        footer.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let sectionRow = NSStackView(views: [sectionLabel, footer])
        sectionRow.orientation = .horizontal
        sectionRow.distribution = .fill
        sectionRow.edgeInsets = NSEdgeInsets(top: 0, left: 10, bottom: 0, right: 10)
        sectionRow.translatesAutoresizingMaskIntoConstraints = false

        let scrollView = list.scrollView
        scrollView.setContentHuggingPriority(.defaultLow, for: .vertical)
        scrollView.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        let stack = NSStackView(views: [title, box, hints, sectionRow, scrollView])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.distribution = .fill
        stack.spacing = 10
        stack.setCustomSpacing(16, after: title)
        stack.setCustomSpacing(10, after: box)
        stack.setCustomSpacing(26, after: hints)
        stack.setCustomSpacing(4, after: sectionRow)
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)

        let width = stack.widthAnchor.constraint(equalToConstant: 600)
        width.priority = NSLayoutConstraint.Priority(750)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            width,
            stack.widthAnchor.constraint(lessThanOrEqualTo: view.widthAnchor, constant: -64),
            stack.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 36),
            // 목록이 창 아래까지 채웁니다. 결과 줄 수가 바뀌어도 다른 것이 움직이지 않습니다.
            stack.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -20),
            box.widthAnchor.constraint(equalTo: stack.widthAnchor),
            box.heightAnchor.constraint(equalToConstant: 44),
            glass.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 14),
            glass.centerYAnchor.constraint(equalTo: box.centerYAnchor),
            field.leadingAnchor.constraint(equalTo: glass.trailingAnchor, constant: 10),
            field.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -14),
            field.centerYAnchor.constraint(equalTo: box.centerYAnchor),
            hints.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -8),
            sectionRow.widthAnchor.constraint(equalTo: stack.widthAnchor),
            scrollView.widthAnchor.constraint(equalTo: stack.widthAnchor),
            scrollView.heightAnchor.constraint(greaterThanOrEqualToConstant: LauncherList.rowHeight * 2 + 8),
        ])
    }

    /// "⌘O 파일 선택 창에서 열기 · ⇧⌘P 어느 창에서나 빠르게 열기 · 끌어다 놓기 Finder의 파일을 이 창에 놓아 열기"
    private static func hintsText() -> NSAttributedString {
        let plain: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor.secondaryLabelColor]
        let key: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 12, weight: .semibold), .foregroundColor: NSColor.secondaryLabelColor]
        let text = NSMutableAttributedString()
        let parts: [(String, String)] = [
            ("⌘O", " 파일 선택 창에서 열기"),
            ("⇧⌘P", " 어느 창에서나 빠르게 열기"),
            ("끌어다 놓기", " Finder의 파일을 이 창에 놓아 열기"),
        ]
        for (index, part) in parts.enumerated() {
            if index > 0 { text.append(NSAttributedString(string: "    ·    ", attributes: plain)) }
            text.append(NSAttributedString(string: part.0, attributes: key))
            text.append(NSAttributedString(string: part.1, attributes: plain))
        }
        return text
    }

    @objc private func styleDidChange() {
        switch StyleStore.shared.settings.appearance {
        case .system: window?.appearance = nil
        case .light: window?.appearance = NSAppearance(named: .aqua)
        case .dark: window?.appearance = NSAppearance(named: .darkAqua)
        }
        backgroundView.needsDisplay = true
    }

    // MARK: Show

    /// 후보를 새로 모으고, 창을 앞으로 가져와 입력칸에 커서를 둡니다.
    func present() {
        list.reset()
        showWindow(nil)
        focusSearch()
        if let window { TabRouter.shared.touch(window) }
        NSApp.activate()
    }

    func focusSearch() {
        window?.makeKeyAndOrderFront(nil)
        window?.makeFirstResponder(list.field)
    }

    private func clearSearch() {
        guard !list.query.isEmpty else { return }
        list.setQuery("")
    }

    private func updateSection() {
        let documents = list.rows.filter { if case .chooseFile = $0.target { return false } else { return true } }
        let hasTabs = documents.contains { if case .tab = $0.target { return true } else { return false } }
        if list.query.isEmpty {
            sectionLabel.stringValue = documents.isEmpty
                ? "최근에 연 문서가 없습니다"
                : (hasTabs ? "열린 탭과 최근 문서" : "최근 문서")
        } else {
            sectionLabel.stringValue = documents.isEmpty ? "맞는 문서가 없습니다" : "찾은 문서 \(documents.count)개"
        }
    }

    // MARK: Open

    private func activate(_ row: Launcher.Row) {
        switch row.target {
        case .tab(let window):
            TabRouter.shared.select(window)
            close()
        case .file(let url):
            open([url])
        case .heading:
            break
        case .chooseFile:
            NSDocumentController.shared.openDocument(nil)
        }
    }

    /// 문서들을 차례로 엽니다(검색, 끌어다 놓기). 첫 문서가 시작 화면 자리에 들어가고, 나머지는 그 오른쪽에 차례로 붙습니다.
    func open(_ urls: [URL]) {
        guard let first = urls.first, let window else { return }
        var placement = TabRouter.Placement(host: window)
        placement.replaces = self
        DocumentOpener.open(.file(first), at: placement) { _ in
            Self.openInOrder(urls.dropFirst())
        }
    }

    /// 앞 문서가 열린 뒤에 다음 문서를 엽니다. 파일은 백그라운드에서 읽으므로 한꺼번에 열면 탭 순서가 섞입니다.
    private static func openInOrder(_ urls: ArraySlice<URL>) {
        guard let next = urls.first else { return }
        DocumentOpener.open(.file(next)) { _ in openInOrder(urls.dropFirst()) }
    }

    func placeholderWasReplaced() {
        close()
    }

    /// 열지 못했으면(오류는 NSDocumentController가 알립니다) 시작 화면에 남아 다시 고를 수 있게 합니다.
    func placeholderOpenFailed() {
        focusSearch()
    }

    // MARK: Window

    func windowDidBecomeKey(_ notification: Notification) {
        if let window { TabRouter.shared.touch(window) }
    }

    func windowWillClose(_ notification: Notification) {
        StartScreen.shared.controllerDidClose(self)
    }
}

/// 시작 화면의 바탕입니다. 문서 창과 같은 배경색을 쓰고, 마크다운 파일을 끌어다 놓으면 받습니다.
final class StartBackgroundView: NSView {
    var onDrop: (([URL]) -> Void)?
    private var isDropTarget = false {
        didSet { needsDisplay = true }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        registerForDraggedTypes([.fileURL])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        let palette = StyleStore.shared.resolvedStyle(script: .hangul, appearance: effectiveAppearance).palette
        layer?.backgroundColor = palette.background.cgColor
        // 끌어다 놓을 수 있는 동안 창 가장자리에 강조색 테두리를 둡니다.
        layer?.borderWidth = isDropTarget ? 3 : 0
        layer?.borderColor = NSColor.controlAccentColor.cgColor
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    /// 열 수 있는 파일(마크다운이나 일반 텍스트)만 고릅니다.
    static func openableFiles(in pasteboard: NSPasteboard) -> [URL] {
        let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        return urls.filter { url in
            if DocumentSource.isMarkdown(fileName: url.lastPathComponent) { return true }
            return UTType(filenameExtension: url.pathExtension)?.conforms(to: .plainText) == true
        }
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        isDropTarget = !Self.openableFiles(in: sender.draggingPasteboard).isEmpty
        return isDropTarget ? .copy : []
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        isDropTarget = false
    }

    override func draggingEnded(_ sender: NSDraggingInfo) {
        isDropTarget = false
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let urls = Self.openableFiles(in: sender.draggingPasteboard)
        guard !urls.isEmpty else { return false }
        onDrop?(urls)
        return true
    }
}
