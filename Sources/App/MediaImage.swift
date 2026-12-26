import SwiftUI
import ImageIO

struct MediaImage {
    let bitmap: CGImage
    let original: String
    let reduced: Bool

    init(_ data: Data) throws {
        let settings: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: 4096]
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, settings as CFDictionary) else {
            throw ArtifactError("이미지가 손상되었거나 지원하지 않는 형식입니다.")
        }
        bitmap = cg
        original = "\(width) × \(height)"
        reduced = max(width, height) > max(cg.width, cg.height)
    }

    enum Channel: String, CaseIterable { case all = "RGB", red = "R", green = "G", blue = "B", alpha = "A" }

    func render(_ channel: Channel, exposure: Double) throws -> CGImage {
        if channel == .all && exposure == 0 { return bitmap }
        let width = bitmap.width, height = bitmap.height
        let info = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: info), let bytes = context.data else {
            throw ArtifactError("채널 표시 실패")
        }
        context.draw(bitmap, in: CGRect(x: 0, y: 0, width: width, height: height))
        let component: Int
        switch channel {
        case .all, .red: component = 0
        case .green: component = 1
        case .blue: component = 2
        case .alpha: component = 3
        }
        let pixels = bytes.assumingMemoryBound(to: UInt8.self)
        let gain = pow(2.0, exposure / 2.2)
        let table = (0...255).map { UInt8(clamping: Int((Double($0) * gain).rounded())) }
        for i in stride(from: 0, to: width * height * 4, by: 4) {
            let alpha = pixels[i + 3]
            if channel == .all {
                for j in i...(i + 2) { pixels[j] = min(alpha, table[Int(pixels[j])]) }
            } else {
                let value = Int(pixels[i + component])
                let level = channel == .alpha || alpha == 0 ? value : min(255, value * 255 / Int(alpha))
                pixels[i] = table[level]; pixels[i + 1] = table[level]; pixels[i + 2] = table[level]
                pixels[i + 3] = 255
            }
        }
        guard let result = context.makeImage() else { throw ArtifactError("채널 표시 실패") }
        return result
    }

    static func jpeg(_ image: CGImage) throws -> ArtifactFile {
        let scratch = try ArtifactScratch()
        let url = scratch.directory.appendingPathComponent("preview.jpg")
        guard let target = CGImageDestinationCreateWithURL(url as CFURL, "public.jpeg" as CFString, 1, nil) else { throw ArtifactError("JPEG 파일을 만들 수 없습니다.") }
        CGImageDestinationAddImage(target, image, nil)
        guard CGImageDestinationFinalize(target) else { throw ArtifactError("JPEG 저장 실패") }
        return try ArtifactFile(url)
    }
}

struct MediaImageView: View {
    let image: MediaImage
    let name: String
    let export: ((ArtifactFile) -> Void)?
    @Environment(\.displayScale) private var scale
    @ViewState private var channel = MediaImage.Channel.all
    @ViewState private var exposure = 0.0
    @ViewState private var zoom = 0
    @ViewState private var dark = false
    @ViewState private var filtered: CGImage?
    @ViewState private var error = ""

    var body: some View {
        VStack(spacing: 4) {
            HStack {
                Picker("채널", selection: $channel) {
                    ForEach(MediaImage.Channel.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.labelsHidden().pickerStyle(.segmented)
                Picker("확대", selection: $zoom) {
                    Text("맞춤").tag(0); Text("1:1").tag(1); Text("4×").tag(4)
                }.labelsHidden().fixedSize()
            }
            Group {
                if let filtered {
                    let picture = Image(filtered, scale: scale, label: Text(name))
                    if zoom == 0 { picture.resizable().scaledToFit() }
                    else {
                        ScrollView([.horizontal, .vertical]) {
                            picture.resizable().interpolation(.none)
                                .frame(width: CGFloat(filtered.width * zoom) / scale, height: CGFloat(filtered.height * zoom) / scale)
                        }
                    }
                } else if error.isEmpty { ProgressView() }
            }.frame(maxWidth: .infinity, maxHeight: .infinity).background(dark ? Color.black : .white)
            if !error.isEmpty { Text(error).foregroundStyle(.orange) }
            HStack {
                Text(image.original + (image.reduced ? " · 축소본" : ""))
                Menu("노출 \(Int(exposure)) EV") {
                    ForEach(-2...2, id: \.self) { ev in Button("\(ev) EV") { exposure = Double(ev) } }
                }.fixedSize()
                Button("배경") { dark.toggle() }
                if let export, let filtered {
                    Button("JPEG") {
                        Task { @MainActor in
                            do { export(try await Task.detached { try MediaImage.jpeg(filtered) }.value) }
                            catch { self.error = error.localizedDescription }
                        }
                    }.help("현재 채널·노출의 미리보기 사본 내보내기 (최대 4096px, 투명도 제외)")
                }
            }.font(.caption)
        }.controlSize(.small)
        .task(id: "\(channel.rawValue):\(exposure)") {
            filtered = nil; error = ""
            do {
                let result = try await Task.detached { [image, channel, exposure] in try image.render(channel, exposure: exposure) }.value
                try Task.checkCancellation()
                filtered = result
            } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
        }
    }
}
