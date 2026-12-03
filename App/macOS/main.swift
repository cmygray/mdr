import AppKit

LaunchClock.markMain()
let application = NSApplication.shared
// 처음 만든 문서 컨트롤러가 NSDocumentController.shared가 됩니다.
_ = MdrDocumentController()
let appDelegate = AppDelegate()
application.delegate = appDelegate
application.run()
