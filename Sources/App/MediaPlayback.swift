import AVFoundation
import AVKit
import SwiftUI

struct MediaInterval: Equatable {
    let start: Double, end: Double

    init?(start: Double, end: Double, duration: Double) {
        guard duration.isFinite, start >= 0, start < end, end <= duration else { return nil }
        self.start = start
        self.end = end
    }

    static func stamp(_ seconds: Double) -> String {
        let millis = Int((seconds * 1000).rounded())
        return String(format: "%02d:%02d:%02d.%03d", millis / 3600000, millis / 60000 % 60, millis / 1000 % 60, millis % 1000)
    }
}

struct MediaPlayback: View {
    let player: AVPlayer
    let duration: Double
    let video: Bool
    @Binding var location: String
    @ViewState private var start = 0.0
    @ViewState private var end = 0.0
    @ViewState private var position = 0.0
    @ViewState private var repeating = false
    @ViewState private var playing = false
    @ViewState private var peaks: [Float]?
    @ViewState private var error = ""

    private var interval: MediaInterval? { MediaInterval(start: start, end: end, duration: duration) }

    var body: some View {
        VStack(spacing: 6) {
            if video {
                MediaScreen(player: player)
            } else if let peaks {
                Canvas { context, size in
                    let width = size.width / CGFloat(peaks.count)
                    for (index, peak) in peaks.enumerated() {
                        let height = max(1, size.height * CGFloat(peak))
                        let x = CGFloat(index) * width
                        let rect = CGRect(x: x, y: (size.height - height) / 2, width: width, height: height)
                        context.fill(Path(rect), with: .color(x < size.width * position / duration ? .accentColor : .secondary))
                    }
                }.accessibilityLabel("오디오 파형")
            } else if error.isEmpty { ProgressView("파형 읽는 중") }
            if !error.isEmpty { Text(error).font(.caption).foregroundStyle(.orange) }
            Slider(value: Binding(get: { position }, set: { seek($0) }), in: 0...duration) { Text("재생 위치") }.labelsHidden()
            Text("\(MediaInterval.stamp(position)) / \(MediaInterval.stamp(duration))").monospacedDigit()
            HStack {
                Button(playing ? "정지" : "재생") {
                    if playing { player.pause() } else { play() }
                }.disabled(interval == nil)
                Button("시작") { start = position; player.pause() }.disabled(position >= end)
                Button("끝") { end = position; player.pause(); player.currentItem?.forwardPlaybackEndTime = .invalid }.disabled(position <= start)
                Button("전체") { start = 0; end = duration; player.pause(); player.currentItem?.forwardPlaybackEndTime = .invalid }
                Toggle("반복", isOn: $repeating).toggleStyle(.checkbox)
            }.controlSize(.small)
            Text("구간 \(MediaInterval.stamp(start)) – \(MediaInterval.stamp(end))").font(.caption.monospacedDigit())
            Button("현재 시간으로 의견 표시") { location = MediaInterval.stamp(position); player.pause() }
        }
        .onAppear { if end == 0 { end = duration } }
        .onDisappear { player.pause() }
        .onReceive(NotificationCenter.default.publisher(for: AVPlayerItem.didPlayToEndTimeNotification, object: player.currentItem)) { _ in
            position = end
            if repeating { seek(start); play() }
            else { player.currentItem?.forwardPlaybackEndTime = .invalid }
        }
        .task {
            while !Task.isCancelled {
                let time = player.currentTime().seconds
                if time.isFinite && time != position { position = min(duration, max(0, time)) }
                if playing != (player.rate != 0) { playing = player.rate != 0 }
                if player.currentItem?.status == .failed { error = "미디어를 디코딩할 수 없습니다."; return }
                do { try await Task.sleep(for: .milliseconds(playing ? 120 : 350)) } catch { return }
            }
        }
        .task {
            guard !video, let asset = player.currentItem?.asset else { return }
            do { peaks = try await MediaWaveform.read(asset, duration: duration) }
            catch { if !Task.isCancelled { self.error = "파형을 표시할 수 없습니다. " + error.localizedDescription } }
        }
    }

    private func seek(_ seconds: Double) {
        if seconds < start || seconds >= end {
            player.pause()
            player.currentItem?.forwardPlaybackEndTime = .invalid
        }
        position = seconds
        player.seek(to: CMTime(seconds: seconds, preferredTimescale: 60000), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    private func play() {
        guard let interval else { return }
        player.currentItem?.forwardPlaybackEndTime = CMTime(seconds: interval.end, preferredTimescale: 60000)
        if position < interval.start || position >= interval.end { seek(interval.start) }
        player.play()
    }
}

private struct MediaScreen: NSViewRepresentable {
    let player: AVPlayer
    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.controlsStyle = .none
        view.player = player
        return view
    }
    func updateNSView(_ view: AVPlayerView, context: Context) {}
}

enum MediaWaveform {
    static func read(_ asset: AVAsset, duration: Double) async throws -> [Float] {
        let invalid = ArtifactError("오디오 트랙 또는 분석 한도(30분)를 확인하세요.")
        guard duration > 0, duration <= 1800, let track = try await asset.loadTracks(withMediaType: .audio).first else { throw invalid }
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [AVFormatIDKey: kAudioFormatLinearPCM,
            AVLinearPCMIsFloatKey: false, AVLinearPCMBitDepthKey: 16, AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false])
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { throw invalid }
        reader.add(output)
        guard reader.startReading() else { throw invalid }
        defer { if reader.status == .reading { reader.cancelReading() } }
        var peaks = [Float](repeating: 0, count: 512)
        var remaining = 400 << 20
        while let buffer = output.copyNextSampleBuffer() {
            try Task.checkCancellation()
            guard let block = buffer.dataBuffer else { throw invalid }
            let start = buffer.presentationTimeStamp.seconds, length = buffer.duration.seconds
            var pointer: UnsafeMutablePointer<Int8>?, count = 0, total = 0
            guard CMBlockBufferGetDataPointer(block, atOffset: 0, lengthAtOffsetOut: &count, totalLengthOut: &total, dataPointerOut: &pointer) == noErr,
                  let pointer, count == total, count > 0, count <= remaining, start.isFinite, length.isFinite else { throw invalid }
            remaining -= count
            let samples = UnsafeRawBufferPointer(start: pointer, count: count).bindMemory(to: Int16.self)
            for index in stride(from: 0, to: samples.count, by: 64) {
                let time = start + length * Double(index) / Double(samples.count)
                let bin = Int(min(511, max(0, time / duration * 512)))
                let peak = samples[index..<min(index + 64, samples.count)].reduce(UInt16.zero) { max($0, $1.magnitude) }
                peaks[bin] = max(peaks[bin], Float(peak) / 32768)
            }
        }
        guard reader.status == .completed, remaining < 400 << 20 else { throw invalid }
        return peaks
    }
}
