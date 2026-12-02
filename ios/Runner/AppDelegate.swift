import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  func didInitializeImplicitFlutterEngine(
    _ engineBridge: FlutterImplicitEngineBridge
  ) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    // 应用内 VR 球面播放的 PlatformView 工厂（见 VRSphericalPlayer.swift）。
    if let registrar = engineBridge.pluginRegistry.registrar(
      forPlugin: "VRSphericalPlugin"
    ) {
      VRSphericalPlugin.register(with: registrar)
    }
  }

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }
}
