import UIKit
import Flutter
import AVFoundation
import CoreVideo
import CoreGraphics
import CoreText

@main
@objc class AppDelegate: FlutterAppDelegate {
  override func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
    GeneratedPluginRegistrant.register(with: self)
    if let controller = window?.rootViewController as? FlutterViewController {
      let channel = FlutterMethodChannel(name: "muse/media", binaryMessenger: controller.binaryMessenger)
      channel.setMethodCallHandler { call, result in
        guard let args = call.arguments as? [String: Any], let path = args["path"] as? String else {
          result(FlutterError(code: "ARGUMENT", message: "缺少音频文件", details: nil)); return
        }
        DispatchQueue.global(qos: .userInitiated).async {
          do {
            let value: Any
            switch call.method {
            case "audioInfo":
              let data = try MuseMedia.audioInfo(URL(fileURLWithPath: path))
              value = ["duration": data.duration, "samples": data.samples]
            case "renderVideo":
              guard let poster = args["poster"] as? String,
                    let start = args["start"] as? NSNumber, let duration = args["duration"] as? NSNumber else {
                throw MuseMedia.failure("缺少视频片段参数")
              }
              value = try MuseMedia.render(source: URL(fileURLWithPath: path), poster: URL(fileURLWithPath: poster), start: start.doubleValue, duration: duration.doubleValue).path
            case "exportWav":
              value = try MuseMedia.wav(source: URL(fileURLWithPath: path)).path
            default:
              DispatchQueue.main.async { result(FlutterMethodNotImplemented) }; return
            }
            DispatchQueue.main.async { result(value) }
          } catch {
            DispatchQueue.main.async { result(FlutterError(code: "MEDIA", message: error.localizedDescription, details: nil)) }
          }
        }
      }
    }
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }
}

private enum MuseMedia {
  static func failure(_ message: String) -> NSError {
    NSError(domain: "MUSE.Media", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
  }
  static func temp(_ ext: String) -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent("muse_" + UUID().uuidString).appendingPathExtension(ext)
  }
  static func audioInfo(_ url: URL, count: Int = 600) throws -> (duration: Double, samples: [Double]) {
    let file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false)
    let frames = file.length
    let rate = file.processingFormat.sampleRate
    guard frames > 0, rate > 0, let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 8192) else {
      throw failure("无法读取实际音频")
    }
    var bins = Array(repeating: Double(0), count: count)
    var offset: Int64 = 0
    while offset < frames {
      try file.read(into: buffer, frameCount: AVAudioFrameCount(min(Int64(buffer.frameCapacity), frames - offset)))
      let n = Int(buffer.frameLength)
      guard n > 0, let channels = buffer.floatChannelData else { break }
      for i in stride(from: 0, to: n, by: 4) {
        let bin = min(count - 1, Int(Double(offset + Int64(i)) / Double(frames) * Double(count)))
        var level: Double = 0
        for ch in 0..<Int(buffer.format.channelCount) { level = max(level, Double(abs(channels[ch][i]))) }
        bins[bin] = max(bins[bin], level.isFinite ? level : 0)
      }
      offset += Int64(n)
    }
    guard offset > 0 else { throw failure("音频为空") }
    let peak = bins.max() ?? 0
    return (Double(frames) / rate, bins.map { peak > 0 ? min(1, $0 / peak) : 0 })
  }

  static func wav(source: URL) throws -> URL {
    if source.pathExtension.lowercased() == "wav" { return source }
    let input = try AVAudioFile(forReading: source, commonFormat: .pcmFormatFloat32, interleaved: false)
    let dest = temp("wav")
    let format = input.processingFormat
    let settings: [String: Any] = [
      AVFormatIDKey: kAudioFormatLinearPCM,
      AVSampleRateKey: format.sampleRate,
      AVNumberOfChannelsKey: format.channelCount,
      AVLinearPCMBitDepthKey: 16,
      AVLinearPCMIsFloatKey: false,
      AVLinearPCMIsBigEndianKey: false,
      AVLinearPCMIsNonInterleaved: false
    ]
    let output = try AVAudioFile(forWriting: dest, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
    guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 8192) else { throw failure("音频缓冲区创建失败") }
    while input.framePosition < input.length {
      try input.read(into: buffer)
      if buffer.frameLength == 0 { break }
      try output.write(from: buffer)
    }
    return dest
  }

  static func clock(_ seconds: Double) -> String {
    let whole = max(0, Int(seconds.rounded(.down)))
    return String(format: "%02d:%02d", whole / 60, whole % 60)
  }

  static func render(source: URL, poster: URL, start: Double, duration: Double) throws -> URL {
    guard start.isFinite, duration.isFinite, start >= 0, duration > 0, duration <= 600,
          let image = UIImage(contentsOfFile: poster.path)?.cgImage else { throw failure("封面或片段不合法") }
    let audioAsset = AVURLAsset(url: source)
    guard let audioTrack = audioAsset.tracks(withMediaType: .audio).first else { throw failure("没有可用的音轨") }
    let info = try audioInfo(source, count: 4800)
    let available = min(info.duration, CMTimeGetSeconds(audioAsset.duration))
    guard available.isFinite, start < available else { throw failure("片段起点超出歌曲时长") }
    let length = min(duration, available - start)
    let sourceTime = CMTime(seconds: start, preferredTimescale: 600)
    let segment = CMTime(seconds: length, preferredTimescale: 600)
    let width = 720, height = 1280, fps: Int32 = 15
    let silent = temp("mov"), output = temp("mp4")
    defer { try? FileManager.default.removeItem(at: silent) }
    let writer = try AVAssetWriter(outputURL: silent, fileType: .mov)
    let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
      AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height,
      AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 2_500_000]
    ])
    input.expectsMediaDataInRealTime = false
    let adapter = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
      kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
      kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height,
      kCVPixelBufferCGImageCompatibilityKey as String: true,
      kCVPixelBufferCGBitmapContextCompatibilityKey as String: true
    ])
    guard writer.canAdd(input) else { throw failure("无法创建视频轨道") }
    writer.add(input)
    guard writer.startWriting() else { throw writer.error ?? failure("视频编码启动失败") }
    writer.startSession(atSourceTime: .zero)
    let frames = max(1, Int(ceil(length * Double(fps))))
    do {
      for index in 0..<frames {
        let deadline = Date().addingTimeInterval(20)
        while !input.isReadyForMoreMediaData {
          if writer.status != .writing || Date() > deadline { throw writer.error ?? failure("视频编码中断") }
          Thread.sleep(forTimeInterval: 0.01)
        }
        try autoreleasepool {
          guard let pool = adapter.pixelBufferPool else { throw failure("视频缓冲区未就绪") }
          var pb: CVPixelBuffer?
          guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pb) == kCVReturnSuccess, let pixel = pb else { throw failure("创建视频帧失败") }
          CVPixelBufferLockBaseAddress(pixel, [])
          defer { CVPixelBufferUnlockBaseAddress(pixel, []) }
          guard let ctx = CGContext(data: CVPixelBufferGetBaseAddress(pixel), width: width, height: height, bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(pixel), space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue) else { throw failure("创建视频画布失败") }
          ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
          let absolute = start + Double(index) / Double(fps)
          let center = Int(absolute / info.duration * Double(info.samples.count))
          let w = Double(width) * 0.80, x = Double(width) * 0.10
          let y = Double(height) * 0.175
          for bar in 0..<48 {
            let i = max(0, min(info.samples.count - 1, center + bar - 24))
            let level = info.samples[i]
            let h = 4 + level * 68
            let bx = x + Double(bar) * w / 48
            ctx.setFillColor(red: 0.88, green: 0.81, blue: 0.94, alpha: 0.84)
            let rect = CGRect(x: bx, y: y - h/2, width: w/48*0.55, height: h)
            ctx.addPath(CGPath(roundedRect: rect, cornerWidth: 2, cornerHeight: 2, transform: nil)); ctx.fillPath()
          }
          // The timestamp is derived from the actual source clip and frame position.
          // Dynamic lyrics remain disabled until real timed lyrics are available.
          let attrs: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): CTFontCreateWithName("HelveticaNeue" as CFString, 23, nil),
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): UIColor(red: 0.88, green: 0.83, blue: 0.92, alpha: 0.90).cgColor
          ]
          let label = NSAttributedString(string: clock(absolute) + " / " + clock(info.duration), attributes: attrs)
          let line = CTLineCreateWithAttributedString(label)
          let bounds = CTLineGetBoundsWithOptions(line, [])
          ctx.saveGState()
          ctx.textMatrix = .identity
          ctx.textPosition = CGPoint(x: (CGFloat(width) - bounds.width) / 2 - bounds.minX, y: CGFloat(height) * 0.126)
          CTLineDraw(line, ctx)
          ctx.restoreGState()
          let current = CMTime(value: Int64(index), timescale: fps)
          guard adapter.append(pixel, withPresentationTime: current) else { throw writer.error ?? failure("写入视频帧失败") }
        }
      }
      input.markAsFinished()
      writer.endSession(atSourceTime: segment)
      let done = DispatchSemaphore(value: 0)
      writer.finishWriting { done.signal() }
      guard done.wait(timeout: .now() + 120) == .success, writer.status == .completed else { throw writer.error ?? failure("视频编码未完成") }
    } catch {
      writer.cancelWriting()
      throw error
    }
    let video = AVURLAsset(url: silent)
    guard let videoTrack = video.tracks(withMediaType: .video).first else { throw failure("视频轨道为空") }
    let composition = AVMutableComposition()
    guard let v = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid),
          let a = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else { throw failure("无法合成音视频") }
    let actual = CMTimeMinimum(segment, video.duration)
    try v.insertTimeRange(CMTimeRange(start: .zero, duration: actual), of: videoTrack, at: .zero)
    try a.insertTimeRange(CMTimeRange(start: sourceTime, duration: actual), of: audioTrack, at: .zero)
    guard let exporter = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetHighestQuality) else { throw failure("无法导出 MP4") }
    exporter.outputURL = output
    exporter.outputFileType = .mp4
    exporter.shouldOptimizeForNetworkUse = true
    let exported = DispatchSemaphore(value: 0)
    exporter.exportAsynchronously { exported.signal() }
    guard exported.wait(timeout: .now() + 240) == .success, exporter.status == .completed else {
      exporter.cancelExport(); throw exporter.error ?? failure("MP4 导出失败")
    }
    return output
  }
}
