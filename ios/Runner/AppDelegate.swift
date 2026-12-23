import Darwin
import Flutter
import UIKit
import UniformTypeIdentifiers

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
  private let worker = DispatchQueue(label: "dev.shosai.pdf-save")
  private var pending: ((URL?) -> Void)?

  static func register(with registrar: FlutterPluginRegistrar) {
    let instance = UserDataSave()
    FlutterMethodChannel(
      name: "dev.shosai/user_data_save", binaryMessenger: registrar.messenger()
    ).setMethodCallHandler(instance.handle)
  }

  private func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    if call.method == "savePdfInFolder" {
      guard let args = call.arguments as? [String: String],
            let folder = args["folder"].flatMap({ Data(base64Encoded: $0) }),
            let stage = args["stage"] else {
        result(FlutterError(code: "save_unavailable", message: nil, details: nil))
        return
      }
      worker.async {
        do {
          try Self.savePdf(stage: stage, grant: folder)
          DispatchQueue.main.async { result(nil) }
        } catch {
          DispatchQueue.main.async { result(FlutterError(code: "save_failed", message: nil, details: nil)) }
        }
      }
      return
    }
    guard call.method == "save" || call.method == "pickPdfFolder" else {
      result(FlutterMethodNotImplemented)
      return
    }
    guard pending == nil,
          let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
            .first(where: { $0.activationState == .foregroundActive }),
          var presenter = scene.windows.first(where: \.isKeyWindow)?.rootViewController else {
      result(FlutterError(code: "save_unavailable", message: nil, details: nil))
      return
    }
    while let next = presenter.presentedViewController { presenter = next }
    let picker: UIDocumentPickerViewController
    if call.method == "pickPdfFolder" {
      picker = UIDocumentPickerViewController(forOpeningContentTypes: [.folder], asCopy: false)
      pending = { url in
        guard let url = url else { result(nil); return }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
          let grant = try url.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil)
          result(grant.base64EncodedString())
        } catch {
          result(FlutterError(code: "save_unavailable", message: nil, details: nil))
        }
      }
    } else {
      guard let path = call.arguments as? String else {
        result(FlutterError(code: "save_unavailable", message: nil, details: nil))
        return
      }
      picker = UIDocumentPickerViewController(forExporting: [URL(fileURLWithPath: path)], asCopy: true)
      pending = { result($0 != nil) }
    }
    picker.delegate = self
    presenter.present(picker, animated: true)
  }

  func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
    finish(urls.first)
  }

  func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
    finish(nil)
  }

  private func finish(_ url: URL?) {
    let result = pending
    pending = nil
    result?(url)
  }

  private static func savePdf(stage: String, grant: Data) throws {
    var stale = false
    let folder = try URL(resolvingBookmarkData: grant, options: .withoutUI,
      relativeTo: nil, bookmarkDataIsStale: &stale)
    let scoped = folder.startAccessingSecurityScopedResource()
    defer { if scoped { folder.stopAccessingSecurityScopedResource() } }
    var coordinationError: NSError?
    var writeError: Error?
    NSFileCoordinator().coordinate(writingItemAt: folder, options: [], error: &coordinationError) { folder in
      do { try publishPdf(stage: stage, in: folder) }
      catch { writeError = error }
    }
    if let error = writeError { throw error }
    if let error = coordinationError { throw error }
  }

  private static func publishPdf(stage: String, in folder: URL) throws {
    func failure() -> NSError { NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
    let input = open(stage, O_RDONLY)
    guard input >= 0 else { throw failure() }
    defer { close(input) }
    var template = Array(folder.appendingPathComponent(".shosai-export-XXXXXX").path.utf8CString)
    let output = mkstemp(&template)
    guard output >= 0 else { throw failure() }
    var published = false
    defer { if !published { unlink(template) } }
    if fcopyfile(input, output, nil, copyfile_flags_t(COPYFILE_DATA)) != 0 {
      let error = failure()
      close(output)
      throw error
    }
    guard close(output) == 0 else { throw failure() }
    // Only an exclusive rename can publish. A collision never opens the
    // existing file, even if it is a link or the source PDF itself.
    for index in 0..<1000 {
      let suffix = index == 0 ? "" : " (\(index))"
      let target = folder.appendingPathComponent("shosai-annotated\(suffix).pdf").path
      if renamex_np(template, target, UInt32(RENAME_EXCL)) == 0 {
        published = true
        return
      }
      if errno != EEXIST { throw failure() }
    }
    throw NSError(domain: NSPOSIXErrorDomain, code: Int(EEXIST))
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
      url.isFileURL && ["epub", "pdf", "cbz", "cbr"].contains(url.pathExtension.lowercased())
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
