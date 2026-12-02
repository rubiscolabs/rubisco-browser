// Shows the engine's frames in Flutter textures and drives its event loop, as
// the macOS plugin does. Starting the helper extensions is the app's part, see
// ../App/LadybirdHelperHost.m.

import CoreVideo
import Flutter
import QuartzCore
import UIKit

private let pumpInterval = 1.0 / 120.0

@_silgen_name("get_latest_pixel_buffer")
private func get_latest_pixel_buffer(_ view_id: Int32) -> UnsafeMutableRawPointer?

@_silgen_name("tick_ladybird")
private func tick_ladybird()

@_silgen_name("get_frame_generation")
private func get_frame_generation(_ view_id: Int32) -> UInt64

@_silgen_name("set_frame_callback")
private func set_frame_callback(
  _ view_id: Int32, _ callback: (@convention(c) (UnsafeMutableRawPointer?) -> Void)?,
  _ context: UnsafeMutableRawPointer?
)

private final class LadybirdTexture: NSObject, FlutterTexture {
  let viewId: Int32

  init(viewId: Int32) {
    self.viewId = viewId
  }

  func copyPixelBuffer() -> Unmanaged<CVPixelBuffer>? {
    guard let pointer = get_latest_pixel_buffer(viewId) else { return nil }
    let buffer = Unmanaged<CVPixelBuffer>.fromOpaque(pointer).takeRetainedValue()
    return Unmanaged.passRetained(buffer)
  }
}

private final class TextureContext {
  let registry: FlutterTextureRegistry
  let textureId: Int64
  let viewId: Int32
  private let lock = NSLock()
  private var notifyQueued = false
  private var lastGeneration: UInt64 = 0
  var isActive = true
  private(set) var deliveredFrames: UInt64 = 0

  init(registry: FlutterTextureRegistry, textureId: Int64, viewId: Int32) {
    self.registry = registry
    self.textureId = textureId
    self.viewId = viewId
  }

  // The engine has a new frame. Tells Flutter once per frame, on the main
  // thread, however many times the engine says so meanwhile.
  func frameArrived() {
    let generation = get_frame_generation(viewId)
    lock.lock()
    let skip = !isActive || notifyQueued || (generation != 0 && generation == lastGeneration)
    if !skip {
      notifyQueued = true
      lastGeneration = generation
    }
    lock.unlock()
    if skip { return }

    let deliver = { [self] in
      lock.lock()
      notifyQueued = false
      let active = isActive
      if active { deliveredFrames += 1 }
      lock.unlock()
      if active { registry.textureFrameAvailable(textureId) }
    }
    if Thread.isMainThread {
      deliver()
    } else {
      DispatchQueue.main.async(execute: deliver)
    }
  }

  var diagnostics: [String: Any] {
    lock.lock()
    defer { lock.unlock() }
    return [
      "textureId": textureId,
      "viewId": Int(viewId),
      "isActive": isActive,
      "lastFrameGeneration": Int64(lastGeneration),
      "deliveredFrames": Int64(deliveredFrames),
    ]
  }
}

public class LadybirdPlugin: NSObject, FlutterPlugin {
  private let textureRegistry: FlutterTextureRegistry
  private var pumpTimer: Timer?
  private var contexts: [Int64: Unmanaged<TextureContext>] = [:]
  private var activeTextures: [Int32: Int64] = [:]
  private var pumping = false

  private init(textureRegistry: FlutterTextureRegistry) {
    self.textureRegistry = textureRegistry
    super.init()
  }

  public static func register(with registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(name: "ladybird", binaryMessenger: registrar.messenger())
    let instance = LadybirdPlugin(textureRegistry: registrar.textures())
    registrar.addMethodCallDelegate(instance, channel: channel)

    // An app in the background gets no frames to show and should not spin.
    let center = NotificationCenter.default
    center.addObserver(
      instance, selector: #selector(stopPump),
      name: UIApplication.didEnterBackgroundNotification, object: nil)
    center.addObserver(
      instance, selector: #selector(updatePump),
      name: UIApplication.willEnterForegroundNotification, object: nil)
  }

  @objc private func updatePump() {
    guard !activeTextures.isEmpty else {
      stopPump()
      return
    }
    guard pumpTimer == nil else { return }
    let timer = Timer(timeInterval: pumpInterval, repeats: true) { [weak self] _ in
      self?.tick()
    }
    RunLoop.main.add(timer, forMode: .common)
    pumpTimer = timer
    tick()
  }

  @objc private func stopPump() {
    pumpTimer?.invalidate()
    pumpTimer = nil
  }

  private func tick() {
    // The engine can run a nested loop, from which this would be entered again.
    if pumping { return }
    pumping = true
    tick_ladybird()
    pumping = false
  }

  public func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "createTexture":
      guard let number = call.arguments as? NSNumber else {
        result(FlutterError(code: "INVALID_ARGS", message: "Expected view ID", details: nil))
        return
      }
      let viewId = number.int32Value
      let textureId = textureRegistry.register(LadybirdTexture(viewId: viewId))
      let context = Unmanaged.passRetained(
        TextureContext(registry: textureRegistry, textureId: textureId, viewId: viewId))
      contexts[textureId] = context
      activeTextures[viewId] = textureId
      set_frame_callback(
        viewId,
        { pointer in
          guard let pointer else { return }
          Unmanaged<TextureContext>.fromOpaque(pointer).takeUnretainedValue().frameArrived()
        }, context.toOpaque())
      updatePump()
      result(textureId)

    case "unregisterTexture":
      guard let number = call.arguments as? NSNumber else {
        result(FlutterError(code: "INVALID_ARGS", message: "Expected texture ID", details: nil))
        return
      }
      let textureId = number.int64Value
      textureRegistry.unregisterTexture(textureId)
      if let context = contexts.removeValue(forKey: textureId) {
        let value = context.takeUnretainedValue()
        value.isActive = false
        if activeTextures[value.viewId] == textureId {
          set_frame_callback(value.viewId, nil, nil)
          activeTextures.removeValue(forKey: value.viewId)
        }
        context.release()
        updatePump()
      }
      result(nil)

    case "getTextureDiagnostics":
      guard let number = call.arguments as? NSNumber else {
        result(FlutterError(code: "INVALID_ARGS", message: "Expected texture ID", details: nil))
        return
      }
      result(contexts[number.int64Value]?.takeUnretainedValue().diagnostics)

    default:
      result(FlutterMethodNotImplemented)
    }
  }
}
