import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

@main
struct LabApple {
    struct Reply: Encodable {
        let text: String
        let tokens: Int?
        let ms: Double
    }

    static func main() async {
        #if canImport(FoundationModels)
        guard #available(macOS 26.0, *) else { exit(1) }
        let model = SystemLanguageModel.default
        guard model.isAvailable else { exit(1) }
        let decoder = JSONDecoder()
        let encoder = JSONEncoder()
        #if compiler(>=6.4)
        let options = GenerationOptions(samplingMode: .greedy, maximumResponseTokens: 384)
        #else
        let options = GenerationOptions(sampling: .greedy, maximumResponseTokens: 384)
        #endif
        do {
            while let line = readLine() {
                let prompt = try decoder.decode(String.self, from: Data(line.utf8))
                guard !prompt.isEmpty, prompt.utf8.count <= 8192 else { exit(1) }
                var tokens: Int?
                #if compiler(>=6.3)
                if #available(macOS 26.4, *) {
                    tokens = try await model.tokenCount(for: prompt)
                }
                #endif
                let session = LanguageModelSession(model: model)
                let start = ProcessInfo.processInfo.systemUptime
                let result = try await session.respond(to: prompt, options: options)
                let ms = (ProcessInfo.processInfo.systemUptime - start) * 1000
                var data = try encoder.encode(Reply(text: result.content, tokens: tokens, ms: ms))
                data.append(0x0a)
                try FileHandle.standardOutput.write(contentsOf: data)
            }
        } catch {
            // Never emit a prompt, partial generation or framework diagnostics.
            exit(1)
        }
        #else
        exit(1)
        #endif
    }
}
