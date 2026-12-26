import Foundation
import Security
import SystemConfiguration

enum ExpertProbe {
    private enum Problem: LocalizedError {
        case unavailable, registration
        var errorDescription: String? {
            switch self {
            case .unavailable: "검사 대상을 읽을 수 없습니다. 접근 권한과 설치 상태를 확인하세요."
            case .registration: "등록된 모델 환경을 다시 선택하세요."
            }
        }
    }

    static func run(target: ExpertTarget, project: URL, app: URL?, endpoint: LLMEndpoint?) async throws -> [ExpertFact] {
        try Task.checkCancellation()
        func fact(_ id: String, _ result: (ExpertState, String)) -> ExpertFact {
            ExpertFact(target: target, ruleID: id, state: result.0, observed: result.1, date: Date())
        }
        let facts: [ExpertFact]
        switch target.domain {
        case .release:
            facts = [fact("signature", await signature(app, build: target.build))]
        case .development:
            let gitResult = fact("git", await checkout(project, commit: target.commit))
            let swift = try? await command("/usr/bin/xcrun", ["--no-cache", "--find", "swift"])
            let tool: (ExpertState, String)
            if let swift {
                tool = swift.status == 0 && FileManager.default.isExecutableFile(atPath: swift.text)
                    ? (.pass, "Swift 도구 확인") : (.fail, "Swift 도구 없음")
            } else { tool = (.unknown, "Swift 조회 불가") }
            let manifest = project.appendingPathComponent("Package.swift")
            var info = stat()
            let package: (ExpertState, String)
            if lstat(manifest.path, &info) == 0 {
                package = (info.st_mode & S_IFMT) == S_IFREG && FileManager.default.isReadableFile(atPath: manifest.path)
                    ? (.pass, "Package.swift 파일 확인") : (.unknown, "일반 파일 또는 읽기 권한 확인 필요")
            } else {
                package = errno == ENOENT ? (.fail, "Package.swift 없음") : (.unknown, "Package.swift 조회 불가")
            }
            facts = [gitResult, fact("swift", tool), fact("manifest", package)]
        case .video, .image, .embedded, .reversing, .legal, .publicData:
            // These rules require an explicit attestation, not the presence of a file or executable.
            facts = []
        case .network:
            facts = [fact("interface", interface()), fact("dns", dns())]
        case .model:
            guard let endpoint else { throw Problem.registration }
            let result = try await inspect(endpoint)
            facts = [fact("runtime", result.0), fact("inventory", result.1)]
        }
        try Task.checkCancellation()
        return facts
    }

    private static func signature(_ app: URL?, build: String) async -> (ExpertState, String) {
        guard let app, app.isFileURL, app.pathExtension.lowercased() == "app",
              FileManager.default.isReadableFile(atPath: app.path),
              let verification = try? await command("/usr/bin/codesign", ["--verify", "--deep", "--strict", "--all-architectures", app.path])
        else { return (.unknown, "앱 서명 조회 불가") }
        guard verification.status == 0 else { return (.fail, "codesign 엄격 검증 실패") }
        let flags = SecCSFlags(rawValue: 0)
        func information(_ code: SecStaticCode) -> NSDictionary? {
            var result: CFDictionary?
            guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &result) == errSecSuccess else { return nil }
            return result as NSDictionary?
        }
        func leaf(_ info: NSDictionary) -> CFData? {
            guard let cert = (info[kSecCodeInfoCertificates] as? [SecCertificate])?.first else { return nil }
            return SecCertificateCopyData(cert)
        }
        var selected: SecStaticCode?
        guard SecStaticCodeCreateWithPath(app as CFURL, flags, &selected) == errSecSuccess,
              let selected, let signed = information(selected),
              let plist = signed[kSecCodeInfoPList] as? [String: Any], let version = plist["CFBundleVersion"] as? String,
              !build.isEmpty else { return (.unknown, "서명된 빌드 번호 조회 불가") }
        guard version == build else { return (.fail, "CFBundleVersion 불일치") }
        guard let actual = leaf(signed) else { return (.fail, "선택한 앱에 서명자 인증서 없음") }
        var running: SecCode?
        var current: SecStaticCode?
        guard SecCodeCopySelf(flags, &running) == errSecSuccess, let running,
              SecCodeCopyStaticCode(running, flags, &current) == errSecSuccess, let current,
              let expected = information(current).flatMap(leaf) else { return (.unknown, "실행 중인 앱의 기준 인증서 확인 불가") }
        return CFEqual(actual, expected) ? (.pass, "엄격 검증 통과 · 빌드 번호와 서명자 인증서 일치") : (.fail, "실행 중인 앱과 서명자 인증서 불일치")
    }

    private static func git(_ project: URL, _ arguments: [String]) async throws -> Output {
        guard project.isFileURL, FileManager.default.fileExists(atPath: project.appendingPathComponent(".git").path) else { throw Problem.unavailable }
        return try await command("/usr/bin/git", ["--no-optional-locks", "-C", project.path,
            "-c", "core.fsmonitor=false", "-c", "core.hooksPath=/dev/null", "-c", "core.untrackedCache=false"] + arguments)
    }

    static func head(_ project: URL) async throws -> String {
        try Task.checkCancellation()
        let result = try await git(project, ["rev-parse", "--verify", "HEAD^{commit}"])
        let value = result.text
        guard result.status == 0, [40, 64].contains(value.count), value.allSatisfy(\.isHexDigit) else { throw Problem.unavailable }
        return value
    }

    private static func checkout(_ project: URL, commit: String) async -> (ExpertState, String) {
        do {
            guard try await head(project) == commit else { return (.fail, "HEAD 커밋 불일치") }
            // A status scan can run clean/process filters, even with hooks disabled.
            let filters = try await git(project, ["config", "--name-only", "--get-regexp", "^filter\\..*\\.(clean|process)$"])
            guard filters.status == 1 else { return (.unknown, "외부 필터 설정 확인 필요 · 상태 검사 중단") }
            let status = try await git(project, ["status", "--porcelain=v1", "--untracked-files=normal", "--ignore-submodules=dirty"])
            guard status.status == 0, try await head(project) == commit else { throw Problem.unavailable }
            guard status.data.isEmpty else { return (.fail, "작업 트리 변경 있음") }
            // Never recurse into another repository with its own filter configuration.
            let modes = try await git(project, ["ls-files", "--format=%(objectmode)"])
            guard modes.status == 0, modes.data.range(of: Data("160000\n".utf8)) == nil else {
                return (.unknown, "하위 저장소 상태 별도 확인 필요")
            }
            return (.pass, "HEAD 일치 · 변경 없음")
        } catch { return (.unknown, "Git 상태 확인 불가") }
    }

    private static func interface() -> (ExpertState, String) {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0 else { return (.unknown, "인터페이스 조회 불가") }
        defer { freeifaddrs(list) }
        var cursor = list
        while let item = cursor?.pointee {
            let flags = item.ifa_flags
            let active = UInt32(IFF_UP | IFF_RUNNING)
            if flags & (active | UInt32(IFF_LOOPBACK)) == active,
               let family = item.ifa_addr?.pointee.sa_family, family == AF_INET || family == AF_INET6 {
                return (.pass, "활성 비루프백 IP 인터페이스 확인")
            }
            cursor = item.ifa_next
        }
        return (.fail, "활성 비루프백 IP 인터페이스 없음")
    }

    private static func dns() -> (ExpertState, String) {
        guard let store = SCDynamicStoreCreate(nil, "ExpertProbe" as CFString, nil, nil) else { return (.unknown, "DNS 설정 조회 불가") }
        let key = SCDynamicStoreKeyCreateNetworkGlobalEntity(nil, kSCDynamicStoreDomainState, kSCEntNetDNS)
        let config = SCDynamicStoreCopyValue(store, key) as? [String: Any]
        let servers = config?[kSCPropNetDNSServerAddresses as String] as? [String]
        return servers?.contains(where: { !$0.isEmpty }) == true ? (.pass, "DNS 서버 설정 확인") : (.fail, "DNS 서버 설정 없음")
    }

    private static func ai(_ args: [String]) async throws -> Output {
        guard let cli = Bundle.main.resourceURL?.appendingPathComponent("maru") else { throw Problem.unavailable }
        return try await command(cli.path, ["ai"] + args, model: true)
    }

    static func endpoints() async throws -> [LLMEndpoint] {
        let output = try await ai(["environments"])
        guard output.status == 0, let rows = try? JSONDecoder().decode([LLMEndpoint].self, from: output.data) else { throw Problem.registration }
        return rows
    }

    private struct Inventory: Decodable { let base: String; let models: [String] }

    private static func inspect(_ endpoint: LLMEndpoint) async throws -> ((ExpertState, String), (ExpertState, String)) {
        guard try await endpoints().contains(where: { $0.base == endpoint.base && $0.transport == endpoint.transport && $0.models == endpoint.models }) else { throw Problem.registration }
        let unknown: (ExpertState, String) = (.unknown, "모델 목록 확인 불가")
        guard let result = try? await ai(["inspect", endpoint.base]) else { return ((.unknown, "모델 검사 중단"), unknown) }
        if result.status != 0 {
            // The CLI rejects an empty or oversized inventory before returning JSON.
            if result.text == "사용 가능한 모델 ID가 없거나 512개를 초과합니다." {
                return ((.pass, "모델 API 응답 확인"), (.fail, "사용 가능한 모델 목록 없음 또는 한도 초과"))
            }
            if result.text == "모델 API 연결 실패 · 주소, 포트와 서버 상태를 확인하세요." {
                return ((.fail, "모델 API 연결 실패"), unknown)
            }
            return ((.unknown, "등록 환경 또는 접근 권한 확인 필요"), unknown)
        }
        guard let inventory = try? JSONDecoder().decode(Inventory.self, from: result.data), inventory.base == endpoint.base else { return ((.unknown, "모델 응답 확인 불가"), unknown) }
        return ((.pass, "모델 API 응답 확인"), inventory.models.isEmpty ? (.fail, "모델 목록 비어 있음") : (.pass, "사용 가능한 모델 확인"))
    }

    private struct Output {
        let status: Int32
        let data: Data
        var text: String { String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) }
    }

    // Dedicated, uncached reads. Bound both output and elapsed time, including a stalled pipe.
    private static func command(_ path: String, _ arguments: [String], model: Bool = false) async throws -> Output {
        try Task.checkCancellation()
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        process.currentDirectoryURL = FileManager.default.homeDirectoryForCurrentUser
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = pipe
        if model { process.standardError = pipe } else { process.standardError = FileHandle.nullDevice }
        if !model {
            process.environment = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "GIT_CONFIG_GLOBAL": "/dev/null",
                                   "GIT_CONFIG_NOSYSTEM": "1", "GIT_NO_LAZY_FETCH": "1", "GIT_ALLOW_PROTOCOL": "",
                                   "GIT_TERMINAL_PROMPT": "0", "LC_ALL": "C"]
        }
        let fd = pipe.fileHandleForReading.fileDescriptor
        guard fcntl(fd, F_SETFL, O_NONBLOCK) != -1 else { throw Problem.unavailable }
        do { try process.run() } catch { throw Problem.unavailable }
        defer { if process.isRunning { kill(process.processIdentifier, SIGKILL) } }
        let deadline = ContinuousClock.now + .seconds(model ? 30 : 12)
        var data = Data(), buffer = [UInt8](repeating: 0, count: 16384)
        while true {
            try Task.checkCancellation()
            guard ContinuousClock.now < deadline else { throw Problem.unavailable }
            let count = read(fd, &buffer, buffer.count)
            if count > 0 {
                guard data.count + count <= 2_097_152 else { throw Problem.unavailable }
                data.append(contentsOf: buffer.prefix(count))
            } else if count == 0 && !process.isRunning {
                guard process.terminationReason == .exit else { throw Problem.unavailable }
                return Output(status: process.terminationStatus, data: data)
            } else {
                guard count == 0 || errno == EAGAIN || errno == EINTR else { throw Problem.unavailable }
                try await Task.sleep(for: .milliseconds(25))
            }
        }
    }
}
