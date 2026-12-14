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
    // Tells Dart which App Group this build was signed with (see appGroupId()).
    let channel = FlutterMethodChannel(
      name: "stash/appgroup", binaryMessenger: engineBridge.applicationRegistrar.messenger())
    channel.setMethodCallHandler { call, result in
      if call.method == "id" {
        result(AppDelegate.appGroupId())
      } else {
        result(FlutterMethodNotImplemented)
      }
    }
  }

  /// AltStore and SideStore re-register App Groups under new names when they
  /// sign with a free Apple ID, and list the names they used in Info.plist as
  /// `ALTAppGroups`. Same lookup as `AppGroup.resolve()` in the share extension.
  static func appGroupId() -> String {
    let defaultId = "group.com.example.stash"
    let listed = (Bundle.main.object(forInfoDictionaryKey: "ALTAppGroups") as? [String]) ?? []
    return (listed + [defaultId]).first {
      FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: $0) != nil
    } ?? defaultId
  }
}
