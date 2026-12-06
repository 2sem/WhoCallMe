//
//  WhoCallMeTests.swift
//  WhoCallMeTests
//
//  Created by 영준 이 on 2016. 3. 10..
//  Copyright © 2016년 leesam. All rights reserved.
//

import XCTest
import Contacts
import SwiftData
@testable import App

class WhoCallMeTests: XCTestCase {
    
    override func setUp() {
        super.setUp()
        // Put setup code here. This method is called before the invocation of each test method in the class.
    }
    
    override func tearDown() {
        // Put teardown code here. This method is called after the invocation of each test method in the class.
        super.tearDown()
    }
    
    func testExample() {
        // This is an example of a functional test case.
        // Use XCTAssert and related functions to verify your tests produce the correct results.
    }

    // MARK: - Convert All ad-gating counter

    func testConvertAllCountGating() {
        let key = LSDefaults.Keys.ConvertAllCount
        let saved = LSDefaults.Defaults.object(forKey: key)
        defer {
            if let saved {
                LSDefaults.Defaults.set(saved, forKey: key)
            } else {
                LSDefaults.Defaults.removeObject(forKey: key)
            }
        }

        LSDefaults.ConvertAllCount = 0
        // First Convert All ever is free.
        XCTAssertEqual(LSDefaults.ConvertAllCount, 0)

        LSDefaults.increaseConvertAllCount()
        // Second and every subsequent run is ad-gated.
        XCTAssertEqual(LSDefaults.ConvertAllCount, 1)

        LSDefaults.increaseConvertAllCount()
        XCTAssertEqual(LSDefaults.ConvertAllCount, 2)
    }
    
    // MARK: - Fire-and-forget interstitial

    /// `showInterstitial` must be a safe no-op before `setup()` has wired a
    /// `GADManager` — the `gadManager?` optional-chain should simply do nothing.
    @MainActor
    func testShowInterstitialDoesNotThrowWhenUnprepared() {
        let manager = SwiftUIAdManager()
        manager.showInterstitial(unit: .full)
        // No crash, no GADManager touched — reaching here is the assertion.
        XCTAssertFalse(manager.isReady)
    }

    func testPerformanceExample() {
        // This is an example of a performance test case.
        self.measure {
            // Put the code you want to measure the time of here.
        }
    }
    
}

@MainActor
final class ConvertOneSelectedContactTests: XCTestCase {
    private func withFixture(
        _ body: (ModelContext, SelectedContactStoreStub) async throws -> Void
    ) async throws {
        let keys = [
            LSDefaults.Keys.needMakeChoseong,
            LSDefaults.Keys.needMakeIncomingPhoto,
            LSDefaults.Keys.needGenerateNickname,
            LSDefaults.Keys.needContainsOrg,
            LSDefaults.Keys.needContainsDept,
            LSDefaults.Keys.needContainsJob,
        ]
        let defaults = LSDefaults.Defaults
        let previous = keys.map { defaults.object(forKey: $0) }
        defer {
            for (key, value) in zip(keys, previous) {
                if let value {
                    defaults.set(value, forKey: key)
                } else {
                    defaults.removeObject(forKey: key)
                }
            }
        }
        LSDefaults.needMakeChoseong = false
        LSDefaults.needMakeIncomingPhoto = false
        LSDefaults.needGenerateNickname = false
        LSDefaults.needContainsOrg = true
        LSDefaults.needContainsDept = true
        LSDefaults.needContainsJob = true

        let container = try ModelContainer(
            for: ContactBackup.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        try await body(ModelContext(container), SelectedContactStoreStub())
    }

    private func makeContact(_ name: String) -> CNMutableContact {
        let contact = CNMutableContact()
        contact.givenName = name
        contact.organizationName = "Fixture Company"
        contact.departmentName = "Fixture Department"
        contact.jobTitle = "Fixture Title"
        return contact
    }

    func testConvertOneSavesExactSelectedIDBeforePersistingBackup() async throws {
        try await withFixture { context, store in
            let selected = makeContact("Selected")
            let other = makeContact("Other")
            store.results = [other, selected]
            store.beforeSave = {
                XCTAssertEqual(try context.fetchCount(FetchDescriptor<ContactBackup>()), 0)
            }
            let service = ContactService(modelContext: context, selectedContactStore: store)

            try await service.convertOne(selected.identifier)

            XCTAssertEqual(store.requestedIDs, [selected.identifier])
            XCTAssertEqual(store.savedIDs, [selected.identifier])
            XCTAssertEqual(store.savedSuffix, "Fixture Company/Fixture Department/Fixture Title")
            let backups = try context.fetch(FetchDescriptor<ContactBackup>())
            XCTAssertEqual(backups.count, 1)
            XCTAssertEqual(backups.first?.id, selected.identifier)
            XCTAssertEqual(backups.first?.generatedSuffix, store.savedSuffix)
            XCTAssertEqual(other.nameSuffix, "")
        }
    }

    func testMissingSelectedContactDoesNotSaveOrPersistBackup() async throws {
        try await withFixture { context, store in
            let service = ContactService(modelContext: context, selectedContactStore: store)
            do {
                try await service.convertOne("missing")
                XCTFail("Missing selection must not report success")
            } catch ContactError.selectedContactUnavailable {
            } catch {
                XCTFail("Unexpected error: \(error)")
            }
            XCTAssertEqual(store.requestedIDs, ["missing"])
            XCTAssertTrue(store.savedIDs.isEmpty)
            XCTAssertEqual(try context.fetchCount(FetchDescriptor<ContactBackup>()), 0)
        }
    }

    func testMismatchedFetchedContactDoesNotSaveOrPersistBackup() async throws {
        try await withFixture { context, store in
            let other = makeContact("Other")
            store.results = [other]
            let service = ContactService(modelContext: context, selectedContactStore: store)
            do {
                try await service.convertOne("selected-id")
                XCTFail("Mismatched selection must not report success")
            } catch ContactError.selectedContactUnavailable {
            } catch {
                XCTFail("Unexpected error: \(error)")
            }
            XCTAssertEqual(store.requestedIDs, ["selected-id"])
            XCTAssertTrue(store.savedIDs.isEmpty)
            XCTAssertEqual(other.nameSuffix, "")
            XCTAssertEqual(try context.fetchCount(FetchDescriptor<ContactBackup>()), 0)
        }
    }

    func testRejectedWriteDoesNotReportSuccessOrPersistBackup() async throws {
        try await withFixture { context, store in
            let selected = makeContact("Selected")
            store.results = [selected]
            store.rejectSave = true
            let service = ContactService(modelContext: context, selectedContactStore: store)
            do {
                try await service.convertOne(selected.identifier)
                XCTFail("Rejected write must not report success")
            } catch ContactError.selectedContactWriteFailed {
            } catch {
                XCTFail("Unexpected error: \(error)")
            }
            XCTAssertEqual(store.savedIDs, [selected.identifier])
            XCTAssertEqual(selected.nameSuffix, "")
            XCTAssertEqual(try context.fetchCount(FetchDescriptor<ContactBackup>()), 0)
        }
    }

    func testRejectedWritePreservesExistingBackup() async throws {
        try await withFixture { context, store in
            let selected = makeContact("Selected")
            let backup = ContactBackup(id: selected.identifier)
            backup.suffix = "original"
            backup.generatedSuffix = "previous"
            context.insert(backup)
            try context.save()
            store.results = [selected]
            store.rejectSave = true
            let service = ContactService(modelContext: context, selectedContactStore: store)
            do {
                try await service.convertOne(selected.identifier)
                XCTFail("Rejected write must not report success")
            } catch ContactError.selectedContactWriteFailed {
            } catch {
                XCTFail("Unexpected error: \(error)")
            }
            let backups = try context.fetch(FetchDescriptor<ContactBackup>())
            XCTAssertEqual(backups.count, 1)
            XCTAssertEqual(backups.first?.suffix, "original")
            XCTAssertEqual(backups.first?.generatedSuffix, "previous")
        }
    }
}

@MainActor
private final class SelectedContactStoreStub: SelectedContactStore {
    var results: [CNContact] = []
    var requestedIDs: [String] = []
    var savedIDs: [String] = []
    var savedSuffix: String?
    var rejectSave = false
    var beforeSave: (() throws -> Void)?

    func requestAccessForSelectedContact() async throws {}

    func fetch(identifiers: [String], keys: [CNKeyDescriptor]) async throws -> [CNContact] {
        requestedIDs = identifiers
        return results
    }

    func save(_ contact: CNMutableContact) async throws {
        savedIDs.append(contact.identifier)
        savedSuffix = contact.nameSuffix
        try beforeSave?()
        if rejectSave {
            throw NSError(domain: "Issue91Test", code: 1)
        }
    }
}
