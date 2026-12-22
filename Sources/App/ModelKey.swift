import Foundation
import Security

struct KeyTarget:Decodable {let service,base:String}

enum ModelKey {
    static func store(_ target:KeyTarget,_ data:Data) throws {
        guard !data.isEmpty, data.count<=4096, data.allSatisfy({$0>=33 && $0<=126}) else {
            throw NSError(domain:"MARU",code:1,userInfo:[NSLocalizedDescriptionKey:"API 키 형식을 확인하세요."])
        }
        let match:[String:Any] = [kSecClass as String:kSecClassGenericPassword,
                                  kSecAttrAccount as String:NSUserName(),kSecAttrService as String:target.service]
        let value:[String:Any] = [kSecValueData as String:data,kSecAttrLabel as String:"MARU · "+target.base]
        var status = SecItemAdd(match.merging(value){_,v in v} as CFDictionary,nil)
        if status == errSecDuplicateItem {status = SecItemUpdate(match as CFDictionary,value as CFDictionary)}
        guard status == errSecSuccess else {throw NSError(domain:NSOSStatusErrorDomain,code:Int(status))}
    }
}

#if MARU_KEY_HELPER
@main struct MaruKeyStore {
    static func main() {
        let args = CommandLine.arguments
        guard args.count == 3,
              args[1].range(of:"^local[.]maru[.]omp[.][a-f0-9]{24}$",options:.regularExpression) != nil,
              args[2].range(of:"^http://100[.][0-9]{1,3}[.][0-9]{1,3}[.][0-9]{1,3}:8080/v1$",options:.regularExpression) != nil,
              isatty(STDIN_FILENO) == 0 else {exit(2)}
        let data = FileHandle.standardInput.readDataToEndOfFile()
        do {try ModelKey.store(KeyTarget(service:args[1],base:args[2]),data)}
        catch {exit(1)}
    }
}
#endif
