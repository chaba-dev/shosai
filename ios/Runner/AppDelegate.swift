import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "FolderLocations") {
      _ = FolderLocations(messenger: registrar.messenger())
    }
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "OpenedDocuments") {
      OpenedDocuments.register(with: registrar)
    }
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "UserDataSave") {
      UserDataSave.register(with: registrar)
    }
  }
}

final class UserDataSave: NSObject, UIDocumentPickerDelegate {
  private var pending: FlutterResult?

  static func register(with registrar: FlutterPluginRegistrar) {
    let instance = UserDataSave()
    FlutterMethodChannel(
      name: "dev.shosai/user_data_save", binaryMessenger: registrar.messenger()
    ).setMethodCallHandler(instance.handle)
  }

  private func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    guard call.method == "save" else { result(FlutterMethodNotImplemented); return }
    guard pending == nil, let path = call.arguments as? String,
          let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
            .first(where: { $0.activationState == .foregroundActive }),
          var presenter = scene.windows.first(where: \.isKeyWindow)?.rootViewController else {
      result(FlutterError(code: "save_unavailable", message: nil, details: nil))
      return
    }
    while let next = presenter.presentedViewController { presenter = next }
    pending = result
    let picker = UIDocumentPickerViewController(forExporting: [URL(fileURLWithPath: path)], asCopy: true)
    picker.delegate = self
    presenter.present(picker, animated: true)
  }

  func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
    finish(!urls.isEmpty)
  }

  func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
    finish(false)
  }

  private func finish(_ saved: Bool) {
    let result = pending
    pending = nil
    result?(saved)
  }
}

/// Books another app hands Shōsai: "Open in Shōsai" in the share sheet, or
/// Share from Files. With LSSupportsOpeningDocumentsInPlace off, iOS copies
/// each book into Documents/Inbox before the scene hears of it, so Dart gets
/// a plain path it can import and then delete.
final class OpenedDocuments: NSObject, FlutterSceneLifeCycleDelegate {
  private let channel: FlutterMethodChannel
  /// Native owns every arrival until Dart takes it, even between listeners.
  private var pending: [String] = []

  static func register(with registrar: FlutterPluginRegistrar) {
    let instance = OpenedDocuments(
      channel: FlutterMethodChannel(
        name: "dev.shosai/opened_documents",
        binaryMessenger: registrar.messenger()))
    instance.channel.setMethodCallHandler(instance.handle)
    registrar.addSceneDelegate(instance)
  }

  private init(channel: FlutterMethodChannel) {
    self.channel = channel
  }

  private func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "takePending":
      result(pending)
      pending = []
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  /// Takes the books among [contexts]; anything else is left to others.
  private func receive(_ contexts: Set<UIOpenURLContext>) -> Bool {
    let paths = contexts.map(\.url).filter { url in
      url.isFileURL && ["epub", "pdf", "cbz", "cbr", "fb2", "txt", "md", "markdown"]
        .contains(url.pathExtension.lowercased())
    }.map(\.path)
    if paths.isEmpty { return false }
    for path in paths where !pending.contains(path) {
      pending.append(path)
    }
    // This is only a wake-up hint. If Dart has no handler, the paths remain
    // pending and its next listener takes them during startup.
    channel.invokeMethod("opened", arguments: nil)
    return true
  }

  func scene(
    _ scene: UIScene,
    willConnectTo session: UISceneSession,
    options connectionOptions: UIScene.ConnectionOptions?
  ) -> Bool {
    return receive(connectionOptions?.urlContexts ?? [])
  }

  func scene(_ scene: UIScene, openURLContexts URLContexts: Set<UIOpenURLContext>) -> Bool {
    return receive(URLContexts)
  }
}
