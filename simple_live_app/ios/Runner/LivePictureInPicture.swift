import AVFoundation
import AVKit
import Flutter
import UIKit

/// The existing player keeps decoding and playing audio. AVKit consumes the
/// displayed video frames, so no signed URL, cookie or second stream is needed.
@available(iOS 15.0, *)
final class LivePictureInPicture: NSObject, AVPictureInPictureControllerDelegate,
  AVPictureInPictureSampleBufferPlaybackDelegate {
  private let video: LiveVideoRegistry
  private let channel: FlutterMethodChannel
  private let layer = AVSampleBufferDisplayLayer()
  private var controller: AVPictureInPictureController?
  private var pending: FlutterResult?
  private var timeout: DispatchWorkItem?
  private var readiness: NSKeyValueObservation?
  private var starting = false
  private var playing = false
  private var format: CMVideoFormatDescription?

  init(video: LiveVideoRegistry, messenger: FlutterBinaryMessenger) {
    self.video = video
    channel = FlutterMethodChannel(name: "simple_live/pip", binaryMessenger: messenger)
    super.init()
    video.onFrame = { [weak self] frame in self?.display(frame) }
    video.onRemoved = { [weak self] in self?.finish() }
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self = self else { result(false); return }
      switch call.method {
      case "available":
        result(AVPictureInPictureController.isPictureInPictureSupported())
      case "enter":
        self.enter(call.arguments, result: result)
      case "playing":
        self.playing = call.arguments as? Bool ?? false
        self.controller?.invalidatePlaybackState()
        result(true)
      case "close":
        self.finish()
        result(true)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  private func enter(_ arguments: Any?, result: @escaping FlutterResult) {
    guard controller == nil, AVPictureInPictureController.isPictureInPictureSupported(),
      let args = arguments as? [String: Any],
      let texture = args["textureId"] as? NSNumber,
      let window = UIApplication.shared.connectedScenes
        .compactMap({ $0 as? UIWindowScene })
        .first(where: { $0.activationState == .foregroundActive })?
        .windows.first(where: { $0.isKeyWindow }),
      video.selectTexture(texture.int64Value)
    else { result(false); return }

    do {
      let session = AVAudioSession.sharedInstance()
      try session.setCategory(.playback, mode: .moviePlayback)
      try session.setActive(true)
    } catch {
      video.clearSelection()
      result(false)
      return
    }

    pending = result
    playing = args["playing"] as? Bool ?? true
    layer.frame = window.bounds
    layer.videoGravity = .resizeAspect
    // Under the Flutter surface, which remains the only visible in-app video.
    window.layer.insertSublayer(layer, at: 0)
    let source = AVPictureInPictureController.ContentSource(
      sampleBufferDisplayLayer: layer, playbackDelegate: self)
    let pip = AVPictureInPictureController(contentSource: source)
    controller = pip
    pip.delegate = self
    pip.requiresLinearPlayback = true

    let deadline = DispatchWorkItem { [weak self, weak pip] in
      guard let self = self, self.controller === pip, self.pending != nil else { return }
      self.finish()
    }
    timeout = deadline
    DispatchQueue.main.asyncAfter(deadline: .now() + 5, execute: deadline)
    // A paused player may not deliver another frame. Reuse its current buffer,
    // then wait for AVKit to accept the layer without polling the player.
    readiness = pip.observe(\.isPictureInPicturePossible, options: [.new]) { [weak self] pip, _ in
      DispatchQueue.main.async { [weak self, weak pip] in
        guard let self = self, let pip = pip else { return }
        self.startIfReady(pip)
      }
    }
    video.publishSelectedFrame()
  }

  private func display(_ buffer: CVPixelBuffer) {
    guard let pip = controller else { return }
    if layer.status == .failed { layer.flush() }
    guard layer.isReadyForMoreMediaData else { return }
    if format == nil || !CMVideoFormatDescriptionMatchesImageBuffer(
      format!, imageBuffer: buffer) {
      var description: CMVideoFormatDescription?
      guard CMVideoFormatDescriptionCreateForImageBuffer(
        allocator: kCFAllocatorDefault, imageBuffer: buffer,
        formatDescriptionOut: &description) == noErr else { return }
      format = description
    }
    guard let format = format else { return }
    var timing = CMSampleTimingInfo(
      duration: .invalid, presentationTimeStamp: CMClockGetTime(CMClockGetHostTimeClock()),
      decodeTimeStamp: .invalid)
    var sample: CMSampleBuffer?
    guard CMSampleBufferCreateReadyWithImageBuffer(
      allocator: kCFAllocatorDefault, imageBuffer: buffer, formatDescription: format,
      sampleTiming: &timing, sampleBufferOut: &sample) == noErr,
      let frame = sample else { return }
    if let attachments = CMSampleBufferGetSampleAttachmentsArray(frame, createIfNecessary: true) {
      let first = unsafeBitCast(
        CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
      CFDictionarySetValue(first,
        Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
        Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
    }
    layer.enqueue(frame)
    if pending != nil { startIfReady(pip) }
  }

  private func startIfReady(_ pip: AVPictureInPictureController) {
    guard controller === pip, pending != nil, !starting, format != nil,
      pip.isPictureInPicturePossible else { return }
    starting = true
    readiness?.invalidate()
    readiness = nil
    pip.startPictureInPicture()
  }

  private func finish() {
    video.clearSelection()
    readiness?.invalidate()
    readiness = nil
    timeout?.cancel()
    timeout = nil
    let old = controller
    controller = nil
    old?.delegate = nil
    if starting || old?.isPictureInPictureActive == true { old?.stopPictureInPicture() }
    layer.flushAndRemoveImage()
    layer.removeFromSuperlayer()
    format = nil
    starting = false
    if let result = pending {
      pending = nil
      result(false)
    } else if old != nil {
      channel.invokeMethod("changed", arguments: false)
    }
  }

  func pictureInPictureControllerDidStartPictureInPicture(_ pip: AVPictureInPictureController) {
    guard controller === pip else { return }
    starting = false
    timeout?.cancel()
    timeout = nil
    let result = pending
    pending = nil
    channel.invokeMethod("changed", arguments: true)
    result?(true)
  }

  func pictureInPictureController(_ pip: AVPictureInPictureController,
    failedToStartPictureInPictureWithError error: Error) {
    if controller === pip { finish() }
  }

  func pictureInPictureControllerDidStopPictureInPicture(_ pip: AVPictureInPictureController) {
    if controller === pip { finish() }
  }

  func pictureInPictureController(_ pip: AVPictureInPictureController,
    restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completion: @escaping (Bool) -> Void) {
    completion(controller === pip)
  }

  func pictureInPictureController(_ pip: AVPictureInPictureController, setPlaying value: Bool) {
    guard controller === pip else { return }
    playing = value
    channel.invokeMethod("playback", arguments: value)
  }

  func pictureInPictureControllerIsPlaybackPaused(_ pip: AVPictureInPictureController) -> Bool {
    return !playing
  }

  func pictureInPictureControllerTimeRangeForPlayback(_ pip: AVPictureInPictureController) -> CMTimeRange {
    return CMTimeRange(start: .zero, duration: .positiveInfinity)
  }

  func pictureInPictureController(_ pip: AVPictureInPictureController,
    didTransitionToRenderSize newRenderSize: CMVideoDimensions) {}

  func pictureInPictureController(_ pip: AVPictureInPictureController, skipByInterval interval: CMTime,
    completion completionHandler: @escaping () -> Void) {
    completionHandler() // Live streams are not seekable.
  }
}
