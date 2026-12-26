import Foundation
import CryptoKit

struct NtfyTransport {
    struct Envelope: Decodable {
        let id, topic, event: String
        let priority: Int?
    }

    enum Failure: LocalizedError {
        case denied, limited, rejected, malformed, disconnected
        var errorDescription: String? {
            switch self {
            case .denied: return "ntfy 권한 거절 · 토픽 권한과 토큰 만료를 확인하세요."
            case .limited: return "ntfy 요청 제한 · 잠시 후 다시 연결합니다."
            case .rejected: return "ntfy 서버가 요청을 거절했습니다."
            case .malformed: return "ntfy 응답 형식 또는 토픽이 다릅니다."
            case .disconnected: return "ntfy 연결 끊김 · 보관 기간 밖의 알림은 누락될 수 있습니다."
            }
        }
    }

    let session: URLSession
    let url: URL
    let token: String?

    func eventKey(_ id: String) -> String {
        SHA256.hash(data: Data((url.absoluteString+"\n"+id).utf8)).map { String(format:"%02x", $0) }.joined()
    }

    private func open(_ input: URLRequest) async throws -> URLSession.AsyncBytes {
        var request = input
        if let token { request.setValue("Bearer "+token, forHTTPHeaderField:"Authorization") }
        let (bytes,response) = try await session.bytes(for:request)
        guard let http=response as? HTTPURLResponse else { throw Failure.malformed }
        switch http.statusCode {
        case 200: return bytes
        case 401,403: throw Failure.denied
        case 429: throw Failure.limited
        default: throw Failure.rejected
        }
    }

    private func decode(_ bytes: Data) throws -> Envelope {
        let event = try JSONDecoder().decode(Envelope.self, from:bytes)
        guard event.topic == url.lastPathComponent, event.id.wholeMatch(of: #/[a-zA-Z0-9_-]{1,64}/#) != nil else { throw Failure.malformed }
        return event
    }

    func publish(_ text: String, urgent: Bool) async throws -> String {
        var request=URLRequest(url:url,timeoutInterval:12)
        request.httpMethod="POST"
        request.httpBody=Data(text.utf8)
        request.setValue(urgent ? "4" : "3", forHTTPHeaderField:"Priority")
        let bytes=try await open(request)
        defer { bytes.task.cancel() }
        var data=Data()
        for try await byte in bytes {
            guard data.count<65536 else { throw Failure.malformed }
            data.append(byte)
        }
        let receipt=try decode(data)
        guard receipt.event=="message" else { throw Failure.malformed }
        return receipt.id
    }

    func subscribe(since: String?, seen: Set<String>, receive: (Envelope) async throws -> Void) async throws {
        let endpoint=url.appendingPathComponent("json").appending(queryItems:[.init(name:"since",value:since ?? "1h")])
        let bytes=try await open(URLRequest(url:endpoint,timeoutInterval:120))
        defer { bytes.task.cancel() }
        try await withTaskCancellationHandler {
            var line=Data()
            for try await byte in bytes {
                try Task.checkCancellation()
                if byte == 10 {
                    if !line.isEmpty {
                        let item=try decode(line)
                        // A replay can include older messages in the same second as the cursor.
                        if item.event=="open" || (item.event=="message" && item.id != since && !seen.contains(item.id)) {
                            try await receive(item)
                        }
                        line.removeAll(keepingCapacity:true)
                    }
                } else {
                    guard line.count<65536 else { throw Failure.malformed }
                    line.append(byte)
                }
            }
            throw Failure.disconnected
        } onCancel: { bytes.task.cancel() }
    }
}
