import Cocoa
import CoreVideo
import FlutterMacOS

// The engine's event loop only runs when it is pumped: what its other processes
// send, a finished frame included, wakes nothing here and waits for the next
// pump. A frame held back that way for part of a refresh can miss the Flutter
// frame it was made for, so while the page is in use the pump runs often enough
// to hand frames over soon after they arrive, and drops back once it is idle.
private let idlePumpInterval = 1.0 / 144.0
private let activePumpInterval = 1.0 / 500.0
private let pumpActivityWindow: CFTimeInterval = 0.5
private let generationResetThreshold: UInt64 = 256
private let queueStallGenerationThreshold: UInt64 = 120

@_silgen_name("probe_last_wheel_input_ns")
func probe_last_wheel_input_ns(_ view_id: Int32) -> UInt64

// LADYBIRD_LATENCY_PROBE=1 prints how long a scroll takes on its way to the
// screen, in two parts, every 60 scrolls it sees: from the wheel input reaching
// the engine to the first frame the engine hands over after it ("page"), and
// from there to Flutter taking that frame to draw it ("flutter": the wait for
// its next frame). The first frame after an input may be an earlier input's, so
// read the medians. Flutter's own part before the engine, and the display's after
// it, are not seen.
private let latencyProbeEnabled =
  ProcessInfo.processInfo.environment["LADYBIRD_LATENCY_PROBE"] == "1"

final class LatencyProbe {
  static let shared = LatencyProbe()
  private let lock = NSLock()
  private var seenInput: [Int32: UInt64] = [:]
  private var pending: [Int32: (input: UInt64, frame: UInt64)] = [:]
  private var page: [Double] = []
  private var flutter: [Double] = []

  private static func now() -> UInt64 { clock_gettime_nsec_np(CLOCK_UPTIME_RAW) }

  func frameArrived(viewId: Int32) {
    let input = probe_last_wheel_input_ns(viewId)
    let frame = Self.now()
    lock.lock()
    defer { lock.unlock() }
    guard input != 0, input != seenInput[viewId], pending[viewId] == nil else { return }
    seenInput[viewId] = input
    // A frame long after the input is not its answer.
    guard frame > input, frame - input < 500_000_000 else { return }
    pending[viewId] = (input, frame)
  }

  func frameSampled(viewId: Int32) {
    let sampled = Self.now()
    lock.lock()
    defer { lock.unlock() }
    guard let p = pending.removeValue(forKey: viewId), sampled >= p.frame else { return }
    page.append(Double(p.frame - p.input) / 1e6)
    flutter.append(Double(sampled - p.frame) / 1e6)
    guard page.count >= 60 else { return }
    func summary(_ values: [Double]) -> String {
      let sorted = values.sorted()
      let mean = values.reduce(0, +) / Double(values.count)
      return String(
        format: "median %.1f mean %.1f max %.1f ms", sorted[sorted.count / 2], mean,
        sorted.last ?? 0)
    }
    print(
      "[Ladybird][macOS][latency] n=\(page.count) page: \(summary(page)); flutter: \(summary(flutter))"
    )
    page.removeAll()
    flutter.removeAll()
  }
}

@_silgen_name("get_latest_pixel_buffer")
func get_latest_pixel_buffer(_ view_id: Int32) -> UnsafeMutableRawPointer?

@_silgen_name("tick_ladybird")
func tick_ladybird()

@_silgen_name("get_frame_generation")
func get_frame_generation(_ view_id: Int32) -> UInt64

@_silgen_name("set_frame_callback")
func set_frame_callback(
  _ view_id: Int32, _ callback: (@convention(c) (UnsafeMutableRawPointer?) -> Void)?,
  _ context: UnsafeMutableRawPointer?
)

class LadybirdTexture: NSObject, FlutterTexture {
  let viewId: Int32

  init(viewId: Int32) {
    self.viewId = viewId
  }

  func copyPixelBuffer() -> Unmanaged<CVPixelBuffer>? {
    guard let ptr = get_latest_pixel_buffer(viewId) else {
      return nil
    }
    if latencyProbeEnabled { LatencyProbe.shared.frameSampled(viewId: viewId) }
    let buffer = Unmanaged<CVPixelBuffer>.fromOpaque(ptr).takeRetainedValue()
    return Unmanaged.passRetained(buffer)
  }
}

class TextureContext {
  let registry: FlutterTextureRegistry
  let textureId: Int64
  let viewId: Int32
  let stateLock = NSLock()
  var frameNotifyQueued = false
  var queuedGeneration: UInt64 = 0
  var lastFrameGeneration: UInt64 = 0
  var isActive = true
  // Called on the main thread when the engine hands over a frame.
  var onFrame: (() -> Void)?
  var nativeFrameCallbacks: UInt64 = 0
  var queuedDrops: UInt64 = 0
  var deliveredFrames: UInt64 = 0

  init(registry: FlutterTextureRegistry, textureId: Int64, viewId: Int32) {
    self.registry = registry
    self.textureId = textureId
    self.viewId = viewId
  }
}

public class LadybirdPlugin: NSObject, FlutterPlugin {
  var textureRegistry: FlutterTextureRegistry?
  var runLoopObserver: CFRunLoopObserver?
  var displayLink: CVDisplayLink?
  var pumpTimer: Timer?
  private var lastPumpActivity: CFTimeInterval = 0
  private var inputMonitor: Any?
  var contextPtrs: [Int64: UnsafeMutableRawPointer] = [:]
  var activeTexturesForView: [Int32: Int64] = [:]
  private let pumpStateLock = NSLock()
  private var displayLinkTicks: UInt64 = 0
  private var pumpRequests: UInt64 = 0
  private var pumpExecutions: UInt64 = 0
  private var pumpInProgress = false
  private var pumpRequested = false

  private var pointerCapture: PointerCapture?
  private var momentumChannel: FlutterMethodChannel?

  public static func register(with registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(name: "ladybird", binaryMessenger: registrar.messenger)
    let instance = LadybirdPlugin()
    instance.textureRegistry = registrar.textures
    instance.pointerCapture = PointerCapture(messenger: registrar.messenger)
    instance.momentumChannel = FlutterMethodChannel(
      name: "ladybird/momentum", binaryMessenger: registrar.messenger)
    registrar.addMethodCallDelegate(instance, channel: channel)

    instance.startLadybirdLoop()
  }

  private func startLadybirdLoop() {
    let activities =
      CFRunLoopActivity.beforeSources.rawValue
      | CFRunLoopActivity.beforeWaiting.rawValue
      | CFRunLoopActivity.afterWaiting.rawValue

    let observer = CFRunLoopObserverCreateWithHandler(
      kCFAllocatorDefault,
      activities,
      true,
      0
    ) { [weak self] _, _ in
      guard let self, self.displayLink == nil else { return }
      self.requestLadybirdPump()
    }

    guard let observer else { return }
    CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
    runLoopObserver = observer
  }

  deinit {
    stopDisplayLink()
    stopPumpTimer()
    stopInputMonitor()
    if let observer = runLoopObserver {
      CFRunLoopRemoveObserver(CFRunLoopGetMain(), observer, .commonModes)
      runLoopObserver = nil
    }
  }

  private func updatePumpDriver() {
    let needsDisplayLink = !activeTexturesForView.isEmpty

    if needsDisplayLink {
      stopDisplayLink()
      startInputMonitor()
      if pumpTimer == nil {
        startPumpTimer(interval: idlePumpInterval)
      }
      requestLadybirdPump()
      return
    }

    stopDisplayLink()
    stopPumpTimer()
    stopInputMonitor()
  }

  // Replaces the pump timer there is, if any, with one at the given interval.
  private func startPumpTimer(interval: TimeInterval) {
    stopPumpTimer()

    let isActiveRate = interval == activePumpInterval
    let timer = Timer(timeInterval: interval, repeats: true) {
      [weak self] _ in
      guard let self else { return }
      if isActiveRate && CACurrentMediaTime() - self.lastPumpActivity > pumpActivityWindow {
        self.startPumpTimer(interval: idlePumpInterval)
      }
      self.requestLadybirdPump()
    }
    timer.tolerance = isActiveRate ? 0 : interval * 0.1
    RunLoop.main.add(timer, forMode: .common)
    pumpTimer = timer
  }

  // Input is about to reach the page, or a frame has just come from it.
  private func notePumpActivity() {
    lastPumpActivity = CACurrentMediaTime()
    if let pumpTimer, pumpTimer.timeInterval != activePumpInterval {
      startPumpTimer(interval: activePumpInterval)
    }
  }

  // Frames alone would speed the pump up only after the first one of a scroll had
  // already waited for the slow pump.
  private func startInputMonitor() {
    guard inputMonitor == nil else { return }

    let events: NSEvent.EventTypeMask = [
      .scrollWheel, .mouseMoved, .leftMouseDown, .leftMouseUp, .leftMouseDragged,
      .rightMouseDown, .rightMouseUp, .otherMouseDown, .otherMouseUp, .keyDown,
    ]
    inputMonitor = NSEvent.addLocalMonitorForEvents(matching: events) { [weak self] event in
      self?.notePumpActivity()
      self?.forwardScrollMomentum(event)
      return event
    }
  }

  // The momentum that follows a scroll on a trackpad is the system's own, made
  // to its curve and to the user's settings, and sent as scroll events. Flutter's
  // embedder drops them and leaves the glide to the framework, whose curves are
  // not macOS's. They are passed on, as Ladybird's own Qt frontend takes them,
  // for the page to scroll by. The event goes on to Flutter unchanged.
  private func forwardScrollMomentum(_ event: NSEvent) {
    guard event.type == .scrollWheel, event.momentumPhase != [] else { return }
    let phase: Int
    switch event.momentumPhase {
    case .began: phase = 1
    case .changed: phase = 2
    case .ended: phase = 3
    default: phase = 4
    }
    momentumChannel?.invokeMethod(
      "momentum",
      arguments: [
        "dx": Double(event.scrollingDeltaX),
        "dy": Double(event.scrollingDeltaY),
        "phase": phase,
        "time": event.timestamp,
      ])
  }

  private func stopInputMonitor() {
    if let inputMonitor {
      NSEvent.removeMonitor(inputMonitor)
    }
    inputMonitor = nil
  }

  private func stopPumpTimer() {
    pumpTimer?.invalidate()
    pumpTimer = nil
  }

  private func stopDisplayLink() {
    guard let displayLink else { return }
    CVDisplayLinkStop(displayLink)
    self.displayLink = nil
  }

  private func requestLadybirdPump() {
    pumpStateLock.lock()
    pumpRequests += 1
    if pumpInProgress {
      pumpRequested = true
      pumpStateLock.unlock()
      return
    }
    pumpInProgress = true
    pumpStateLock.unlock()

    while true {
      pumpStateLock.lock()
      pumpExecutions += 1
      pumpStateLock.unlock()

      tick_ladybird()

      pumpStateLock.lock()
      if pumpRequested {
        pumpRequested = false
        pumpStateLock.unlock()
        continue
      }
      pumpInProgress = false
      pumpStateLock.unlock()
      break
    }
  }

  public func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "createTexture":

      guard let registry = textureRegistry else {
        result(FlutterError(code: "UNAVAILABLE", message: "Texture registry is null", details: nil))
        return
      }

      guard let num = call.arguments as? NSNumber else {
        result(FlutterError(code: "INVALID_ARGS", message: "Expected view ID", details: nil))
        return
      }
      let viewId = num.int32Value

      let texture = LadybirdTexture(viewId: viewId)
      let textureId = registry.register(texture)

      let ctx = TextureContext(registry: registry, textureId: textureId, viewId: viewId)
      ctx.onFrame = { [weak self] in self?.notePumpActivity() }

      let ctxPtr = Unmanaged.passRetained(ctx).toOpaque()
      contextPtrs[textureId] = ctxPtr
      activeTexturesForView[viewId] = textureId
      updatePumpDriver()
      print("[Ladybird][macOS] createTexture view=\(viewId) textureId=\(textureId) ctx=\(ctxPtr)")

      let callback: @convention(c) (UnsafeMutableRawPointer?) -> Void = { contextPtr in
        guard let contextPtr = contextPtr else { return }
        let ctx = Unmanaged<TextureContext>.fromOpaque(contextPtr).takeUnretainedValue()

        let generation = get_frame_generation(ctx.viewId)
        if latencyProbeEnabled { LatencyProbe.shared.frameArrived(viewId: ctx.viewId) }

        ctx.stateLock.lock()
        ctx.nativeFrameCallbacks += 1
        if !ctx.isActive {
          ctx.stateLock.unlock()
          return
        }
        if generation != 0 && generation <= ctx.lastFrameGeneration {
          if generation < ctx.lastFrameGeneration {
            let delta = ctx.lastFrameGeneration - generation
            if delta > generationResetThreshold {
              print(
                "[Ladybird][macOS] generation reset detected for view \(ctx.viewId) (generation=\(generation) last=\(ctx.lastFrameGeneration)); accepting new sequence"
              )
            } else {
              print(
                "[Ladybird][macOS] dropping out-of-order frame for view \(ctx.viewId) (generation=\(generation) < last=\(ctx.lastFrameGeneration))"
              )
              ctx.stateLock.unlock()
              return
            }
          } else {
            ctx.stateLock.unlock()
            return
          }
        }
        if generation != 0 {
          ctx.lastFrameGeneration = generation
        }
        if ctx.frameNotifyQueued {
          if generation != 0 && generation > ctx.queuedGeneration + queueStallGenerationThreshold {
            print(
              "[Ladybird][macOS] queue stall detected for view \(ctx.viewId) (generation=\(generation) queuedAt=\(ctx.queuedGeneration)); resetting notify latch"
            )
            ctx.frameNotifyQueued = false
          }
        }
        if ctx.frameNotifyQueued {
          ctx.queuedDrops += 1
          if (ctx.queuedDrops % 120) == 1 {
            print(
              "[Ladybird][macOS] frame callback coalesced view=\(ctx.viewId) textureId=\(ctx.textureId) queuedDrops=\(ctx.queuedDrops) generation=\(generation)"
            )
          }
          ctx.stateLock.unlock()
          return
        }
        ctx.frameNotifyQueued = true
        ctx.queuedGeneration = generation

        if (ctx.nativeFrameCallbacks % 120) == 1 {
          print(
            "[Ladybird][macOS] native frame callback view=\(ctx.viewId) textureId=\(ctx.textureId) callbacks=\(ctx.nativeFrameCallbacks) generation=\(generation) queued=\(ctx.frameNotifyQueued)"
          )
        }
        ctx.stateLock.unlock()

        let textureId = ctx.textureId
        let reg = ctx.registry

        let deliverFrameAvailable = {
          ctx.stateLock.lock()
          let isActive = ctx.isActive
          ctx.frameNotifyQueued = false
          if isActive {
            ctx.deliveredFrames += 1
            if (ctx.deliveredFrames % 120) == 1 {
              print(
                "[Ladybird][macOS] textureFrameAvailable view=\(ctx.viewId) textureId=\(ctx.textureId) delivered=\(ctx.deliveredFrames) lastGeneration=\(ctx.lastFrameGeneration)"
              )
            }
          }
          ctx.stateLock.unlock()

          guard isActive else { return }
          ctx.onFrame?()
          reg.textureFrameAvailable(textureId)
        }

        if Thread.isMainThread {
          deliverFrameAvailable()
        } else {
          DispatchQueue.main.async(execute: deliverFrameAvailable)
        }
      }

      set_frame_callback(viewId, callback, ctxPtr)

      result(textureId)
    case "getTextureDiagnostics":
      guard let num = call.arguments as? NSNumber else {
        result(FlutterError(code: "INVALID_ARGS", message: "Expected texture ID", details: nil))
        return
      }

      let textureId = num.int64Value
      guard let ptr = contextPtrs[textureId] else {
        result(nil)
        return
      }

      let ctx = Unmanaged<TextureContext>.fromOpaque(ptr).takeUnretainedValue()
      ctx.stateLock.lock()
      let diagnostics: [String: Any] = [
        "textureId": textureId,
        "viewId": Int(ctx.viewId),
        "isActive": ctx.isActive,
        "frameNotifyQueued": ctx.frameNotifyQueued,
        "queuedGeneration": Int64(ctx.queuedGeneration),
        "lastFrameGeneration": Int64(ctx.lastFrameGeneration),
        "nativeFrameCallbacks": Int64(ctx.nativeFrameCallbacks),
        "queuedDrops": Int64(ctx.queuedDrops),
        "deliveredFrames": Int64(ctx.deliveredFrames),
      ]
      ctx.stateLock.unlock()

      pumpStateLock.lock()
      let driverDiagnostics: [String: Any] = [
        "displayLinkTicks": Int64(displayLinkTicks),
        "pumpRequests": Int64(pumpRequests),
        "pumpExecutions": Int64(pumpExecutions),
        "hasDisplayLink": displayLink != nil,
      ]
      pumpStateLock.unlock()

      result(diagnostics.merging(driverDiagnostics) { _, new in new })
    case "unregisterTexture":
      guard let registry = textureRegistry else {
        result(FlutterError(code: "UNAVAILABLE", message: "Texture registry is null", details: nil))
        return
      }
      guard let num = call.arguments as? NSNumber else {
        result(FlutterError(code: "INVALID_ARGS", message: "Expected texture ID", details: nil))
        return
      }
      let textureId = num.int64Value
      registry.unregisterTexture(textureId)
      print("[Ladybird][macOS] unregisterTexture textureId=\(textureId)")

      if let ptr = contextPtrs.removeValue(forKey: textureId) {
        let ctx = Unmanaged<TextureContext>.fromOpaque(ptr).takeRetainedValue()
        ctx.stateLock.lock()
        ctx.isActive = false
        ctx.frameNotifyQueued = false
        ctx.stateLock.unlock()

        if activeTexturesForView[ctx.viewId] == textureId {
          print(
            "[Ladybird][macOS] clearing frame callback for active view=\(ctx.viewId) textureId=\(textureId)"
          )
          set_frame_callback(ctx.viewId, nil, nil)
          activeTexturesForView.removeValue(forKey: ctx.viewId)
        } else {
          let active = activeTexturesForView[ctx.viewId] ?? -1
          print(
            "[Ladybird][macOS] keeping frame callback view=\(ctx.viewId) removedTexture=\(textureId) activeTexture=\(active)"
          )
        }

        self.updatePumpDriver()
      }

      result(nil)
    default:
      result(FlutterMethodNotImplemented)
    }
  }
}

/// Takes the mouse for a page that has locked the pointer: the system's pointer
/// stays where it is, hidden, and how the mouse moves is told to Dart.
final class PointerCapture {
  private let channel: FlutterMethodChannel
  private var monitor: Any?
  private var observers: [NSObjectProtocol] = []

  init(messenger: FlutterBinaryMessenger) {
    channel = FlutterMethodChannel(name: "ladybird/pointer_lock", binaryMessenger: messenger)
    channel.setMethodCallHandler { [weak self] call, result in
      switch call.method {
      case "lock":
        result(self?.lock() ?? false)
      case "unlock":
        self?.unlock()
        result(nil)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  deinit {
    unlock()
  }

  private func lock() -> Bool {
    if monitor != nil { return true }
    guard NSApp.isActive else { return false }
    CGAssociateMouseAndMouseCursorPosition(0)
    NSCursor.hide()
    monitor = NSEvent.addLocalMonitorForEvents(
      matching: [.mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged]
    ) { [weak self] event in
      if event.deltaX != 0 || event.deltaY != 0 {
        self?.channel.invokeMethod(
          "motion", arguments: [Double(event.deltaX), Double(event.deltaY)])
      }
      return event
    }
    // The mouse is given back whenever the user goes elsewhere.
    for name in [NSApplication.didResignActiveNotification, NSWindow.didResignKeyNotification] {
      observers.append(
        NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) {
          [weak self] _ in
          guard let self, self.monitor != nil else { return }
          self.unlock()
          self.channel.invokeMethod("released", arguments: nil)
        })
    }
    return true
  }

  private func unlock() {
    guard let installed = monitor else { return }
    NSEvent.removeMonitor(installed)
    monitor = nil
    observers.forEach(NotificationCenter.default.removeObserver)
    observers = []
    CGAssociateMouseAndMouseCursorPosition(1)
    NSCursor.unhide()
  }
}
