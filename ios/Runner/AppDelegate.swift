import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    // APNs → FCM (firebase_messaging)
    application.registerForRemoteNotifications()
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "NabooSharedFile") {
      SharedFilePlugin.register(with: registrar)
    }
  }
}

/// خطة الاستيراد (المرحلة 5): «فتح في نابو» لملف جدول من واتساب أو الملفات.
///
/// iOS يسلّم الملف عبر المشهد (scene). ننسخه إلى المؤقت ونحفظ مساره ثم ننبّه
/// Dart، وDart يسحبه بـ takePending (نفس قناة أندرويد) ويحذف النسخة بعد قراءتها.
final class SharedFilePlugin: NSObject, FlutterPlugin, FlutterSceneLifeCycleDelegate {
  private static let extensions: Set<String> = [
    "xlsx", "xlsm", "xls", "csv", "tsv", "txt", "db", "sqlite", "sqlite3",
    "docx", "ods", "htm", "html", "xml", "json", "vcf", "zip",
  ]
  private static let maxBytes = 25 * 1024 * 1024

  private var channel: FlutterMethodChannel?
  private var pendingPath: String?

  static func register(with registrar: FlutterPluginRegistrar) {
    let instance = SharedFilePlugin()
    let channel = FlutterMethodChannel(
      name: "naboo/shared_file", binaryMessenger: registrar.messenger())
    instance.channel = channel
    registrar.addMethodCallDelegate(instance, channel: channel)
    if #available(iOS 13.0, *) {
      registrar.addSceneDelegate(instance)
    }
    registrar.addApplicationDelegate(instance)
  }

  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    if call.method == "takePending" {
      let p = pendingPath
      pendingPath = nil
      result(p)
    } else {
      result(FlutterMethodNotImplemented)
    }
  }

  // MARK: المشهد

  @available(iOS 13.0, *)
  func scene(
    _ scene: UIScene, willConnectTo session: UISceneSession,
    options connectionOptions: UIScene.ConnectionOptions?
  ) -> Bool {
    guard let contexts = connectionOptions?.urlContexts else { return false }
    return take(contexts.map { $0.url })
  }

  @available(iOS 13.0, *)
  func scene(_ scene: UIScene, openURLContexts URLContexts: Set<UIOpenURLContext>) -> Bool {
    return take(URLContexts.map { $0.url })
  }

  // بلا مشاهد (احتياط).
  func application(
    _ application: UIApplication, open url: URL,
    options: [UIApplication.OpenURLOptionsKey: Any] = [:]
  ) -> Bool {
    return take([url])
  }

  private func take(_ urls: [URL]) -> Bool {
    guard
      let url = urls.first(where: {
        $0.isFileURL && SharedFilePlugin.extensions.contains($0.pathExtension.lowercased())
      })
    else { return false }
    let scoped = url.startAccessingSecurityScopedResource()
    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
    do {
      let dir = FileManager.default.temporaryDirectory.appendingPathComponent(
        "shared_import", isDirectory: true)
      try? FileManager.default.removeItem(at: dir)
      try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
      let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
      if let size = attrs[.size] as? Int, size > SharedFilePlugin.maxBytes { return true }
      let out = dir.appendingPathComponent(url.lastPathComponent)
      try FileManager.default.copyItem(at: url, to: out)
      // نسخة Inbox يضعها النظام: لا حاجة لها بعد النسخ.
      if url.path.contains("/Inbox/") { try? FileManager.default.removeItem(at: url) }
      pendingPath = out.path
      channel?.invokeMethod("onFile", arguments: nil)
    } catch {
      return false
    }
    return true
  }
}
