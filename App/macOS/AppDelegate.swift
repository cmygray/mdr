import AppKit
import MdrKit

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation {
    func applicationWillFinishLaunching(_ notification: Notification) {
        LaunchClock.mark("appInit")
        Automation.shared.writePIDFileIfNeeded()
        // 각주 툴팁을 빨리 띄웁니다(시스템 기본은 1초 남짓). 마우스가 멈춰 있을 때만 시간이 흐르므로,
        // 문서 위를 지나가는 중에는 뜨지 않습니다. 사용자가 `defaults write kim.two.mdr NSInitialToolTipDelay`로 바꿀 수 있습니다.
        UserDefaults.standard.register(defaults: ["NSInitialToolTipDelay": 350])
        FontFactory.registerBundledFonts()
        LaunchClock.mark("fontsRegistered")
        BlockViewProvider.install()
        StyleStore.shared.start()
        LaunchClock.mark("tokensLoaded")
        NSApp.mainMenu = makeMenu()
        NotificationCenter.default.addObserver(self, selector: #selector(menuDidAddItem(_:)),
                                               name: NSMenu.didAddItemNotification, object: nil)
        // `mdr://` 링크는 Apple Event로 들어옵니다. 파일 열기는 지금처럼 NSDocumentController가 맡습니다.
        NSAppleEventManager.shared().setEventHandler(
            self, andSelector: #selector(handleGetURL(_:withReplyEvent:)),
            forEventClass: AEEventClass(kInternetEventClass), andEventID: AEEventID(kAEGetURL))
        LaunchClock.mark("willFinishLaunching")
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        LaunchClock.mark("didFinishLaunching")
        if let link = Automation.shared.remoteLink {
            DocumentOpener.open(link: link)
        }
    }

    @objc private func handleGetURL(_ event: NSAppleEventDescriptor, withReplyEvent reply: NSAppleEventDescriptor) {
        guard let text = event.paramDescriptor(forKeyword: AEKeyword(keyDirectObject))?.stringValue,
              let link = URL(string: text) else { return }
        DocumentOpener.open(link: link)
    }

    /// 문서 없이 켜거나, 창이 없을 때 Dock 아이콘을 누르면 빈 문서 대신 시작 화면을 띄웁니다.
    /// macOS는 문서 열기 요청(파일, `mdr://` 링크, 창 복원)이 없을 때만 이 hook을 부릅니다. 자동화 실행은
    /// `-startScreen YES`를 줬을 때만 띄웁니다.
    func applicationShouldOpenUntitledFile(_ sender: NSApplication) -> Bool {
        !Automation.shared.isActive || Automation.shared.allowsStartScreen
    }

    func applicationOpenUntitledFile(_ sender: NSApplication) -> Bool {
        StartScreen.shared.show()
        return true
    }

    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
        true
    }

    // MARK: Tabs and launcher

    /// 새 탭을 열고 런처를 띄웁니다(⌘T). 탭 막대의 + 단추도 여기로 옵니다.
    @objc func newTab(_ sender: Any?) {
        // 시작 화면에서는 빈 탭을 따로 열지 않고 시작 화면의 입력칸으로 갑니다.
        if StartScreen.shared.focusIfCurrent() { return }
        TabRouter.shared.openBlankTab()
    }

    /// 탭 막대의 + 단추가 부르는 동작입니다. 이 동작을 받는 곳이 있어야 + 단추가 보입니다.
    @objc func newWindowForTab(_ sender: Any?) {
        newTab(sender)
    }

    /// 런처를 띄웁니다(⌘⇧P). 이미 떠 있으면 입력창으로 돌아갑니다.
    @objc func showLauncher(_ sender: Any?) {
        if Launcher.shared.isVisible { Launcher.shared.focus(); return }
        if StartScreen.shared.focusIfCurrent() { return }
        let current = TabRouter.shared.currentWindow
        let context = (current?.windowController as? ReaderWindowController)
            ?? (current?.windowController as? BlankTabWindowController)?.origin
        Launcher.shared.show(host: current, context: context)
    }

    @objc func reopenClosedTab(_ sender: Any?) {
        TabRouter.shared.reopenClosedTab()
    }

    /// ⌘1~⌘8은 그 번호의 탭, ⌘9는 마지막 탭입니다(메뉴 항목의 tag가 번호).
    @objc func selectTabByNumber(_ sender: NSMenuItem) {
        TabRouter.shared.selectTab(number: sender.tag)
    }

    @objc func showNextTab(_ sender: Any?) {
        TabRouter.shared.selectAdjacentTab(1)
    }

    @objc func showPreviousTab(_ sender: Any?) {
        TabRouter.shared.selectAdjacentTab(-1)
    }

    /// AppKit이 윈도우 메뉴에 넣는 "탭 막대 보기"의 단축키(⇧⌘T)를 뗍니다. 그 단축키는 "닫은 탭 다시 열기"가 씁니다.
    @objc private func menuDidAddItem(_ notification: Notification) {
        guard let menu = notification.object as? NSMenu,
              let index = notification.userInfo?["NSMenuItemIndex"] as? Int,
              let item = menu.items[safe: index],
              item.action == NSSelectorFromString("toggleTabBar:"),
              item.keyEquivalent.lowercased() == "t" else { return }
        item.keyEquivalent = ""
    }

    // MARK: Actions

    @objc func zoomIn(_ sender: Any?) {
        stepFontScale(by: 1)
    }

    @objc func zoomOut(_ sender: Any?) {
        stepFontScale(by: -1)
    }

    @objc func zoomReset(_ sender: Any?) {
        StyleStore.shared.settings.fontScale = 1
    }

    @objc func widenMeasure(_ sender: Any?) {
        stepMeasureScale(by: 1)
    }

    @objc func narrowMeasure(_ sender: Any?) {
        stepMeasureScale(by: -1)
    }

    @objc func resetMeasure(_ sender: Any?) {
        StyleStore.shared.settings.measureScale = 1
    }

    @objc func chooseAppearance(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let appearance = ReaderSettings.Appearance(rawValue: raw) else { return }
        StyleStore.shared.settings.appearance = appearance
    }

    @objc func openTokensFile(_ sender: Any?) {
        do {
            let url = try StyleStore.shared.editableTokensURL()
            let configuration = NSWorkspace.OpenConfiguration()
            // JSON의 기본 앱이 없을 수 있으므로 TextEdit으로 엽니다.
            let editor = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.TextEdit")
            if let editor {
                NSWorkspace.shared.open([url], withApplicationAt: editor, configuration: configuration)
            } else {
                NSWorkspace.shared.open(url)
            }
        } catch {
            NSApp.presentError(error)
        }
    }

    @objc func revealTokensFile(_ sender: Any?) {
        do {
            NSWorkspace.shared.activateFileViewerSelecting([try StyleStore.shared.editableTokensURL()])
        } catch {
            NSApp.presentError(error)
        }
    }

    private func stepFontScale(by offset: Int) {
        let store = StyleStore.shared
        store.settings.fontScale = Self.step(store.settings.fontScale, in: ReaderSettings.fontScaleSteps, by: offset)
    }

    private func stepMeasureScale(by offset: Int) {
        let store = StyleStore.shared
        store.settings.measureScale = Self.step(store.settings.measureScale, in: ReaderSettings.measureScaleSteps, by: offset)
    }

    private static func step(_ value: Double, in steps: [Double], by offset: Int) -> Double {
        let nearest = steps.enumerated().min { abs($0.element - value) < abs($1.element - value) }?.offset ?? 0
        return steps[min(max(nearest + offset, 0), steps.count - 1)]
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(reopenClosedTab(_:)) { return TabRouter.shared.canReopenClosedTab }
        if menuItem.action == #selector(selectTabByNumber(_:)) {
            guard let current = TabRouter.shared.currentWindow else { return false }
            let count = current.tabGroup?.windows.count ?? 1
            return menuItem.tag >= 9 || menuItem.tag <= count
        }
        if menuItem.action == #selector(chooseAppearance(_:)) {
            let current = StyleStore.shared.settings.appearance.rawValue
            menuItem.state = (menuItem.representedObject as? String) == current ? .on : .off
        }
        return true
    }

    // MARK: Menu

    private func makeMenu() -> NSMenu {
        let main = NSMenu()

        func submenu(_ title: String, _ build: (NSMenu) -> Void) {
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            let menu = NSMenu(title: title)
            build(menu)
            item.submenu = menu
            main.addItem(item)
        }
        @discardableResult
        func add(_ menu: NSMenu, _ title: String, _ action: Selector?, _ key: String = "",
                 _ modifiers: NSEvent.ModifierFlags = .command, target: AnyObject? = nil) -> NSMenuItem {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
            item.keyEquivalentModifierMask = modifiers
            item.target = target
            menu.addItem(item)
            return item
        }

        submenu("mdr") { menu in
            add(menu, "mdr에 관하여", #selector(NSApplication.orderFrontStandardAboutPanel(_:)))
            menu.addItem(.separator())
            add(menu, "mdr 가리기", #selector(NSApplication.hide(_:)), "h")
            add(menu, "기타 가리기", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option])
            add(menu, "모두 보기", #selector(NSApplication.unhideAllApplications(_:)))
            menu.addItem(.separator())
            add(menu, "mdr 종료", #selector(NSApplication.terminate(_:)), "q")
        }

        submenu("파일") { menu in
            add(menu, "새 탭", #selector(newTab(_:)), "t", target: self)
            add(menu, "열기…", #selector(NSDocumentController.openDocument(_:)), "o")
            add(menu, "빠르게 열기…", #selector(showLauncher(_:)), "p", [.command, .shift], target: self)
            let recent = add(menu, "최근 사용 열기", nil)
            let recentMenu = NSMenu(title: "최근 사용 열기")
            recentMenu.perform(NSSelectorFromString("_setMenuName:"), with: "NSRecentDocumentsMenu")
            add(recentMenu, "메뉴 지우기", #selector(NSDocumentController.clearRecentDocuments(_:)))
            recent.submenu = recentMenu
            add(menu, "닫은 탭 다시 열기", #selector(reopenClosedTab(_:)), "t", [.command, .shift], target: self)
            add(menu, "파일 복사", #selector(ReaderWindowController.copyDocumentFile(_:)), "c", [.command, .shift])
            menu.addItem(.separator())
            add(menu, "닫기", #selector(NSWindow.performClose(_:)), "w")
        }

        submenu("편집") { menu in
            add(menu, "복사", #selector(NSText.copy(_:)), "c")
            add(menu, "전체 선택", #selector(NSText.selectAll(_:)), "a")
            menu.addItem(.separator())
            let find = add(menu, "찾기…", #selector(NSTextView.performFindPanelAction(_:)), "f")
            find.tag = Int(NSFindPanelAction.showFindPanel.rawValue)
            let next = add(menu, "다음 찾기", #selector(NSTextView.performFindPanelAction(_:)), "g")
            next.tag = Int(NSFindPanelAction.next.rawValue)
            let previous = add(menu, "이전 찾기", #selector(NSTextView.performFindPanelAction(_:)), "g", [.command, .shift])
            previous.tag = Int(NSFindPanelAction.previous.rawValue)
        }

        submenu("보기") { menu in
            add(menu, "사이드바 보기/가리기", #selector(NSSplitViewController.toggleSidebar(_:)), "s", [.command, .control])
            add(menu, "돌아가기", #selector(ReaderViewController.goBack(_:)), "[")
            add(menu, "앞으로 가기", #selector(ReaderViewController.goForward(_:)), "]")
            menu.addItem(.separator())
            add(menu, "글자 크게", #selector(zoomIn(_:)), "+", target: self)
            add(menu, "글자 작게", #selector(zoomOut(_:)), "-", target: self)
            add(menu, "글자 기본 크기", #selector(zoomReset(_:)), "0", target: self)
            menu.addItem(.separator())
            add(menu, "본문 폭 넓게", #selector(widenMeasure(_:)), "]", [.command, .option], target: self)
            add(menu, "본문 폭 좁게", #selector(narrowMeasure(_:)), "[", [.command, .option], target: self)
            add(menu, "본문 폭 기본값", #selector(resetMeasure(_:)), "0", [.command, .option], target: self)
            menu.addItem(.separator())
            let appearance = add(menu, "모양", nil)
            let appearanceMenu = NSMenu(title: "모양")
            for (title, value) in [("시스템 설정 따르기", "system"), ("라이트", "light"), ("다크", "dark")] {
                add(appearanceMenu, title, #selector(chooseAppearance(_:)), target: self).representedObject = value
            }
            appearance.submenu = appearanceMenu
            menu.addItem(.separator())
            add(menu, "스타일 토큰 파일 열기", #selector(openTokensFile(_:)), ",", [.command, .option], target: self)
            add(menu, "스타일 토큰 파일을 Finder에서 보기", #selector(revealTokensFile(_:)), target: self)
            menu.addItem(.separator())
            add(menu, "전체 화면 시작/종료", #selector(NSWindow.toggleFullScreen(_:)), "f", [.command, .control])
        }

        submenu("윈도우") { menu in
            add(menu, "최소화", #selector(NSWindow.performMiniaturize(_:)), "m")
            add(menu, "확대/축소", #selector(NSWindow.performZoom(_:)))
            menu.addItem(.separator())
            add(menu, "다음 탭", #selector(showNextTab(_:)), "\t", .control, target: self)
            add(menu, "이전 탭", #selector(showPreviousTab(_:)), "\t", [.control, .shift], target: self)
            let tabs = add(menu, "탭으로 이동", nil)
            let tabsMenu = NSMenu(title: "탭으로 이동")
            for number in 1...8 {
                add(tabsMenu, "\(number)번째 탭", #selector(selectTabByNumber(_:)), "\(number)", target: self).tag = number
            }
            add(tabsMenu, "마지막 탭", #selector(selectTabByNumber(_:)), "9", target: self).tag = 9
            tabs.submenu = tabsMenu
            menu.addItem(.separator())
            add(menu, "모두 앞으로 가져오기", #selector(NSApplication.arrangeInFront(_:)))
            NSApp.windowsMenu = menu
        }

        return main
    }
}
