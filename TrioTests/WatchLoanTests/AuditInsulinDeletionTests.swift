import CoreData
import Foundation
import Testing

@testable import Trio

@Suite("Watch loan: deleting insulin found at take back", .serialized) struct AuditInsulinDeletionTests {
    private func message(id: String) async throws -> String {
        let context = try await CoreDataStack.createForTests().newTaskContext()
        return try await context.perform {
            let event = PumpEventStored(context: context)
            event.id = id
            event.timestamp = Date()
            event.type = PumpEventStored.EventType.bolus.rawValue
            let bolus = BolusStored(context: context)
            bolus.amount = 1.5
            bolus.pumpEvent = event
            return try #require(History.DeletionTarget.insulin(event).message(units: .mgdL))
        }
    }

    @Test("Deleting it warns that the pump really gave it") func warns() async throws {
        let text = try await message(id: WatchLoanAudit.auditBolusIDPrefix + "1")
        #expect(text.contains("really gave this insulin"))
        #expect(text.contains("too much insulin"))
    }

    @Test("Any other bolus keeps the short message") func otherBolus() async throws {
        #expect(try await !message(id: "bolus-1").contains("really gave"))
    }
}
