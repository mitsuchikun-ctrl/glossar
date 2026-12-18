import ReaderCore
import SwiftUI


/// Reading-partner role picker at the top of the sidebar (Teacher / Expert / Translator / custom): a compact
/// "Partner ▾" menu. The role applies to the next question (U10); it is global and remembered.
/// The default role is "Partner": today's behaviour (a reading partner like a teacher or an expert), with no extra
/// role text in the prompt.
///
/// It also restores this document's saved chat once the file is loaded (the picker is always in the sidebar).
struct RolePicker: View {
    let model: ReaderModel
    @State private var settings = SettingsStore.shared
    @State private var editing: PartnerRole?

    var body: some View {
        Menu {
            Picker(L10n.tr("Role"), selection: $settings.roleID) {
                ForEach(PartnerRole.builtIns) { role in
                    Text(Self.displayName(role)).tag(role.id)
                }
                if !settings.customRoles.isEmpty {
                    Divider()
                    ForEach(settings.customRoles) { role in
                        Text(role.name).tag(role.id)
                    }
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
            Divider()
            Button(L10n.tr("New Role\u{2026}")) { editing = PartnerRole(name: "", instruction: "") }
            let current = settings.role
            if !current.isBuiltIn {
                Button(L10n.tr("Edit \u{201C}%@\u{201D}\u{2026}", current.name)) { editing = current }
                Button(L10n.tr("Delete \u{201C}%@\u{201D}", current.name)) { settings.deleteCustomRole(id: current.id) }
            }
            Divider()
            // ⌘K does the same; "Chat cleared · Undo" follows in the composer.
            Button(L10n.tr("Clear Chat")) { model.session.clear() }
                .disabled(model.session.messages.isEmpty)
        } label: {
            // D19: the default Partner is a quiet icon (two people: someone reading with you, not an account);
            // any other role shows its name.
            if settings.role.id == PartnerRole.partner.id {
                Image(systemName: "person.2")
            } else {
                Text(Self.displayName(settings.role))
                    .font(.callout)
                    .lineLimit(1)
            }
        }
        .menuStyle(.button)
        .buttonStyle(.borderless)
        .menuIndicator(.visible)
        .fixedSize()
        .foregroundStyle(.secondary)
        .help(L10n.tr("Role: %@", Self.displayName(settings.role)))
        .accessibilityLabel(L10n.tr("Role: %@", Self.displayName(settings.role)))
        .helperAnchor(.roleMenu)
        .sheet(item: $editing) { role in
            RoleEditor(role: role) { settings.saveCustomRole($0) }
        }
        .task(id: model.loadState == .ready) {
            guard model.loadState == .ready, let key = await model.documentKey() else { return }
            await model.session.restoreSavedChat(documentKey: key)
        }
    }

    static func displayName(_ role: PartnerRole) -> String {
        switch role.id {
        case PartnerRole.partner.id: L10n.tr("Partner")
        case PartnerRole.teacher.id: L10n.tr("Teacher")
        case PartnerRole.expert.id: L10n.tr("Expert")
        case PartnerRole.translator.id: L10n.tr("Translator")
        default: role.name
        }
    }
}

/// The small sheet for a custom role: a name and one instruction line.
private struct RoleEditor: View {
    let role: PartnerRole
    let onSave: (PartnerRole) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var instruction: String

    init(role: PartnerRole, onSave: @escaping (PartnerRole) -> Void) {
        self.role = role
        self.onSave = onSave
        _name = State(initialValue: role.name)
        _instruction = State(initialValue: role.instruction)
    }

    private var isNew: Bool { role.name.isEmpty }
    private var canSave: Bool { !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(isNew ? L10n.tr("New Role") : L10n.tr("Edit Role")).font(.headline)
            Form {
                TextField(L10n.tr("Name"), text: $name, prompt: Text(L10n.tr("Study coach")))
                TextField(L10n.tr("Instruction"), text: $instruction,
                          prompt: Text(L10n.tr("Explains in simple words and asks me one question to check.")), axis: .vertical)
                    .lineLimit(2...4)
            }
            .formStyle(.columns)
            HStack {
                Spacer()
                Button(L10n.tr("Cancel"), role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(L10n.tr("Save")) {
                    var updated = role
                    updated.name = name
                    updated.instruction = instruction
                    onSave(updated)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!canSave)
            }
        }
        .padding(20)
        .frame(width: 380)
    }
}
