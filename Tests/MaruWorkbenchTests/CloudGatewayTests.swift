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
