import Cocoa
import FlutterMacOS

@main
class AppDelegate: FlutterAppDelegate {
  private var backgroundActivity: NSObjectProtocol?

  override func applicationDidFinishLaunching(_ notification: Notification) {
    backgroundActivity = ProcessInfo.processInfo.beginActivity(
      options: .userInitiatedAllowingIdleSystemSleep,
      reason: "后台同步与更新下载需保持运行, 禁用 App Nap")
    super.applicationDidFinishLaunching(notification)
  }

  override func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
    return true
  }

  override func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
    return true
  }

  @objc func onenoteMenuCommand(_ sender: NSMenuItem) {
    guard let command = sender.representedObject as? String else { return }
    MainFlutterWindow.dispatchMenuCommand(command)
  }
}
