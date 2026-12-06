import UIKit
import Contacts
import SwiftData

@MainActor
final class ContactService: ObservableObject {
    private let modelContext: ModelContext
    private let selectedContactStore: any SelectedContactStore

    init(modelContext: ModelContext, selectedContactStore: any SelectedContactStore = ContactStore.shared) {
        self.modelContext = modelContext
        self.selectedContactStore = selectedContactStore
    }

    // MARK: - Convert All

    func convertAll(
        onProgress: (Int, Int) -> Void,
        isCancelled: () -> Bool
    ) async throws {
        try await ContactStore.shared.requestAccess()
        let contacts = try await ContactStore.shared.fetchAll(keys: ContactStore.keysForConvert)
        try await convertAll(contacts: contacts, onProgress: onProgress, isCancelled: isCancelled) {
            try await ContactStore.shared.save($0)
        }
    }

    func convertAll(
        contacts: [CNContact],
        onProgress: (Int, Int) -> Void,
        isCancelled: () -> Bool,
        save: (CNMutableContact) async throws -> Void
    ) async throws {
        let total = contacts.count

        for (i, contact) in contacts.enumerated() {
            guard !isCancelled() else { return }
            if let target = contact.mutableCopy() as? CNMutableContact {
                try await convertContact(
                    contact,
                    target: target,
                    includeNotes: LSDefaults.needMakeChoseong,
                    save: save
                )
            }
            onProgress(i + 1, total)
            // Give the main run loop a turn between contacts so touches,
            // CADisplayLink, and an interstitial's countdown timer (this
            // conversion can now run *under* a fire-and-forget FullAd) stay
            // responsive instead of being starved by back-to-back rendering.
            await Task.yield()
        }
    }

    // MARK: - Convert One

    func convertOne(_ identifier: String) async throws {
        do {
            try await selectedContactStore.requestAccessForSelectedContact()
        } catch let error as ContactError {
            throw error
        } catch {
            throw ContactError.selectedContactReadFailed
        }

        // Recheck store access for the selected identifier before preparing the update.
        let includeNotes = LSDefaults.needMakeChoseong
        let keys = includeNotes ? ContactStore.keysForConvert : ContactStore.keysForConversionWithoutNote
        let results: [CNContact]
        do {
            results = try await selectedContactStore.fetch(identifiers: [identifier], keys: keys)
        } catch let error as CNError {
            switch error.code {
            case .authorizationDenied, .recordDoesNotExist:
                throw ContactError.selectedContactUnavailable
            case .unauthorizedKeys where includeNotes:
                throw ContactError.selectedContactNotesUnavailable
            default:
                throw ContactError.selectedContactReadFailed
            }
        } catch {
            throw ContactError.selectedContactReadFailed
        }

        // Unification can return a different identifier; never update a different record.
        guard let contact = results.first(where: { $0.identifier == identifier }) else {
            throw ContactError.selectedContactUnavailable
        }
        if includeNotes && !contact.isKeyAvailable(CNContactNoteKey) {
            throw ContactError.selectedContactNotesUnavailable
        }
        guard contact.areKeysAvailable(keys),
              let target = contact.mutableCopy() as? CNMutableContact,
              target.identifier == identifier else {
            throw ContactError.selectedContactReadFailed
        }

        try await convertContact(contact, target: target, includeNotes: includeNotes) {
            do {
                try await selectedContactStore.save($0)
            } catch let error as CNError where error.code == .unauthorizedKeys && includeNotes {
                throw ContactError.selectedContactNotesUnavailable
            } catch {
                throw ContactError.selectedContactWriteFailed
            }
        }
    }

    // MARK: - Restore All

    func restoreAll(
        onProgress: (Int, Int) -> Void,
        isCancelled: () -> Bool
    ) async throws {
        try await ContactStore.shared.requestAccess()
        let backups = fetchAllBackups()
        let identifiers = backups.map { $0.id }
        let contacts = try await ContactStore.shared.fetch(
            identifiers: identifiers,
            keys: ContactStore.keysForConvert
        )
        let foundIDs = Set(contacts.map { $0.identifier })
        let total = contacts.count

        for (i, contact) in contacts.enumerated() {
            guard !isCancelled() else { return }
            guard let target = contact.mutableCopy() as? CNMutableContact else { continue }
            let backup = backups.first { $0.id == contact.identifier }

            ContactConverter.restoreIndex(target, backup: backup)

            // Only restore original if user hasn't manually changed the photo since conversion
            if GeneratedImageDetector.isGeneratedImage(
                currentImageData: contact.imageData,
                generatedImageData: backup?.generatedImage
            ) {
                target.imageData = backup?.imageData
            }

            try await ContactStore.shared.save(target)

            if let backup {
                modelContext.delete(backup)
            }

            onProgress(i + 1, total)
        }

        // Delete orphaned backups whose contacts no longer exist in the store
        for backup in backups where !foundIDs.contains(backup.id) {
            modelContext.delete(backup)
        }

        try modelContext.save()
    }

    // MARK: - Clear All Photos

    func clearAllPhotos(
        onProgress: (Int, Int) -> Void,
        isCancelled: () -> Bool
    ) async throws {
        try await ContactStore.shared.requestAccess()
        let contacts = try await ContactStore.shared.fetchAll(keys: ContactStore.keysForClear)
        let total = contacts.count

        for (i, contact) in contacts.enumerated() {
            guard !isCancelled() else { return }
            guard let target = contact.mutableCopy() as? CNMutableContact else { continue }
            target.imageData = nil
            try await ContactStore.shared.save(target)
            onProgress(i + 1, total)
        }
    }

    // MARK: - Private

    private func convertContact(
        _ contact: CNContact,
        target: CNMutableContact,
        includeNotes: Bool,
        save: (CNMutableContact) async throws -> Void
    ) async throws {
        let existingBackup: ContactBackup?
        do {
            existingBackup = try fetchBackup(for: contact.identifier)
        } catch {
            throw ContactError.conversionBackupReadFailed
        }

        let originalImageData: Data?
        if let existingBackup, GeneratedImageDetector.isGeneratedImage(
            currentImageData: contact.imageData,
            generatedImageData: existingBackup.generatedImage
        ) {
            originalImageData = existingBackup.imageData
        } else {
            // An unconverted or manually changed photo is the new original.
            originalImageData = contact.imageData
        }

        let generatePhoto = LSDefaults.needMakeIncomingPhoto
        let originalImage = generatePhoto ? originalImageData.flatMap { UIImage(data: $0) } : nil
        let skipPhoto = generatePhoto
            && !ContactImageRenderer.hasUsableMaterial(contact: contact, originalImage: originalImage)

        // Keep backup changes out of SwiftData (including autosave) until Contacts accepts the update.
        let backup = ContactBackup(id: contact.identifier)
        if let existingBackup {
            copyConversionFields(from: existingBackup, to: backup)
        }
        backup.imageData = originalImageData

        let shouldGenerateNotes = includeNotes && (
            !skipPhoto || (contact.isKeyAvailable(CNContactNoteKey) && target.isKeyAvailable(CNContactNoteKey))
        )
        ContactConverter.generateIndex(target, backup: backup, includeNotes: shouldGenerateNotes)

        // Suffix, nickname, and search indexing are independent of photo generation.
        if skipPhoto,
           target.nameSuffix == contact.nameSuffix,
           target.nickname == contact.nickname,
           !shouldGenerateNotes || target.note == contact.note {
            return
        }

        // Image generation via SwiftUI contact template
        if generatePhoto, !skipPhoto {
            if let rendered = ContactImageRenderer.render(contact: target, originalImage: originalImage) {
                // PNG encoding is pure CPU and needs no main-actor state, so
                // push it off the main actor. `render` itself stays on main
                // (it drives a UIKit renderer). `UIImage.pngData()` is
                // thread-safe and the image is never mutated after render.
                let data = await Task.detached(priority: .userInitiated) {
                    rendered.pngData()
                }.value
                target.imageData = data
                backup.generatedImage = data
            }
        } else if !generatePhoto {
            target.imageData = backup.imageData
        }

        try await save(target)
        if let existingBackup {
            copyConversionFields(from: backup, to: existingBackup)
        } else {
            modelContext.insert(backup)
        }
        do {
            try modelContext.save()
        } catch {
            throw ContactError.conversionBackupSaveFailed
        }
    }

    private func copyConversionFields(from source: ContactBackup, to destination: ContactBackup) {
        destination.imageData = source.imageData
        destination.generatedImage = source.generatedImage
        destination.nickname = source.nickname
        destination.generatedNickname = source.generatedNickname
        destination.suffix = source.suffix
        destination.generatedSuffix = source.generatedSuffix
    }

    private func fetchBackup(for id: String) throws -> ContactBackup? {
        let descriptor = FetchDescriptor<ContactBackup>(
            predicate: #Predicate { $0.id == id }
        )
        return try modelContext.fetch(descriptor).first
    }

    private func fetchAllBackups() -> [ContactBackup] {
        let descriptor = FetchDescriptor<ContactBackup>()
        return (try? modelContext.fetch(descriptor)) ?? []
    }

    var backupCount: Int {
        let descriptor = FetchDescriptor<ContactBackup>()
        return (try? modelContext.fetchCount(descriptor)) ?? 0
    }
}

