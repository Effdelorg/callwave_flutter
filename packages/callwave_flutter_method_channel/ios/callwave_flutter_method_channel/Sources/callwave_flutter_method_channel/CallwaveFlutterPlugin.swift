import Foundation
import Flutter
import UserNotifications

public class CallwaveFlutterPlugin: NSObject, FlutterPlugin, FlutterStreamHandler {
  private static var backgroundFlutterPluginRegistrant:
    ((FlutterPluginRegistry) -> Void)?

  // One CallKit provider and call state per process, shared by every Flutter
  // engine (main UI engine and background engines), like Android's
  // CallwaveRuntime. A second CXProvider would not own the reported call.
  // Created on first plugin registration, which happens on the main thread.
  private static let sharedEventBridge = EventStreamBridge(bufferStore: EventBufferStore())
  private static let sharedCallManager = IOSCallManager(
    eventBridge: sharedEventBridge,
    activeCallRegistry: ActiveCallRegistry()
  )
  private static let sharedNotificationDelegateProxy = NotificationDelegateProxy()
  private static var attachedEngineCount = 0

  private var eventBridge: EventStreamBridge { Self.sharedEventBridge }
  private var callManager: IOSCallManager { Self.sharedCallManager }
  private lazy var methodHandler = CallwaveMethodHandler(callManager: callManager)
  private var eventSinkToken: Int?
  /// Whether this engine listened to call events (drives call UI). Headless
  /// background engines never do.
  private var isUiEngine = false

  public static func register(with registrar: FlutterPluginRegistrar) {
    let instance = CallwaveFlutterPlugin()
    registrar.publish(instance)
    attachedEngineCount += 1
    installNotificationHandling()

    let methodChannel = FlutterMethodChannel(
      name: "callwave_flutter/methods",
      binaryMessenger: registrar.messenger()
    )
    registrar.addMethodCallDelegate(instance, channel: methodChannel)

    let eventChannel = FlutterEventChannel(
      name: "callwave_flutter/events",
      binaryMessenger: registrar.messenger()
    )
    eventChannel.setStreamHandler(instance)
  }

  /// Registers plugins for the headless Flutter engine used during background
  /// decline validation. Call from AppDelegate if your decline validator uses
  /// Flutter plugins (e.g. secure storage). Pass `nil` to clear.
  public static func setBackgroundFlutterPluginRegistrant(
    _ callback: ((FlutterPluginRegistry) -> Void)?
  ) {
    backgroundFlutterPluginRegistrant = callback
  }

  static func registerPluginsForBackgroundEngine(
    _ registry: FlutterPluginRegistry
  ) {
    if let backgroundFlutterPluginRegistrant {
      backgroundFlutterPluginRegistrant(registry)
      return
    }
    registerGeneratedPluginsForBackgroundEngine(registry)
  }

  private static func registerGeneratedPluginsForBackgroundEngine(
    _ registry: FlutterPluginRegistry
  ) {
    let selector = NSSelectorFromString("registerWithRegistry:")
    guard let generatedPluginRegistrantClass = generatedPluginRegistrantClass() else {
      return
    }
    let generatedPluginRegistrantObject = generatedPluginRegistrantClass as AnyObject
    guard generatedPluginRegistrantObject.responds(to: selector) else {
      return
    }
    _ = generatedPluginRegistrantObject.perform(selector, with: registry)
  }

  private static func generatedPluginRegistrantClass() -> AnyClass? {
    for candidate in generatedPluginRegistrantClassNames() {
      if let generatedPluginRegistrantClass = NSClassFromString(candidate) {
        return generatedPluginRegistrantClass
      }
    }
    return nil
  }

  private static func generatedPluginRegistrantClassNames() -> [String] {
    var candidates = ["GeneratedPluginRegistrant"]
    if let bundleName = Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String {
      candidates.append("\(normalizedSwiftModuleName(bundleName)).GeneratedPluginRegistrant")
    }
    if let executableName = Bundle.main.object(forInfoDictionaryKey: "CFBundleExecutable") as? String {
      candidates.append("\(normalizedSwiftModuleName(executableName)).GeneratedPluginRegistrant")
    }
    return Array(NSOrderedSet(array: candidates)) as? [String] ?? candidates
  }

  private static func normalizedSwiftModuleName(_ value: String) -> String {
    let invalidCharacters = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "_")).inverted
    let components = value.components(separatedBy: invalidCharacters).filter { !$0.isEmpty }
    return components.joined(separator: "_")
  }

  private static func installNotificationHandling() {
    // Installed once: a second proxy would chain to the first and handle each
    // notification response twice.
    guard sharedNotificationDelegateProxy.responseHandler == nil else { return }
    sharedNotificationDelegateProxy.responseHandler = { response in
      sharedCallManager.handleNotificationResponse(response: response)
    }
    sharedNotificationDelegateProxy.install()
  }

  public func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    methodHandler.handle(call, result: result)
  }

  public func onListen(withArguments arguments: Any?, eventSink events: @escaping FlutterEventSink) -> FlutterError? {
    eventBridge.detach(token: eventSinkToken)
    eventSinkToken = eventBridge.attach(events)
    isUiEngine = true
    return nil
  }

  public func detachFromEngine(for registrar: FlutterPluginRegistrar) {
    eventBridge.detach(token: eventSinkToken)
    eventSinkToken = nil
    Self.attachedEngineCount = max(Self.attachedEngineCount - 1, 0)
    // The call manager is process-wide: a background engine going away must not
    // stop ringback for the call another engine is showing.
    if isUiEngine || Self.attachedEngineCount == 0 {
      callManager.stopOutgoingRingback()
    }
  }

  public func onCancel(withArguments arguments: Any?) -> FlutterError? {
    eventBridge.detach(token: eventSinkToken)
    eventSinkToken = nil
    return nil
  }
}
