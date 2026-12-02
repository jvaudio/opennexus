import NexusAI
import NexusCore
import NexusScene
import SwiftUI

/// Settings › AI › Providers (OPN-168): each provider with its switch (off until turned on),
/// its key (saved to the Keychain, never shown back), its model and Test Connection. The
/// rows are ordinary controls, reached with Tab like the rest of Settings.
struct ProvidersCard: View {
    var settings: ProviderSettings
    var prefs: Preferences

    var body: some View {
        let _ = prefs.revision
        VStack(alignment: .leading, spacing: 0) {
            Text(Loc.t("Each provider is off until you turn it on. Keys are kept in the Keychain."))
                .font(.chrome(13)).foregroundStyle(.chromeSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 12)
            if !(prefs.bool("network.enabled") && prefs.bool("network.ai")) {
                Text(
                    Loc.t("Cloud providers also need Network and AI providers turned on in Settings › Privacy & Data.")
                )
                .font(.chrome(12.5)).foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 4)
            }
            ForEach(settings.configs) { c in
                ProviderRow(settings: settings, id: c.id)
                if c.id != settings.configs.last?.id { Divider() }
            }
        }
        .padding(.horizontal, 18)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color.controlBackground))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(.separator.opacity(0.6)))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Loc.t("Providers"))
    }
}

struct ProviderRow: View {
    var settings: ProviderSettings
    let id: ProviderID
    /// The key being typed or pasted: cleared once saved, never filled from the Keychain.
    @State private var key = ""
    @Environment(\.undoManager) private var undoManager

    var body: some View {
        if let c = settings.config(id) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: c.name).font(.chrome(14.5, weight: .semibold))
                        Text(verbatim: c.baseURL).font(.chrome(12, design: .monospaced))
                            .foregroundStyle(.chromeSecondary)
                    }
                    Spacer()
                    Toggle(
                        "",
                        isOn: Binding(
                            get: { settings.config(id)?.enabled ?? false }, set: { settings.setEnabled($0, for: id) })
                    )
                    .toggleStyle(.switch)
                    .tint(.green)
                    .labelsHidden()
                    .accessibilityLabel(Loc.f("Use %@", c.name))
                }
                if c.preset.needsKey { keyRow(c) }
                if settings.keyFailed.contains(id) {
                    Text(Loc.t("The Keychain didn’t save the key, so nothing changed. Try again."))
                        .font(.chrome(12.5))
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                }
                modelRow(c)
                if let m = settings.modelMessage(id) {
                    Text(m)
                        .font(.chrome(12.5))
                        .foregroundStyle(settings.modelRefused[id] == nil ? Color.orange : Color.red)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("settings.provider.\(id.rawValue).model")
                }
                if let m = settings.message(id) {
                    Text(m)
                        .font(.chrome(12.5))
                        .foregroundStyle(settings.outcomes[id]?.succeeded == true ? Color.statusGreen : .red)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("settings.provider.\(id.rawValue).result")
                }
            }
            .padding(.vertical, 12)
            .accessibilityElement(children: .contain)
            .accessibilityLabel(c.name)
            .accessibilityIdentifier("settings.provider.\(id.rawValue)")
        }
    }

    func keyRow(_ c: ProviderConfig) -> some View {
        let saved = settings.hasKey(id)
        return HStack(spacing: 8) {
            SecureField(
                "", text: $key, prompt: Text(saved ? Loc.t("Saved in the Keychain") : Loc.t("Paste an API key"))
            )
            .textFieldStyle(.roundedBorder)
            .frame(width: 260)
            .onSubmit(saveKey)
            .accessibilityLabel(Loc.f("API key for %@", c.name))
            Button(saved ? Loc.t("Replace Key") : Loc.t("Save Key")) { saveKey() }
                .disabled(key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            if saved {
                Button(Loc.t("Remove Key"), role: .destructive) { settings.removeKey(for: id) }
            }
        }
    }

    func saveKey() {
        if settings.saveKey(key, for: id) { key = "" }
    }

    /// Keeps the model, or refuses it; a refused key is also taken out of the window's
    /// undo, so ⌘Z can't bring it back into the field.
    func setModel(_ model: String) {
        let resets = settings.modelFieldResets[id, default: 0]
        if !settings.setModel(model, for: id), settings.modelFieldResets[id, default: 0] != resets {
            undoManager?.removeAllActions()
        }
    }

    func modelRow(_ c: ProviderConfig) -> some View {
        let listed = settings.models[id] ?? []
        let busy = settings.testing.contains(id)
        return HStack(spacing: 8) {
            TextField(
                "",
                text: Binding(get: { settings.config(id)?.model ?? "" }, set: setModel),
                prompt: Text(Loc.t("Model"))
            )
            // A refused key rebuilds the field from the stored model (OPN-329).
            .id(settings.modelFieldResets[id, default: 0])
            .textFieldStyle(.roundedBorder)
            .font(.chrome(13, design: .monospaced))
            .frame(width: 220)
            .accessibilityLabel(Loc.f("Model for %@", c.name))
            if !listed.isEmpty {
                Menu(Loc.t("Choose Model")) {
                    ForEach(listed, id: \.self) { m in
                        Button(m) { setModel(m) }
                    }
                }
                .fixedSize()
                .accessibilityLabel(Loc.f("Choose a model for %@", c.name))
            }
            Spacer()
            if busy { ProgressView().controlSize(.small) }
            Button(Loc.t("Test Connection")) { Task { await settings.test(id) } }
                .disabled(busy)
                .accessibilityLabel(Loc.f("Test the connection to %@", c.name))
        }
    }
}
