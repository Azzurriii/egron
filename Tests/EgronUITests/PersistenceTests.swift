import Foundation
import SQLite3
import Testing
@testable import EgronCore
@testable import EgronUI

@MainActor
@Suite("Persistence") struct PersistenceTests {
    @Test func sqliteErrorText() {
        let full = SQLiteError(code: SQLITE_FULL, message: "database or disk is full", sql: "COMMIT")
        #expect(full.localizedText == "Your disk is full. Free up some space, then try again.")
        let busy = SQLiteError(code: SQLITE_BUSY, message: "database is locked", sql: "COMMIT")
        #expect(busy.localizedText == "SQLite error 5: database is locked")
    }

    @Test func failedWritesRetryInOrder() async throws {
        let model = AppModel(store: try Store(location: .memory))
        model.isLoaded = true
        model.persistenceRetryDelay = { _ in .milliseconds(5) }
        var saved: [String] = []
        var failures = 0
        model.applyPersist = { op, store in
            guard case .setting(let key, let value) = op else { return try await op.apply(to: store) }
            if key == "first", failures == 0 {
                failures += 1
                throw SQLiteError(code: SQLITE_FULL, message: "database or disk is full", sql: "COMMIT")
            }
            try await op.apply(to: store)
            saved.append("\(key)=\(value)")
        }
        model.persist(.setting("first", "1"))
        model.persist(.setting("second", "2"))
        model.persist(.setting("third", "3"))
        for _ in 0..<1000 where saved.count < 3 || model.persistenceUnavailable {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(saved == ["first=1", "second=2", "third=3"])
        #expect(failures == 1)
        #expect(try await model.store.setting("first") == "1")
        #expect(try await model.store.setting("second") == "2")
        #expect(try await model.store.setting("third") == "3")
    }

    @Test func clearsPersistenceUnavailableAfterRetrySucceeds() async throws {
        let model = AppModel(store: try Store(location: .memory))
        model.isLoaded = true
        model.persistenceRetryDelay = { _ in .milliseconds(50) }
        var attempts = 0
        model.applyPersist = { op, store in
            if case .setting(StoreKey.mode, _) = op {
                attempts += 1
                if attempts == 1 {
                    throw SQLiteError(code: SQLITE_FULL, message: "database or disk is full", sql: "COMMIT")
                }
            }
            try await op.apply(to: store)
        }
        model.persist(.setting(StoreKey.mode, OperatingMode.silentDeny.rawValue))
        await withCheckedContinuation { model.persist(.barrier($0)) }
        #expect(model.persistenceUnavailable)
        #expect(attempts == 1)
        #expect(model.lastError?.message == "Your disk is full. Free up some space, then try again.")
        model.lastError = nil
        for _ in 0..<1000 where model.persistenceUnavailable {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(attempts == 2)
        #expect(!model.persistenceUnavailable)
        #expect(model.lastError == nil)
        #expect(try await model.store.setting(StoreKey.mode) == OperatingMode.silentDeny.rawValue)
    }
}
