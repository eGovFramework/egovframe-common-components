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

    enum Crop: String, CaseIterable {
        case full = "전체", square = "중앙 1:1", landscape = "중앙 16:9", portrait = "중앙 4:5"

        func apply(_ image: CGImage) throws -> CGImage {
            let ratio: Double
            switch self {
            case .full: return image
            case .square: ratio = 1
            case .landscape: ratio = 16.0 / 9
            case .portrait: ratio = 4.0 / 5
            }
            let width = max(1, min(image.width, Int(Double(image.height) * ratio)))
            let height = max(1, min(image.height, Int(Double(image.width) / ratio)))
            guard let result = image.cropping(to: CGRect(x: (image.width - width) / 2, y: (image.height - height) / 2,
                                                      width: width, height: height)) else { throw ArtifactError("자를 영역을 확인하세요.") }
            return result
        }
    }

    enum Light: String, CaseIterable {
        case flat = "평면", left = "구체 · 왼쪽 광원", right = "구체 · 오른쪽 광원"
    }

    // A fixed diffuse test scene for comparing supplied colour maps. No project shaders or GPU plug-ins.
    static func scene(_ map: CGImage, light: Light) throws -> CGImage {
        guard light != .flat else { return map }
        let size = 512
        let info = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
        func context() -> CGContext? {
            CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: size * 4,
                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: info)
        }
        guard let texture = context(), let scene = context(), let input = texture.data, let output = scene.data else {
            throw ArtifactError("구체 미리보기를 준비할 수 없습니다.")
        }
        let bounds = CGRect(x: 0, y: 0, width: size, height: size)
        texture.draw(map, in: bounds)
        scene.clear(bounds)
        let texels = input.assumingMemoryBound(to: UInt8.self), pixels = output.assumingMemoryBound(to: UInt8.self)
        let direction = light == .left ? -0.8 : 0.8
        for row in 0..<size {
            try Task.checkCancellation()
            let y = (Double(row) + 0.5) * 2 / Double(size) - 1
            let v = Int((asin(y) / .pi + 0.5) * Double(size))
            for column in 0..<size {
                let x = (Double(column) + 0.5) * 2 / Double(size) - 1
                let depth = 1 - x * x - y * y
                guard depth > 0 else { continue }
                let z = sqrt(depth)
                let u = Int((atan2(x, z) / .pi + 0.5) * Double(size))
                let gain = 0.16 + 0.84 * min(1, max(0, x * direction + z * 0.6))
                let i = (v * size + u) * 4, j = (row * size + column) * 4
                for c in 0..<3 { pixels[j + c] = UInt8(Double(texels[i + c]) * gain) }
                pixels[j + 3] = texels[i + 3]
            }
        }
        guard let result = scene.makeImage() else { throw ArtifactError("구체 조명 표시 실패") }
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
    @ViewState private var crop = MediaImage.Crop.full
    @ViewState private var light = MediaImage.Light.flat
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
            HStack {
                Picker("자르기", selection: $crop) {
                    ForEach(MediaImage.Crop.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.labelsHidden()
                Picker("색상 맵 조명", selection: $light) {
                    ForEach(MediaImage.Light.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.labelsHidden().help("색상 맵을 구체에 비추는 비교용 장면입니다. 원본 재질 그래프는 실행하지 않습니다.")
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
        .task(id: "\(channel.rawValue):\(exposure):\(crop.rawValue):\(light.rawValue)") {
            filtered = nil; error = ""
            do {
                let result = try await Task.detached { [image, channel, exposure, crop, light] in
                    try MediaImage.scene(crop.apply(image.render(channel, exposure: exposure)), light: light)
                }.value
                try Task.checkCancellation()
                filtered = result
            } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
        }
    }
}
