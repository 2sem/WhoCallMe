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
import UIKit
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
            LSDefaults.Keys.needPhotoContainsOrg,
            LSDefaults.Keys.needPhotoContainsDept,
            LSDefaults.Keys.needPhotoContainsJob,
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

    func testConvertOneSkipsContactsWithoutUsablePhotoMaterialOrOtherChanges() async throws {
        for scenario in 0..<3 {
            try await withFixture { context, store in
                LSDefaults.needMakeIncomingPhoto = true
                LSDefaults.needPhotoContainsOrg = false
                LSDefaults.needPhotoContainsDept = true
                LSDefaults.needPhotoContainsJob = true
                LSDefaults.needContainsOrg = false
                LSDefaults.needContainsDept = false
                LSDefaults.needContainsJob = false

                let selected = CNMutableContact()
                selected.givenName = "Selected"
                if scenario == 1 {
                    selected.organizationName = "Disabled photo field"
                    selected.departmentName = " \t\n"
                    selected.jobTitle = "\n "
                } else if scenario == 2 {
                    selected.imageData = Data([0x00, 0x01, 0x02])
                }
                store.results = [selected]
                let service = ContactService(modelContext: context, selectedContactStore: store)

                try await service.convertOne(selected.identifier)

                XCTAssertEqual(store.requestedIDs, [selected.identifier], "scenario \(scenario)")
                XCTAssertTrue(store.savedIDs.isEmpty, "scenario \(scenario)")
                XCTAssertEqual(try context.fetchCount(FetchDescriptor<ContactBackup>()), 0, "scenario \(scenario)")
            }
        }
    }

    func testConvertOneSavesSuffixWithoutGeneratingIconOnlyPhoto() async throws {
        try await withFixture { context, store in
            LSDefaults.needMakeIncomingPhoto = true
            LSDefaults.needPhotoContainsOrg = false
            LSDefaults.needPhotoContainsDept = false
            LSDefaults.needPhotoContainsJob = false
            LSDefaults.needContainsOrg = true
            LSDefaults.needContainsDept = false
            LSDefaults.needContainsJob = false
            let selected = CNMutableContact()
            selected.givenName = "Suffix only"
            selected.organizationName = "Company"
            store.results = [selected]
            let service = ContactService(modelContext: context, selectedContactStore: store)

            try await service.convertOne(selected.identifier)

            XCTAssertEqual(store.savedIDs, [selected.identifier])
            XCTAssertEqual(store.savedSuffix, "Company")
            XCTAssertNil(store.savedImageData)
            let backups = try context.fetch(FetchDescriptor<ContactBackup>())
            XCTAssertEqual(backups.count, 1)
            let backup = try XCTUnwrap(backups.first)
            XCTAssertEqual(backup.id, selected.identifier)
            XCTAssertEqual(backup.generatedSuffix, "Company")
            XCTAssertNil(backup.generatedImage)
        }
    }

    func testConvertOneGeneratesImageFromOriginalPhoto() async throws {
        try await withFixture { context, store in
            LSDefaults.needMakeIncomingPhoto = true
            LSDefaults.needPhotoContainsOrg = false
            LSDefaults.needPhotoContainsDept = false
            LSDefaults.needPhotoContainsJob = false
            LSDefaults.needContainsOrg = false
            LSDefaults.needContainsDept = false
            LSDefaults.needContainsJob = false
            let selected = CNMutableContact()
            selected.givenName = "Photo"
            let original = makeTestPhoto(.red)
            selected.imageData = original
            store.results = [selected]
            let service = ContactService(modelContext: context, selectedContactStore: store)

            try await service.convertOne(selected.identifier)

            XCTAssertEqual(store.savedIDs, [selected.identifier])
            let rendered = try XCTUnwrap(store.savedImageData)
            XCTAssertNotNil(UIImage(data: rendered))
            XCTAssertNotEqual(rendered, original)
            let backups = try context.fetch(FetchDescriptor<ContactBackup>())
            XCTAssertEqual(backups.count, 1)
            let backup = try XCTUnwrap(backups.first)
            XCTAssertEqual(backup.id, selected.identifier)
            XCTAssertEqual(backup.imageData, original)
            XCTAssertEqual(backup.generatedImage, rendered)
        }
    }

    func testConvertAllEnabledPhotoTextFieldsStillProduceAnImage() async throws {
        // Each text field must independently be sufficient when the other
        // photo fields are disabled and there is no original photo.
        for field in 0..<3 {
            try await withFixture { context, _ in
                LSDefaults.needMakeIncomingPhoto = true
                LSDefaults.needPhotoContainsOrg = field == 0
                LSDefaults.needPhotoContainsDept = field == 1
                LSDefaults.needPhotoContainsJob = field == 2
                let selected = CNMutableContact()
                selected.givenName = "Selected"
                selected.organizationName = field == 0 ? "Company" : ""
                selected.departmentName = field == 1 ? "Department" : ""
                selected.jobTitle = field == 2 ? "Title" : ""
                var saved: [CNMutableContact] = []

                try await ContactService(modelContext: context).convertAll(
                    contacts: [selected],
                    onProgress: { _, _ in },
                    isCancelled: { false },
                    save: { saved.append($0) }
                )

                XCTAssertEqual(saved.map(\.identifier), [selected.identifier], "field \(field)")
                let imageData = try XCTUnwrap(saved.first?.imageData, "field \(field)")
                XCTAssertNotNil(UIImage(data: imageData), "field \(field)")
                let backup = try XCTUnwrap(context.fetch(FetchDescriptor<ContactBackup>()).first)
                XCTAssertEqual(backup.generatedImage, imageData, "field \(field)")
                XCTAssertNil(backup.imageData, "field \(field)")
            }
        }
    }

    func testConvertAllSkipsNoOpRowsWithDisabledOrWhitespaceOnlyPhotoFields() async throws {
        try await withFixture { context, _ in
            LSDefaults.needMakeIncomingPhoto = true
            LSDefaults.needPhotoContainsOrg = false
            LSDefaults.needPhotoContainsDept = true
            LSDefaults.needPhotoContainsJob = true
            LSDefaults.needContainsOrg = false
            LSDefaults.needContainsDept = false
            LSDefaults.needContainsJob = false

            let disabled = CNMutableContact()
            disabled.givenName = "Disabled field"
            disabled.organizationName = "Hidden company"
            let whitespace = CNMutableContact()
            whitespace.givenName = "Whitespace"
            whitespace.departmentName = " \t\n"
            whitespace.jobTitle = "\n  "
            let empty = CNMutableContact()
            empty.givenName = "Empty"

            var saved: [String] = []
            var progress: [Int] = []
            var totals: [Int] = []
            let service = ContactService(modelContext: context)
            try await service.convertAll(
                contacts: [disabled, whitespace, empty],
                onProgress: { done, total in progress.append(done); totals.append(total) },
                isCancelled: { false },
                save: { saved.append($0.identifier) }
            )

            XCTAssertTrue(saved.isEmpty)
            XCTAssertEqual(service.backupCount, 0)
            XCTAssertEqual(progress, [1, 2, 3])
            XCTAssertEqual(totals, [3, 3, 3])
        }
    }

    func testConvertAllMixedBatchWritesOnlyContactsWithUsablePhotoMaterial() async throws {
        try await withFixture { context, _ in
            LSDefaults.needMakeIncomingPhoto = true
            LSDefaults.needPhotoContainsOrg = true
            LSDefaults.needPhotoContainsDept = false
            LSDefaults.needPhotoContainsJob = false
            LSDefaults.needContainsOrg = false
            LSDefaults.needContainsDept = false
            LSDefaults.needContainsJob = false

            let empty = CNMutableContact()
            empty.givenName = "No material"
            let text = CNMutableContact()
            text.givenName = "Text"
            text.organizationName = "Company"
            let photo = CNMutableContact()
            photo.givenName = "Photo"
            let original = makeTestPhoto(.red)
            photo.imageData = original
            var saved: [CNMutableContact] = []
            var progress: [Int] = []
            let service = ContactService(modelContext: context)

            try await service.convertAll(
                contacts: [empty, text, photo],
                onProgress: { done, _ in progress.append(done) },
                isCancelled: { false },
                save: { saved.append($0) }
            )

            XCTAssertEqual(saved.map(\.identifier), [text.identifier, photo.identifier])
            XCTAssertEqual(progress, [1, 2, 3])
            XCTAssertEqual(service.backupCount, 2)
            for contact in saved {
                let data = try XCTUnwrap(contact.imageData)
                XCTAssertNotNil(UIImage(data: data))
            }
            XCTAssertNotEqual(saved.last?.imageData, original)
            let backups = try context.fetch(FetchDescriptor<ContactBackup>())
            XCTAssertEqual(Set(backups.map(\.id)), Set([text.identifier, photo.identifier]))
            XCTAssertEqual(backups.first(where: { $0.id == photo.identifier })?.imageData, original)
        }
    }

    func testConvertAllSavesSuffixChangeWithoutGeneratingIconOnlyPhoto() async throws {
        try await withFixture { context, _ in
            LSDefaults.needMakeIncomingPhoto = true
            LSDefaults.needPhotoContainsOrg = false
            LSDefaults.needPhotoContainsDept = false
            LSDefaults.needPhotoContainsJob = false
            LSDefaults.needContainsOrg = true
            LSDefaults.needContainsDept = false
            LSDefaults.needContainsJob = false
            let contact = CNMutableContact()
            contact.givenName = "Suffix only"
            contact.organizationName = "Company"
            var saved: [CNMutableContact] = []
            let service = ContactService(modelContext: context)

            try await service.convertAll(
                contacts: [contact],
                onProgress: { _, _ in },
                isCancelled: { false },
                save: { saved.append($0) }
            )

            XCTAssertEqual(saved.map(\.identifier), [contact.identifier])
            XCTAssertEqual(saved.first?.nameSuffix, "Company")
            XCTAssertNil(saved.first?.imageData)
            XCTAssertEqual(service.backupCount, 1)
            let backup = try XCTUnwrap(context.fetch(FetchDescriptor<ContactBackup>()).first)
            XCTAssertEqual(backup.generatedSuffix, "Company")
            XCTAssertNil(backup.generatedImage)
        }
    }

    func testConvertAllWithPhotoGenerationDisabledStillSavesSuffix() async throws {
        try await withFixture { context, _ in
            LSDefaults.needMakeIncomingPhoto = false
            LSDefaults.needPhotoContainsOrg = false
            LSDefaults.needPhotoContainsDept = false
            LSDefaults.needPhotoContainsJob = false
            LSDefaults.needContainsOrg = true
            LSDefaults.needContainsDept = false
            LSDefaults.needContainsJob = false
            let contact = CNMutableContact()
            contact.givenName = "Suffix only"
            contact.organizationName = "Company"
            let original = makeTestPhoto(.red)
            contact.imageData = original
            var saved: [CNMutableContact] = []
            let service = ContactService(modelContext: context)

            try await service.convertAll(
                contacts: [contact],
                onProgress: { _, _ in },
                isCancelled: { false },
                save: { saved.append($0) }
            )

            XCTAssertEqual(saved.map(\.identifier), [contact.identifier])
            XCTAssertEqual(saved.first?.nameSuffix, "Company")
            XCTAssertEqual(saved.first?.imageData, original)
            XCTAssertEqual(service.backupCount, 1)
            let backup = try XCTUnwrap(context.fetch(FetchDescriptor<ContactBackup>()).first)
            XCTAssertNil(backup.generatedImage)
            XCTAssertEqual(backup.imageData, original)
        }
    }

    func testConvertAllUsesBackedUpOriginalPhotoInsteadOfGeneratedPhoto() async throws {
        try await withFixture { context, _ in
            LSDefaults.needMakeIncomingPhoto = true
            LSDefaults.needPhotoContainsOrg = false
            LSDefaults.needPhotoContainsDept = false
            LSDefaults.needPhotoContainsJob = false
            LSDefaults.needContainsOrg = false
            LSDefaults.needContainsDept = false
            LSDefaults.needContainsJob = false

            let photo = CNMutableContact()
            photo.givenName = "Original photo available"
            let generated = makeTestPhoto(.blue)
            let original = makeTestPhoto(.red)
            photo.imageData = generated
            let backup = ContactBackup(id: photo.identifier)
            backup.imageData = original
            backup.generatedImage = generated
            context.insert(backup)

            let generatedOnly = CNMutableContact()
            generatedOnly.givenName = "No original photo"
            generatedOnly.imageData = generated
            let generatedOnlyBackup = ContactBackup(id: generatedOnly.identifier)
            generatedOnlyBackup.generatedImage = generated
            context.insert(generatedOnlyBackup)
            try context.save()

            var saved: [CNMutableContact] = []
            let service = ContactService(modelContext: context)
            try await service.convertAll(
                contacts: [photo, generatedOnly],
                onProgress: { _, _ in },
                isCancelled: { false },
                save: { saved.append($0) }
            )

            XCTAssertEqual(saved.map(\.identifier), [photo.identifier])
            let rendered = try XCTUnwrap(saved.first?.imageData)
            XCTAssertNotNil(UIImage(data: rendered))
            XCTAssertNotEqual(rendered, generated)
            XCTAssertEqual(backup.imageData, original)
            XCTAssertEqual(backup.generatedImage, rendered)
            XCTAssertNil(generatedOnlyBackup.imageData)
            XCTAssertEqual(generatedOnlyBackup.generatedImage, generated)
            XCTAssertEqual(service.backupCount, 2)
        }
    }

    private func makeTestPhoto(_ color: UIColor) -> Data {
        UIGraphicsImageRenderer(size: CGSize(width: 12, height: 12)).image { renderer in
            color.setFill()
            renderer.cgContext.fill(CGRect(x: 0, y: 0, width: 12, height: 12))
        }.pngData()!
    }
}

@MainActor
private final class SelectedContactStoreStub: SelectedContactStore {
    var results: [CNContact] = []
    var requestedIDs: [String] = []
    var savedIDs: [String] = []
    var savedSuffix: String?
    var savedImageData: Data?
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
        savedImageData = contact.imageData
        try beforeSave?()
        if rejectSave {
            throw NSError(domain: "Issue91Test", code: 1)
        }
    }
}
