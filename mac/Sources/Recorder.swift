import Foundation
import AVFoundation
import ScreenCaptureKit

/// 1つのウインドウの映像と、そのアプリの音声だけを mp4 に書き出す。
/// macOS 13 SDK でも通るよう、書き出しは AVAssetWriter で行う。
final class Recorder: NSObject, SCStreamDelegate, SCStreamOutput {
    var onFinish: (@Sendable (URL?) -> Void)?

    // 以下はすべて queue 上でのみ触る
    private var stream: SCStream?
    private var writer: AVAssetWriter?
    private var videoInput: AVAssetWriterInput?
    private var audioInput: AVAssetWriterInput?
    private var url: URL?
    private var sessionStarted = false
    private var finalizing = false
    private var lastVideo: CMSampleBuffer?
    private var lastVideoTime = CMTime.invalid
    private var lastAudioEnd = CMTime.invalid

    private var finished = true
    private let lock = NSLock()
    private let queue = DispatchQueue(label: "windowrec.samples")

    /// size はピクセル寸法。sourceRect はディスプレイ内の範囲（左上原点・ポイント）。
    /// light: 共有向けの軽量設定（長辺 1280・30fps・低ビットレート）。
    func start(filter: SCContentFilter, sourceRect: CGRect?, size: CGSize, to url: URL,
               showsCursor: Bool, light: Bool) async throws {
        // 通常は H.264 の上限に合わせて長辺 3840 まで、軽量は長辺 1280 まで
        var width = size.width
        var height = size.height
        let maxSide: CGFloat = light ? 1280 : 3840
        let fps = light ? 30 : 60
        if max(width, height) > maxSide {
            let k = maxSide / max(width, height)
            width *= k
            height *= k
        }
        let w = max(2, Int(width) / 2 * 2)
        let h = max(2, Int(height) / 2 * 2)

        let config = SCStreamConfiguration()
        config.width = w
        config.height = h
        config.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(fps))
        config.queueDepth = 6
        config.showsCursor = showsCursor
        // ウインドウ単位のフィルタではそのアプリの音声だけ、範囲（ディスプレイ）では全体の音声が入る
        config.capturesAudio = true
        config.sampleRate = 48_000
        config.channelCount = 2
        config.excludesCurrentProcessAudio = true
        if let sourceRect { config.sourceRect = sourceRect }

        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: w,
            AVVideoHeightKey: h,
            AVVideoCompressionPropertiesKey: [
                // 軽量：1280×720 で約 1.1Mbps（1分あたり最大 9MB 前後）
                AVVideoAverageBitRateKey: light ? max(600_000, w * h * 12 / 10) : max(8_000_000, w * h * 6),
                AVVideoExpectedSourceFrameRateKey: fps,
                AVVideoMaxKeyFrameIntervalKey: fps * (light ? 5 : 2),
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
            ] as [String: Any],
        ])
        videoInput.expectsMediaDataInRealTime = true
        let audioInput = AVAssetWriterInput(mediaType: .audio, outputSettings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: 48_000,
            AVNumberOfChannelsKey: 2,
            AVEncoderBitRateKey: light ? 96_000 : 192_000,
        ])
        audioInput.expectsMediaDataInRealTime = true
        guard writer.canAdd(videoInput), writer.canAdd(audioInput) else {
            throw NSError(domain: "WindowRec", code: 1)
        }
        writer.add(videoInput)
        writer.add(audioInput)
        guard writer.startWriting() else {
            throw writer.error ?? NSError(domain: "WindowRec", code: 2)
        }

        let stream = SCStream(filter: filter, configuration: config, delegate: self)
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: queue)

        queue.sync {
            self.stream = stream
            self.writer = writer
            self.videoInput = videoInput
            self.audioInput = audioInput
            self.url = url
            self.sessionStarted = false
            self.finalizing = false
            self.lastVideo = nil
            self.lastVideoTime = .invalid
            self.lastAudioEnd = .invalid
        }
        setFinished(false)

        do {
            try await stream.startCapture()
        } catch {
            writer.cancelWriting()
            try? FileManager.default.removeItem(at: url)
            setFinished(true)
            throw error
        }
    }

    func stop() async {
        let stream: SCStream? = queue.sync { self.stream }
        guard let stream else { return }
        try? await stream.stopCapture()
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            queue.async { self.finalize { cont.resume() } }
        }
    }

    // MARK: - SCStreamOutput（queue 上で呼ばれる）

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard !finalizing, let writer, writer.status == .writing, sampleBuffer.isValid else { return }

        switch type {
        case .screen:
            guard Self.isCompleteFrame(sampleBuffer), let videoInput else { return }
            let pts = sampleBuffer.presentationTimeStamp
            if !sessionStarted {
                writer.startSession(atSourceTime: pts)
                sessionStarted = true
            }
            if videoInput.isReadyForMoreMediaData, videoInput.append(sampleBuffer) {
                lastVideo = sampleBuffer
                lastVideoTime = pts
            }
        case .audio:
            guard sessionStarted, let audioInput, audioInput.isReadyForMoreMediaData else { return }
            if audioInput.append(sampleBuffer) {
                lastAudioEnd = CMTimeAdd(sampleBuffer.presentationTimeStamp, sampleBuffer.duration)
            }
        @unknown default:
            break
        }
    }

    // MARK: - SCStreamDelegate

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        // 録画中にウインドウが閉じられた場合など
        NSLog("WindowRec stream stopped: \(error)")
        queue.async { self.finalize {} }
    }

    // MARK: - 書き出しの締め（queue 上）

    private func finalize(_ done: @escaping () -> Void) {
        guard !finalizing else { done(); return }
        finalizing = true

        let url = self.url
        guard let writer, writer.status == .writing, sessionStarted,
              let videoInput, let audioInput else {
            writer?.cancelWriting()
            if let url { try? FileManager.default.removeItem(at: url) }
            reset()
            finish(nil)
            done()
            return
        }

        // 画面が止まっていても音声の最後まで映像を伸ばす
        var end = lastVideoTime
        if lastAudioEnd.isValid, CMTimeCompare(lastAudioEnd, end) > 0 { end = lastAudioEnd }
        if let last = lastVideo, CMTimeCompare(end, lastVideoTime) > 0,
           let tail = Self.retimed(last, to: end), videoInput.isReadyForMoreMediaData {
            videoInput.append(tail)
        }

        videoInput.markAsFinished()
        audioInput.markAsFinished()
        writer.endSession(atSourceTime: end)
        writer.finishWriting {
            if writer.status != .completed {
                NSLog("WindowRec write failed: \(String(describing: writer.error))")
            }
            self.queue.async {
                self.reset()
                self.finish(writer.status == .completed ? url : nil)
                done()
            }
        }
    }

    private func reset() {
        stream = nil
        writer = nil
        videoInput = nil
        audioInput = nil
        lastVideo = nil
    }

    // MARK: -

    private func setFinished(_ value: Bool) {
        lock.lock(); defer { lock.unlock() }
        finished = value
    }

    private func finish(_ result: URL?) {
        lock.lock()
        guard !finished else { lock.unlock(); return }
        finished = true
        lock.unlock()
        onFinish?(result)
    }

    private static func isCompleteFrame(_ sampleBuffer: CMSampleBuffer) -> Bool {
        guard let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false)
                as? [[SCStreamFrameInfo: Any]],
              let raw = attachments.first?[.status] as? Int,
              let status = SCFrameStatus(rawValue: raw) else { return false }
        return status == .complete
    }

    private static func retimed(_ buffer: CMSampleBuffer, to time: CMTime) -> CMSampleBuffer? {
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: time, decodeTimeStamp: .invalid)
        var out: CMSampleBuffer?
        let status = CMSampleBufferCreateCopyWithNewTiming(
            allocator: kCFAllocatorDefault,
            sampleBuffer: buffer,
            sampleTimingEntryCount: 1,
            sampleTimingArray: &timing,
            sampleBufferOut: &out
        )
        return status == noErr ? out : nil
    }
}
