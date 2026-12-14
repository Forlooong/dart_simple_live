import AVFoundation
import UIKit
import Flutter
import UserNotifications
import workmanager_apple

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  private var livePictureInPicture: AnyObject?

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    UNUserNotificationCenter.current().delegate = self
    WorkmanagerPlugin.setPluginRegistrantCallback { registry in
      GeneratedPluginRegistrant.register(with: registry)
    }
    WorkmanagerPlugin.registerPeriodicTask(
      withIdentifier: "com.xycz.simple-live.selected-rooms", frequency: NSNumber(value: 900)
    )
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    // Configure the main player even when PiP isn't used. The audio output
    // activates the session at playback time, not when the app is launched.
    do {
      try AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
    } catch {
      NSLog("Could not configure the playback audio session")
    }
    if #available(iOS 15.0, *) {
      let video = LiveVideoRegistry(registry: engineBridge.pluginRegistry)
      GeneratedPluginRegistrant.register(with: video)
      livePictureInPicture = LivePictureInPicture(
        video: video, messenger: engineBridge.applicationRegistrar.messenger())
    } else {
      GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    }
  }

}
