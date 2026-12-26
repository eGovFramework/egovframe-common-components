import Foundation

// An app-only tool: the only input is the already approved public question.
// Reconstruct the second request locally; never replay arbitrary model output.
enum GatewayToolProbe {
    static let name = "public_text_size"
    static let description = "Return the character count and UTF-8 byte count of the public question."

    enum Phase {
        case text, request, result(String)
    }

    static func result(_ question: String) -> String {
        "characters=\(question.count); utf8_bytes=\(question.utf8.count)"
    }

    static func payload(model: String, question: String, anthropic: Bool, phase: Phase) throws -> Data {
        var messages: [[String:Any]] = [["role":"user", "content":question]]
        var body: [String:Any] = ["model":model, "max_tokens":128, "stream":false]
        let parameters: [String:Any] = ["type":"object", "properties":[String:String](), "additionalProperties":false]
        switch phase {
        case .text: break
        case .request:
            if anthropic {
                body["tools"] = [["name":name, "description":description, "input_schema":parameters]]
                body["tool_choice"] = ["type":"tool", "name":name]
            } else {
                let function: [String:Any] = ["name":name, "description":description, "parameters":parameters]
                body["tools"] = [["type":"function", "function":function]]
                body["tool_choice"] = ["type":"function", "function":["name":name]]
            }
        case .result(let id):
            if anthropic {
                let use: [String:Any] = ["type":"tool_use", "id":id, "name":name, "input":[String:String]()]
                messages.append(["role":"assistant", "content":[use]])
                messages.append(["role":"user", "content":[["type":"tool_result", "tool_use_id":id, "content":result(question)]]])
                body["tools"] = [["name":name, "description":description, "input_schema":parameters]]
                body["tool_choice"] = ["type":"none"]
            } else {
                let call: [String:Any] = ["id":id, "type":"function", "function":["name":name,"arguments":"{}"]]
                messages.append(["role":"assistant", "tool_calls":[call]])
                messages.append(["role":"tool", "tool_call_id":id, "content":result(question)])
            }
        }
        body["messages"] = messages
        return try JSONSerialization.data(withJSONObject: body)
    }

    static func requireFinalText(_ data: Data, anthropic: Bool) throws {
        let invalid = CloudGateway.Failure("도구 결과 후 최종 답변을 확인하지 못했습니다. 추가 요청은 보내지 않았습니다.")
        guard let body = try JSONSerialization.jsonObject(with: data) as? [String:Any] else { throw invalid }
        if anthropic {
            guard body["stop_reason"] as? String == "end_turn",
                  let blocks = body["content"] as? [[String:Any]], !blocks.isEmpty,
                  blocks.allSatisfy({ $0["type"] as? String == "text" }) else { throw invalid }
        } else {
            guard let choices = body["choices"] as? [[String:Any]], choices.count == 1,
                  choices[0]["finish_reason"] as? String == "stop",
                  let message = choices[0]["message"] as? [String:Any],
                  message["tool_calls"] == nil, message["function_call"] == nil else { throw invalid }
        }
    }

    static func callID(_ data: Data, anthropic: Bool) throws -> String {
        let invalid = CloudGateway.Failure("승인한 글자 수 조회 한 건만 허용합니다. 후속 요청은 보내지 않았습니다.")
        guard let body = try JSONSerialization.jsonObject(with: data) as? [String:Any] else { throw invalid }
        let id: String?
        if anthropic {
            guard body["stop_reason"] as? String == "tool_use",
                  let blocks = body["content"] as? [[String:Any]], blocks.count == 1,
                  blocks[0]["type"] as? String == "tool_use", blocks[0]["name"] as? String == name,
                  let arguments = blocks[0]["input"] as? [String:Any], arguments.isEmpty else { throw invalid }
            id = blocks[0]["id"] as? String
        } else {
            guard let choices = body["choices"] as? [[String:Any]], choices.count == 1,
                  choices[0]["finish_reason"] as? String == "tool_calls",
                  let message = choices[0]["message"] as? [String:Any], message["role"] as? String == "assistant",
                  let calls = message["tool_calls"] as? [[String:Any]], calls.count == 1,
                  calls[0]["type"] as? String == "function", let function = calls[0]["function"] as? [String:Any],
                  function["name"] as? String == name, let raw = function["arguments"] as? String,
                  let arguments = try JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String:Any], arguments.isEmpty else { throw invalid }
            id = calls[0]["id"] as? String
        }
        guard let id, id.wholeMatch(of: #/[A-Za-z0-9_-]{1,128}/#) != nil else { throw invalid }
        return id
    }
}
