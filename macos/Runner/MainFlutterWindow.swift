import Cocoa
import FlutterMacOS
import Security

class MainFlutterWindow: NSWindow {
  private var pasteKeyMonitor: Any?
  private var commandSeenInEventStream = false
  private var pasteChannel: FlutterMethodChannel?
  private var custodyChannel: FlutterMethodChannel?
  private static var menuChannel: FlutterMethodChannel?
  private static let custodyService = "com.afreto.onenote.contentkey"

  static func dispatchMenuCommand(_ command: String) {
    NSLog("onenote: menu command \(command)")
    menuChannel?.invokeMethod(command, arguments: nil)
  }

  override func awakeFromNib() {
    self.isRestorable = false
    let flutterViewController = FlutterViewController()
    let windowFrame = self.frame
    self.contentViewController = flutterViewController
    self.setFrame(windowFrame, display: true)
    _ = flutterViewController.view
    flutterViewController.viewWillAppear()
    self.initialFirstResponder = flutterViewController.view
    self.makeFirstResponder(flutterViewController.view)

    RegisterGeneratedPlugins(registry: flutterViewController)

    pasteChannel = FlutterMethodChannel(
      name: "onenote/synthetic_paste",
      binaryMessenger: flutterViewController.engine.binaryMessenger)
    Self.menuChannel = FlutterMethodChannel(
      name: "onenote/menu",
      binaryMessenger: flutterViewController.engine.binaryMessenger)
    custodyChannel = FlutterMethodChannel(
      name: "onenote/key_custody",
      binaryMessenger: flutterViewController.engine.binaryMessenger)
    custodyChannel?.setMethodCallHandler { call, result in
      Self.handleKeyCustody(call, result)
    }
    pasteKeyMonitor = NSEvent.addLocalMonitorForEvents(
      matching: [.keyDown, .keyUp, .flagsChanged]
    ) { [weak self] event in
      guard let self = self else { return event }
      if event.type == .flagsChanged {
        self.commandSeenInEventStream = event.modifierFlags.contains(.command)
        return event
      }
      let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
      guard flags.contains(.command),
        let key = event.charactersIgnoringModifiers?.lowercased(),
        key == "v" || key == "a" || key == "c" || key == "x" || key == "z",
        !self.commandSeenInEventStream
      else { return event }
      if event.type == .keyDown {
        let method: String
        switch key {
        case "v": method = "paste"
        case "a": method = "selectAll"
        case "c": method = "copy"
        case "x": method = "cut"
        default: method = flags.contains(.shift) ? "redo" : "undo"
        }
        NSLog("onenote: synthetic Cmd+\(key.uppercased()) intercepted, dispatching \(method)")
        self.pasteChannel?.invokeMethod(method, arguments: nil)
      }
      return nil
    }

    super.awakeFromNib()
  }

  override func becomeKey() {
    super.becomeKey()
    if let flutterView = contentViewController?.view,
      firstResponder !== flutterView
    {
      makeFirstResponder(flutterView)
    }
  }

  deinit {
    if let monitor = pasteKeyMonitor {
      NSEvent.removeMonitor(monitor)
    }
  }

  private static func custodyQuery(_ account: String) -> [String: Any] {
    [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: custodyService,
      kSecAttrAccount as String: account,
    ]
  }

  private static func custodyFailure(_ status: OSStatus, _ method: String) -> FlutterError {
    let message = SecCopyErrorMessageString(status, nil) as String? ?? "unknown"
    NSLog("onenote: key custody \(method) failed, status=\(status), msg=\(message)")
    return FlutterError(code: "keychain_\(status)", message: message, details: nil)
  }

  private static func handleKeyCustody(_ call: FlutterMethodCall, _ result: FlutterResult) {
    let args = call.arguments as? [String: Any] ?? [:]
    switch call.method {
    case "put":
      guard let account = args["account"] as? String,
        let payload = args["payload"] as? String
      else {
        result(custodyFailure(errSecParam, "put"))
        return
      }
      let query = custodyQuery(account)
      SecItemDelete(query as CFDictionary)
      var attrs = query
      attrs[kSecAttrLabel as String] = "onenote 内容密钥"
      attrs[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
      attrs[kSecValueData as String] = Data(payload.utf8)
      let status = SecItemAdd(attrs as CFDictionary, nil)
      if status == errSecSuccess {
        NSLog("onenote: key custody put ok, account=\(account)")
        result(true)
      } else {
        result(custodyFailure(status, "put"))
      }
    case "take":
      guard let account = args["account"] as? String else {
        result(custodyFailure(errSecParam, "take"))
        return
      }
      var query = custodyQuery(account)
      query[kSecReturnData as String] = true
      query[kSecMatchLimit as String] = kSecMatchLimitOne
      var out: CFTypeRef?
      let status = SecItemCopyMatching(query as CFDictionary, &out)
      if status == errSecItemNotFound {
        NSLog("onenote: key custody take miss, account=\(account)")
        result(nil)
      } else if status == errSecSuccess, let data = out as? Data {
        NSLog("onenote: key custody take hit, account=\(account), bytes=\(data.count)")
        result(String(data: data, encoding: .utf8))
      } else {
        result(custodyFailure(status, "take"))
      }
    case "has":
      guard let account = args["account"] as? String else {
        result(custodyFailure(errSecParam, "has"))
        return
      }
      var query = custodyQuery(account)
      query[kSecReturnAttributes as String] = true
      query[kSecMatchLimit as String] = kSecMatchLimitOne
      var out: CFTypeRef?
      let status = SecItemCopyMatching(query as CFDictionary, &out)
      result(status == errSecSuccess)
    case "drop":
      guard let account = args["account"] as? String else {
        result(custodyFailure(errSecParam, "drop"))
        return
      }
      let status = SecItemDelete(custodyQuery(account) as CFDictionary)
      NSLog("onenote: key custody drop, account=\(account), status=\(status)")
      result(true)
    case "dropSpace":
      guard let prefix = args["prefix"] as? String else {
        result(custodyFailure(errSecParam, "dropSpace"))
        return
      }
      let all: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: custodyService,
        kSecMatchLimit as String: kSecMatchLimitAll,
        kSecReturnAttributes as String: true,
      ]
      var out: CFTypeRef?
      let status = SecItemCopyMatching(all as CFDictionary, &out)
      var dropped = 0
      if status == errSecSuccess, let items = out as? [[String: Any]] {
        for item in items {
          guard let account = item[kSecAttrAccount as String] as? String,
            account.hasPrefix(prefix)
          else { continue }
          if SecItemDelete(custodyQuery(account) as CFDictionary) == errSecSuccess {
            dropped += 1
          }
        }
      }
      NSLog("onenote: key custody dropSpace, prefix=\(prefix), dropped=\(dropped)")
      result(dropped)
    default:
      result(FlutterMethodNotImplemented)
    }
  }
}
