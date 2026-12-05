//
//  SMSConversationTests.swift
//  TetherTests
//

import Foundation
import Testing
@testable import Tether

struct SMSConversationTests {
    private func message(_ type: Int, _ addresses: [String]) -> SMSMessage {
        SMSMessage(body: "Hi", addresses: addresses, date: .now, type: type, threadId: 7, read: true)
    }

    @Test func incomingMessagesNameTheFirstAddressAsSender() {
        #expect(message(1, ["+33 6 12 34 56 78", "+33 6 98 76 54 32"]).sender == "+33 6 12 34 56 78")
        #expect(message(2, ["+33 6 12 34 56 78", "+33 6 98 76 54 32"]).sender == nil)
    }

    @Test func groupsNameEachNewSender() {
        let group = SMSConversation(threadId: 7, addresses: ["+33612345678", "+33698765432"])
        let fromAlex = message(1, ["+33612345678", "+33698765432"])
        let fromAlexAgain = message(1, ["06 12 34 56 78", "+33698765432"])
        let fromSam = message(1, ["+33698765432", "+33612345678"])
        let mine = message(2, ["+33612345678", "+33698765432"])

        #expect(group.showsSender(of: fromAlex, after: nil))
        #expect(!group.showsSender(of: fromAlexAgain, after: fromAlex))
        #expect(group.showsSender(of: fromSam, after: fromAlex))
        #expect(group.showsSender(of: fromAlex, after: mine))
        #expect(!group.showsSender(of: mine, after: fromSam))
    }

    @Test func oneToOneConversationsNameNobody() {
        let single = SMSConversation(threadId: 8, addresses: ["+33612345678"])
        #expect(!single.showsSender(of: message(1, ["+33612345678"]), after: nil))
    }
}
