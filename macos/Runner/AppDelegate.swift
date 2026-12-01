import Cocoa
import FlutterMacOS

@main
class AppDelegate: FlutterAppDelegate {
  // The engine runs with no window of its own: every browser window is made by
  // Dart with Flutter's windowing API, which needs the engine never to have had
  // a view that was not made that way. So there is no window in MainMenu.xib
  // either, and no window is more the app than another.
  private var engine: FlutterEngine?
  private var channel: FlutterMethodChannel?

  // Links that were opened with the app before Dart could take them, and
  // whether it can now.
  private var pendingURLs: [String] = []
  private var dartIsReady = false

  override func applicationDidFinishLaunching(_ notification: Notification) {
    let engine = FlutterEngine(name: "Rubisco Browser", project: nil)
    RegisterGeneratedPlugins(registry: engine)
    engine.run(withEntrypoint: nil)
    self.engine = engine

    // What Dart needs of the system as a browser.
    let channel = FlutterMethodChannel(
      name: "rubisco/platform", binaryMessenger: engine.binaryMessenger)
    channel.setMethodCallHandler { [weak self] call, result in
      switch call.method {
      case "takePendingUrls":
        // From here on Dart is told of links as they come.
        self?.dartIsReady = true
        result(self?.pendingURLs ?? [])
        self?.pendingURLs.removeAll()
      case "isDefaultBrowser":
        result(Self.isDefaultBrowser())
      case "requestDefaultBrowser":
        Self.requestDefaultBrowser(result)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
    self.channel = channel
  }

  // Links, and the pages of the disk that this is the app for, which the
  // system hands over as the app is opened with them or while it runs.
  override func application(_ application: NSApplication, open urls: [URL]) {
    super.application(application, open: urls)
    for url in urls {
      let address = url.absoluteString
      if dartIsReady, let channel = channel {
        channel.invokeMethod("openUrl", arguments: address)
      } else {
        pendingURLs.append(address)
      }
    }
  }

  // Whether the system sends web addresses here.
  private static func isDefaultBrowser() -> Bool {
    guard let web = URL(string: "https://www.example.com"),
      let application = NSWorkspace.shared.urlForApplication(toOpen: web)
    else { return false }
    return Bundle(url: application)?.bundleIdentifier == Bundle.main.bundleIdentifier
  }

  // Makes this the browser for web addresses, which the system asks the user to
  // allow. Answers whether it now is.
  private static func requestDefaultBrowser(_ result: @escaping FlutterResult) {
    if isDefaultBrowser() {
      result(true)
      return
    }
    let workspace = NSWorkspace.shared
    let application = Bundle.main.bundleURL
    workspace.setDefaultApplication(at: application, toOpenURLsWithScheme: "http") { error in
      if error != nil {
        DispatchQueue.main.async { result(false) }
        return
      }
      workspace.setDefaultApplication(at: application, toOpenURLsWithScheme: "https") { error in
        DispatchQueue.main.async { result(error == nil && isDefaultBrowser()) }
      }
    }
  }

  // Dart quits the app when its last window closes. AppKit deciding that itself
  // would quit in the moment where a window being replaced has gone and the one
  // replacing it has yet to draw, and so is not yet on screen.
  override func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
    return false
  }

  override func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
    return true
  }
}
