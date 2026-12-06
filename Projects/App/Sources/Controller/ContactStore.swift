import Contacts
import FirebaseCrashlytics

struct LimitedContactChoice: Identifiable, Sendable {
    let id: String
    let name: String
}

protocol SelectedContactStore {
    func requestAccessForSelectedContact() async throws
    func fetch(identifiers: [String], keys: [CNKeyDescriptor]) async throws -> [CNContact]
    func save(_ contact: CNMutableContact) async throws
}

// Async/await wrapper replacing RxContactController
actor ContactStore: SelectedContactStore {
    static let shared = ContactStore()
    private let store = CNContactStore()

    static let keysForConversionWithoutNote: [CNKeyDescriptor] = [
        CNContactFormatter.descriptorForRequiredKeys(for: .fullName),
        CNContactNameSuffixKey as CNKeyDescriptor,
        CNContactDepartmentNameKey as CNKeyDescriptor,
        CNContactJobTitleKey as CNKeyDescriptor,
        CNContactPhoneNumbersKey as CNKeyDescriptor,
        CNContactImageDataKey as CNKeyDescriptor,
        CNContactNicknameKey as CNKeyDescriptor,
        CNContactOrganizationNameKey as CNKeyDescriptor,
    ]

    static let keysForConvert = keysForConversionWithoutNote + [CNContactNoteKey as CNKeyDescriptor]

    static let keysForClear: [CNKeyDescriptor] = [
        CNContactFormatter.descriptorForRequiredKeys(for: .fullName),
        CNContactImageDataKey as CNKeyDescriptor,
    ]

    func requestAccess() async throws {
        let granted = try await store.requestAccess(for: .contacts)
        guard granted else {
            throw ContactError.permissionDenied
        }
    }

    func requestAccessForSelectedContact() async throws {
        if CNContactStore.authorizationStatus(for: .contacts) == .notDetermined {
            do {
                _ = try await store.requestAccess(for: .contacts)
            } catch {
                // A declined prompt may throw; use the resulting status if the user made a choice.
                guard CNContactStore.authorizationStatus(for: .contacts) != .notDetermined else {
                    throw error
                }
            }
        }

        switch CNContactStore.authorizationStatus(for: .contacts) {
        case .authorized, .limited:
            return
        case .restricted:
            throw ContactError.accessRestricted
        case .denied, .notDetermined:
            throw ContactError.permissionDenied
        @unknown default:
            throw ContactError.permissionDenied
        }
    }

    func limitedContactChoices() throws -> [LimitedContactChoice] {
        try requireLimitedAccess()
        let keys: [CNKeyDescriptor] = [
            CNContactIdentifierKey as CNKeyDescriptor,
            CNContactGivenNameKey as CNKeyDescriptor,
            CNContactMiddleNameKey as CNKeyDescriptor,
            CNContactFamilyNameKey as CNKeyDescriptor,
            CNContactOrganizationNameKey as CNKeyDescriptor,
        ]
        let request = CNContactFetchRequest(keysToFetch: keys)
        request.sortOrder = .userDefault
        // Contacts enforces the allow-list across all accounts. Use unified store IDs,
        // matching the lookup used for the subsequent single-contact conversion.
        request.unifyResults = true
        var choices: [LimitedContactChoice] = []
        try store.enumerateContacts(with: request) { contact, stop in
            guard !Task.isCancelled else {
                stop.pointee = true
                return
            }
            var parts = PersonNameComponents()
            parts.givenName = contact.givenName
            parts.middleName = contact.middleName
            parts.familyName = contact.familyName
            let personName = PersonNameComponentsFormatter.localizedString(from: parts, style: .default)
            let name = personName.isEmpty ? contact.organizationName : personName
            choices.append(LimitedContactChoice(id: contact.identifier, name: name))
        }
        try Task.checkCancellation()
        try requireLimitedAccess()
        return choices
    }

    private func requireLimitedAccess() throws {
        switch CNContactStore.authorizationStatus(for: .contacts) {
        case .limited:
            return
        case .restricted:
            throw ContactError.accessRestricted
        case .denied:
            throw ContactError.permissionDenied
        default:
            throw ContactError.limitedAccessChanged
        }
    }

    func fetchAll(keys: [CNKeyDescriptor]) async throws -> [CNContact] {
        let id = store.defaultContainerIdentifier()
        let predicate = CNContact.predicateForContactsInContainer(withIdentifier: id)
        return try store.unifiedContacts(matching: predicate, keysToFetch: keys)
    }

    func fetchCount() async throws -> Int {
        let id = store.defaultContainerIdentifier()
        let predicate = CNContact.predicateForContactsInContainer(withIdentifier: id)
        return try store.unifiedContacts(
            matching: predicate,
            keysToFetch: [CNContactIdentifierKey as CNKeyDescriptor]
        ).count
    }

    func fetch(identifiers: [String], keys: [CNKeyDescriptor]) async throws -> [CNContact] {
        let predicate = CNContact.predicateForContacts(withIdentifiers: identifiers)
        return try store.unifiedContacts(matching: predicate, keysToFetch: keys)
    }

    func save(_ contact: CNMutableContact) async throws {
        let req = CNSaveRequest()
        req.update(contact)
        do {
            try store.execute(req)
        } catch {
            Crashlytics.crashlytics().record(error: error)
            throw error
        }
    }
}

enum ContactError: LocalizedError {
    case permissionDenied
    case accessRestricted
    case limitedAccessChanged
    case selectedContactUnavailable
    case selectedContactReadFailed
    case selectedContactWriteFailed
    case selectedContactNotesUnavailable
    case conversionBackupReadFailed
    case conversionBackupSaveFailed

    var errorDescription: String? {
        switch self {
        case .permissionDenied:
            return NSLocalizedString("MSG_PLEASE_ALLOW_APP_CONTACTS", comment: "")
        case .accessRestricted:
            return NSLocalizedString("ERR_CONTACTS_ACCESS_RESTRICTED", comment: "")
        case .limitedAccessChanged:
            return NSLocalizedString("ERR_LIMITED_CONTACTS_ACCESS_CHANGED", comment: "")
        case .selectedContactUnavailable:
            return NSLocalizedString("ERR_SELECTED_CONTACT_UNAVAILABLE", comment: "")
        case .selectedContactReadFailed:
            return NSLocalizedString("ERR_SELECTED_CONTACT_READ_FAILED", comment: "")
        case .selectedContactWriteFailed:
            return NSLocalizedString("ERR_SELECTED_CONTACT_WRITE_FAILED", comment: "")
        case .selectedContactNotesUnavailable:
            return NSLocalizedString("ERR_SELECTED_CONTACT_NOTES_UNAVAILABLE", comment: "")
        case .conversionBackupReadFailed:
            return NSLocalizedString("ERR_CONVERSION_BACKUP_READ_FAILED", comment: "")
        case .conversionBackupSaveFailed:
            return NSLocalizedString("ERR_CONVERSION_BACKUP_SAVE_FAILED", comment: "")
        }
    }
}
