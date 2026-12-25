import Foundation

enum DevelopmentNetwork {
    static func check(home: URL, operation: String) throws {
        let profile = home.appendingPathComponent("Library/Application Support/MARU WorkBench/network/profile")
        let fleet = home.appendingPathComponent(".config/maru/fleet.json")
        for file in [profile, fleet] {
            var info = stat()
            if lstat(file.path, &info) != 0 {
                if errno == ENOENT { continue }
                throw SprintIssue("기기 정책을 읽을 수 없습니다.")
            }
            guard info.st_mode & S_IFMT == S_IFREG, info.st_size < 65536, info.st_uid == getuid() else {
                throw SprintIssue("기기 정책 파일을 확인하세요.")
            }
            if file == profile {
                guard try String(contentsOf: file, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines) == "personal" else {
                    throw SprintIssue("\(operation) · 개발환경에서만 허용됩니다.")
                }
            } else {
                struct Policy: Decodable { let offline: Bool? }
                guard try JSONDecoder().decode(Policy.self, from: Data(contentsOf: file)).offline != true else {
                    throw SprintIssue("\(operation) · 오프라인 모드에서는 사용할 수 없습니다.")
                }
            }
        }
    }
}
