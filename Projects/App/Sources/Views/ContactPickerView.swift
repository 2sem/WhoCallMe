import SwiftUI
import ContactsUI

struct ContactPickerView: UIViewControllerRepresentable {
    let onSelect: (CNContact?) -> Void

    func makeUIViewController(context: Context) -> CNContactPickerViewController {
        let picker = CNContactPickerViewController()
        picker.displayedPropertyKeys = [
            CNContactGivenNameKey,
            CNContactNameSuffixKey,
            CNContactNicknameKey,
            CNContactImageDataKey,
            CNContactOrganizationNameKey,
            CNContactDepartmentNameKey,
            CNContactJobTitleKey,
            CNContactEmailAddressesKey,
            CNContactPhoneNumbersKey,
            CNContactNoteKey
        ]
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: CNContactPickerViewController, context: Context) {}

    func makeCoordinator() -> Coordinator {
        Coordinator(onSelect: onSelect)
    }

    final class Coordinator: NSObject, CNContactPickerDelegate {
        let onSelect: (CNContact?) -> Void

        init(onSelect: @escaping (CNContact?) -> Void) {
            self.onSelect = onSelect
        }

        func contactPicker(_ picker: CNContactPickerViewController, didSelect contact: CNContact) {
            onSelect(contact)
        }

        func contactPickerDidCancel(_ picker: CNContactPickerViewController) {
            onSelect(nil)
        }
    }
}

struct LimitedContactPickerView: View {
    private enum LoadState {
        case loading
        case loaded([LimitedContactChoice])
        case failed(String)
    }

    let onSelect: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    @State private var state: LoadState = .loading
    @State private var refreshID = 0
    @State private var isShowingAccessPicker = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Button {
                        guard CNContactStore.authorizationStatus(for: .contacts) == .limited else {
                            refresh()
                            return
                        }
                        isShowingAccessPicker = true
                    } label: {
                        Label("LIMITED_CONTACTS_MANAGE_ACCESS", systemImage: "person.crop.circle.badge.plus")
                    }
                    Button {
                        if let url = URL(string: UIApplication.openSettingsURLString) {
                            openURL(url)
                        }
                    } label: {
                        Label("CONTACTS_OPEN_IOS_SETTINGS", systemImage: "gear")
                    }
                } footer: {
                    Text("LIMITED_CONTACTS_INSTRUCTIONS")
                }
                Section("LIMITED_CONTACTS_LIST_TITLE") {
                    switch state {
                    case .loading:
                        ProgressView("LIMITED_CONTACTS_LOADING")
                    case .loaded(let contacts):
                        if contacts.isEmpty {
                            Text("LIMITED_CONTACTS_EMPTY")
                                .foregroundStyle(.secondary)
                        }
                        ForEach(contacts) { contact in
                            Button {
                                onSelect(contact.id)
                            } label: {
                                Group {
                                    if contact.name.isEmpty {
                                        Text("LIMITED_CONTACTS_UNNAMED")
                                    } else {
                                        Text(verbatim: contact.name)
                                    }
                                }
                                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                            }
                            .accessibilityHint(Text("LIMITED_CONTACTS_SELECT_HINT"))
                        }
                    case .failed(let message):
                        Text(verbatim: message)
                        Button("LIMITED_CONTACTS_RETRY", action: refresh)
                    }
                }
            }
            .navigationTitle("MAIN_CONVERT_ONE")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("CONTACTS_PICKER_CANCEL", role: .cancel) { dismiss() }
                }
            }
        }
        .contactAccessPicker(isPresented: $isShowingAccessPicker) { _ in
            // A grant updates the list only. It is not a conversion selection.
            refresh()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active && !isShowingAccessPicker {
                refresh()
            }
        }
        .task(id: refreshID) {
            do {
                let contacts = try await ContactStore.shared.limitedContactChoices()
                guard !Task.isCancelled else { return }
                state = .loaded(contacts)
            } catch {
                guard !Task.isCancelled else { return }
                let message = (error as? ContactError)?.localizedDescription
                    ?? NSLocalizedString("ERR_LIMITED_CONTACTS_LOAD", comment: "")
                state = .failed(message)
            }
        }
    }

    private func refresh() {
        state = .loading
        refreshID += 1
    }
}
