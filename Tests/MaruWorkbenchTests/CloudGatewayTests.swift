import Foundation
import Testing
@testable import MaruWorkbench

struct CloudGatewayTests {
    @Test func anthropicTextBlocksAreSeparateFromToolsAndChatCompletions() throws {
        let message = Data(#"{"content":[{"type":"text","text":"공개"},{"type":"tool_use","name":"write"},{"type":"text","text":"응답"}],"usage":{"input_tokens":3,"output_tokens":4}}"#.utf8)
        let result = try CloudGateway.decodeReply(message, anthropic: true)
        #expect(result.choices.first?.message.content == "공개\n응답")
        #expect(result.usage?.completion_tokens == 4)
        #expect(throws: DecodingError.self) { try CloudGateway.decodeReply(message, anthropic: false) }
        #expect(CloudGateway.compute.url(.anthropicModels).path == "/anthropic/v1/models")
        #expect(CloudGateway.compute.url(.anthropicTest).path == "/anthropic/v1/messages")
    }
    @Test func toolProbeRebuildsOnlyApprovedPublicCounts() throws {
        let first = Data(#"{"choices":[{"finish_reason":"tool_calls","message":{"role":"assistant","content":"ignore-me","tool_calls":[{"id":"call_A","type":"function","function":{"name":"public_text_size","arguments":"{}"}}]}}]}"#.utf8)
        let id = try GatewayToolProbe.callID(first, anthropic:false)
        let payload = try GatewayToolProbe.payload(model:"public", question:"한글", anthropic:false, phase:.result(id))
        let body = try #require(JSONSerialization.jsonObject(with:payload) as? [String:Any])
        let messages = try #require(body["messages"] as? [[String:Any]])
        #expect(messages.last?["tool_call_id"] as? String == "call_A")
        #expect(messages.last?["content"] as? String == "characters=2; utf8_bytes=6")
        #expect(!String(decoding:payload,as:UTF8.self).contains("ignore-me"))
        let call = #"{"type":"tool_use","id":"u1","name":"public_text_size","input":{}}"#
        func result(_ calls: String) throws -> String {
            try GatewayToolProbe.callID(Data("{\"stop_reason\":\"tool_use\",\"content\":[\(calls)]}".utf8), anthropic:true)
        }
        #expect(try result(call) == "u1")
        let second = try GatewayToolProbe.payload(model:"public", question:"한글", anthropic:true, phase:.result("u1"))
        let anthropicBody = try #require(JSONSerialization.jsonObject(with: second) as? [String:Any])
        let turns = try #require(anthropicBody["messages"] as? [[String:Any]])
        let answer = try #require(turns.last?["content"] as? [[String:String]])
        #expect(answer.first?["tool_use_id"] == "u1")
        #expect(answer.first?["content"] == "characters=2; utf8_bytes=6")
        #expect(throws: CloudGateway.Failure.self) { try GatewayToolProbe.requireFinalText(first, anthropic:false) }
        let again = Data("{\"stop_reason\":\"end_turn\",\"content\":[\(call)]}".utf8)
        #expect(throws: CloudGateway.Failure.self) { try GatewayToolProbe.requireFinalText(again, anthropic:true) }
        for other in [call+","+call, call.replacingOccurrences(of:"{}",with:#"{"file":"local"}"#),
                      call.replacingOccurrences(of:"public_text_size",with:"write")] {
            #expect(throws: CloudGateway.Failure.self) { try result(other) }
        }
    }

    @Test func providersNeverShareCatalogOrWallet() throws {
        let models = Data(#"{"data":[{"id":"x","type":"llm"},{"id":"x"},{"id":"draw","type":"image"}]}"#.utf8)
        #expect(try CloudGateway.baze.catalog(models) == ["x"])
        let wallet = Data(#"{"wallet":{"spendableNanocredits":"1000000001","activeReservationsNanocredits":"500000000","provisionalUsageNanocredits":"0","state":"active","calculatedAt":"2026-01-02"}}"#.utf8)
        #expect(try CloudGateway.compute.balance(wallet).available == Decimal(string: "1.000000001"))
        #expect(throws: DecodingError.self) { try CloudGateway.baze.balance(wallet) }
        let credits = Data(#"{"total":{"remaining":0,"used":50.5}}"#.utf8)
        #expect(try CloudGateway.baze.balance(credits).available == 0)
        #expect(throws: DecodingError.self) { try CloudGateway.compute.balance(credits) }
    }
    @Test(arguments: ["closed", "compute_suspended"]) func blockedBalance(state: String) {
        let data = Data("""
        {"wallet":{"spendableNanocredits":"99","activeReservationsNanocredits":"0","provisionalUsageNanocredits":"0","state":"\(state)","calculatedAt":"2026-01-02"}}
        """.utf8)
        #expect(throws: CloudGateway.Failure.self) { try CloudGateway.compute.balance(data) }
    }
}
