import FlySightCore
import SwiftUI

@MainActor
final class ConfigurationViewModel: ObservableObject {
    @Published var document: ConfigurationDocument?
    @Published var values: [String: String] = [:]
    @Published var speech: [[String: String]] = []
    @Published var alarms: [[String: String]] = []
    @Published var windows: [[String: String]] = []
    @Published var rawText = ""
    @Published var rawMode = false
    @Published var isBusy = false
    @Published var errorMessage: String?
    @Published var successMessage: String?
    @AppStorage("configurationUnits") var units = ConfigurationUnits.metric.rawValue

    private var originalData = Data()
    private var originalRevision = ""
    private var deviceID: UUID?
    private let maximumSize = 256 * 1024

    func load(using manager: FlySightCore.BluetoothManager) async {
        isBusy = true; errorMessage = nil; successMessage = nil
        defer { isBusy = false }
        do {
            let data = try await manager.downloadFile(at: "/CONFIG.TXT", knownSize: 0)
            guard data.count <= maximumSize else { throw ConfigUIError.tooLarge }
            let parsed = try ConfigurationDocument(data: data)
            originalData = data
            originalRevision = parsed.revision
            deviceID = manager.connectedPeripheralInfo?.id
            document = parsed
            rawText = parsed.text
            values = Dictionary(uniqueKeysWithValues: ConfigurationSchema.fields.compactMap { field in
                parsed.firstValue(for: field.key).map { (field.key, $0) }
            })
            speech = parsed.repeatedGroups(keys: ConfigurationSchema.speechKeys, anchor: "Sp_Mode")
            alarms = parsed.repeatedGroups(keys: ConfigurationSchema.alarmKeys, anchor: "Alarm_Elev")
            windows = parsed.repeatedGroups(keys: ConfigurationSchema.silenceWindowKeys, anchor: "Win_Top")
        } catch { errorMessage = error.localizedDescription }
    }

    func save(using manager: FlySightCore.BluetoothManager) async {
        guard let document else { return }
        isBusy = true; errorMessage = nil; successMessage = nil
        defer { isBusy = false }
        do {
            guard manager.connectedPeripheralInfo?.id == deviceID else { throw ConfigUIError.deviceChanged }
            let current = try await manager.downloadFile(at: "/CONFIG.TXT", knownSize: 0)
            let currentDocument = try ConfigurationDocument(data: current)
            guard currentDocument.revision == originalRevision else { throw ConfigUIError.staleRevision }

            var updated: ConfigurationDocument
            if rawMode {
                updated = try ConfigurationDocument(data: Data(rawText.utf8))
            } else {
                let errors = ConfigurationSchema.validate(values)
                guard errors.isEmpty else { throw ConfigUIError.validation(errors.values.sorted().joined(separator: "\n")) }
                updated = document
                for (key, value) in values { try updated.setFirstValue(value, for: key) }
                try updated.setRepeatedGroups(speech, keys: ConfigurationSchema.speechKeys)
                try updated.setRepeatedGroups(alarms, keys: ConfigurationSchema.alarmKeys)
                try updated.setRepeatedGroups(windows, keys: ConfigurationSchema.silenceWindowKeys)
            }
            guard updated.data.count <= maximumSize else { throw ConfigUIError.tooLarge }
            let backupURL = try writeBackup(originalData, deviceID: deviceID)
            do {
                try await manager.replaceFile(at: "/CONFIG.TXT", with: updated.data)
            } catch {
                try? await manager.replaceFile(at: "/CONFIG.TXT", with: originalData)
                throw error
            }
            originalData = updated.data
            originalRevision = updated.revision
            self.document = updated
            rawText = updated.text
            successMessage = "Configuration saved and verified. Backup: \(backupURL.lastPathComponent)"
        } catch { errorMessage = error.localizedDescription }
    }

    private func writeBackup(_ data: Data, deviceID: UUID?) throws -> URL {
        let root = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Configuration Backups", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let formatter = DateFormatter(); formatter.dateFormat = "yyyyMMdd-HHmmss"
        let name = "\(formatter.string(from: Date()))-\(deviceID?.uuidString ?? "unknown")-CONFIG.TXT"
        let url = root.appendingPathComponent(name)
        try data.write(to: url, options: .atomic)
        return url
    }
}

private enum ConfigUIError: LocalizedError {
    case tooLarge, deviceChanged, staleRevision, validation(String)
    var errorDescription: String? {
        switch self {
        case .tooLarge: return "CONFIG.TXT exceeds the 256 KiB safety limit."
        case .deviceChanged: return "The connected FlySight changed. Reload before saving."
        case .staleRevision: return "CONFIG.TXT changed on the device. Reload before saving."
        case .validation(let message): return message
        }
    }
}

struct ConfigurationView: View {
    @ObservedObject var bluetoothManager: FlySightCore.BluetoothManager
    @StateObject private var model = ConfigurationViewModel()
    @State private var showSaveConfirmation = false

    var body: some View {
        NavigationStack {
            Group {
                if model.document == nil && model.isBusy { ProgressView("Reading CONFIG.TXT…") }
                else if model.rawMode { rawEditor }
                else if model.document != nil { configurationHome }
                else {
                    ContentUnavailableView("Configuration unavailable", systemImage: "doc.text.magnifyingglass", description: Text("Connect to a FlySight and try loading CONFIG.TXT again."))
                }
            }
            .navigationTitle("Configuration")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { Task { await model.load(using: bluetoothManager) } } label: { Image(systemName: "arrow.clockwise") }
                        .disabled(model.isBusy)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button(model.rawMode ? "Use friendly editor" : "Edit raw file", systemImage: model.rawMode ? "list.bullet.rectangle" : "chevron.left.forwardslash.chevron.right") { model.rawMode.toggle() }
                    } label: { Image(systemName: "ellipsis.circle") }
                    .disabled(model.document == nil)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { showSaveConfirmation = true }.disabled(model.document == nil || model.isBusy)
                }
            }
            .task { if model.document == nil { await model.load(using: bluetoothManager) } }
            .confirmationDialog("Replace CONFIG.TXT over Bluetooth?", isPresented: $showSaveConfirmation, titleVisibility: .visible) {
                Button("Save, verify, and keep backup") { Task { await model.save(using: bluetoothManager) } }
                Button("Cancel", role: .cancel) {}
            } message: { Text("An interrupted overwrite can truncate the remote file. The app will keep a backup, verify the readback, and attempt one restore on failure.") }
            .alert("Configuration error", isPresented: Binding(get: { model.errorMessage != nil }, set: { if !$0 { model.errorMessage = nil } })) {
                Button("OK") { model.errorMessage = nil }
            } message: { Text(model.errorMessage ?? "") }
            .alert("Saved", isPresented: Binding(get: { model.successMessage != nil }, set: { if !$0 { model.successMessage = nil } })) {
                Button("OK") { model.successMessage = nil }
            } message: { Text(model.successMessage ?? "") }
            .overlay { if model.isBusy && model.document != nil { ProgressView().padding().background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12)) } }
        }
    }

    private var configurationHome: some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 8) {
                    Label("Friendly configuration", systemImage: "slider.horizontal.3")
                        .font(.headline)
                    Text("Choose a category to change its settings. Explanations come directly from the CONFIG.TXT on your FlySight.")
                        .font(.subheadline).foregroundStyle(.secondary)
                }.padding(.vertical, 6)
            }

            Section("Display") {
                Picker("Units shown in this app", selection: $model.units) {
                    Text("Metric").tag(ConfigurationUnits.metric.rawValue)
                    Text("Imperial").tag(ConfigurationUnits.imperial.rawValue)
                }
            }

            Section("Settings") {
                ForEach(groupedSections, id: \.0) { section, fields in
                    NavigationLink {
                        ConfigurationSectionView(title: section, fields: fields, model: model)
                    } label: {
                        ConfigurationCategoryLabel(title: section, subtitle: "\(fields.count) setting\(fields.count == 1 ? "" : "s")", icon: icon(for: section))
                    }
                }
            }

            Section("Lists") {
                NavigationLink { RepeatedEntriesView(title: "Speech", singular: "speech announcement", icon: "waveform", keys: ConfigurationSchema.speechKeys, groups: $model.speech, document: model.document) } label: {
                    ConfigurationCategoryLabel(title: "Speech announcements", subtitle: countLabel(model.speech.count, singular: "entry"), icon: "waveform")
                }
                NavigationLink { RepeatedEntriesView(title: "Alarms", singular: "alarm", icon: "bell", keys: ConfigurationSchema.alarmKeys, groups: $model.alarms, document: model.document) } label: {
                    ConfigurationCategoryLabel(title: "Alarms", subtitle: countLabel(model.alarms.count, singular: "alarm"), icon: "bell")
                }
                NavigationLink { RepeatedEntriesView(title: "Silence windows", singular: "silence window", icon: "speaker.slash", keys: ConfigurationSchema.silenceWindowKeys, groups: $model.windows, document: model.document) } label: {
                    ConfigurationCategoryLabel(title: "Silence windows", subtitle: countLabel(model.windows.count, singular: "window"), icon: "speaker.slash")
                }
            }
        }
    }

    private var groupedSections: [(String, [ConfigurationField])] {
        var order: [String] = []; var result: [String: [ConfigurationField]] = [:]
        for field in ConfigurationSchema.fields where model.values[field.key] != nil {
            if result[field.section] == nil { order.append(field.section) }
            result[field.section, default: []].append(field)
        }
        return order.map { ($0, result[$0] ?? []) }
    }

    private func countLabel(_ count: Int, singular: String) -> String {
        "\(count) \(singular)\(count == 1 ? "" : "s")"
    }

    private func icon(for section: String) -> String {
        switch section {
        case "General": "gearshape"
        case "Tone", "Tone Rate": "speaker.wave.2"
        case "Speech": "waveform"
        case "Thresholds": "speedometer"
        case "Initialization": "power"
        case "Alarms", "Altitude": "bell"
        case "Sensors": "sensor"
        case "Navigation": "location"
        case "FlySight 2": "cpu"
        default: "slider.horizontal.3"
        }
    }

    private var rawEditor: some View {
        TextEditor(text: $model.rawText).font(.system(.body, design: .monospaced)).padding(8)
    }
}

private struct ConfigurationCategoryLabel: View {
    let title: String
    let subtitle: String
    let icon: String

    var body: some View {
        Label {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).foregroundStyle(.primary)
                Text(subtitle).font(.caption).foregroundStyle(.secondary)
            }
        } icon: {
            Image(systemName: icon).frame(width: 28).foregroundStyle(.tint)
        }.padding(.vertical, 4)
    }
}

private struct ConfigurationSectionView: View {
    let title: String
    let fields: [ConfigurationField]
    @ObservedObject var model: ConfigurationViewModel

    var body: some View {
        Form {
            Section {
                Text("Descriptions and choices are read from the comments in your device's CONFIG.TXT.")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
            ForEach(fields) { field in
                Section { ConfigurationSettingEditor(field: field, value: value(for: field), comment: model.document?.comment(for: field.key)) }
            }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
    }

    private func value(for field: ConfigurationField) -> Binding<String> {
        Binding(get: { model.values[field.key, default: ""] }, set: { model.values[field.key] = $0 })
    }
}

private struct ConfigurationSettingEditor: View {
    let field: ConfigurationField
    @Binding var value: String
    let comment: String?

    private var lines: [String] { comment?.components(separatedBy: "\n") ?? [] }
    private var summary: String? { lines.first }
    private var choices: [(String, String)] {
        lines.dropFirst().compactMap { line in
            let parts = line.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            return parts.count == 2 ? (parts[0], parts[1]) : nil
        }
    }
    private var validationError: String? { ConfigurationSchema.validate([field.key: value])[field.key] }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(field.label).font(.headline)
                if let summary { Text(summary).font(.subheadline).foregroundStyle(.secondary) }
                Text(field.key).font(.caption2.monospaced()).foregroundStyle(.tertiary)
            }

            control

            if !choices.isEmpty, !usesChoicePicker {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(choices, id: \.0) { choice in Text("\(choice.0) — \(choice.1)").font(.caption).foregroundStyle(.secondary) }
                }
            }
            if let validationError { Label(validationError, systemImage: "exclamationmark.circle").font(.caption).foregroundStyle(.red) }
        }.padding(.vertical, 4)
    }

    private var usesChoicePicker: Bool { !choices.isEmpty && choices.count <= 12 }

    @ViewBuilder private var control: some View {
        if isBoolean {
            Toggle(value == "1" ? "On" : "Off", isOn: Binding(get: { value == "1" }, set: { value = $0 ? "1" : "0" }))
        } else if usesChoicePicker {
            Picker("Value", selection: $value) {
                ForEach(choices, id: \.0) { choice in Text(choice.1).tag(choice.0) }
                if !choices.contains(where: { $0.0 == value }) { Text("Current: \(value)").tag(value) }
            }.pickerStyle(.menu)
        } else {
            TextField("Value", text: $value)
                .keyboardType(field.kind == .text ? .default : .numbersAndPunctuation)
                .textFieldStyle(.roundedBorder)
        }
    }

    private var isBoolean: Bool {
        if case let .integer(_, _, allowed) = field.kind { return allowed == [0, 1] }
        return false
    }
}

private struct RepeatedEntriesView: View {
    let title: String
    let singular: String
    let icon: String
    let keys: [String]
    @Binding var groups: [[String: String]]
    let document: ConfigurationDocument?

    var body: some View {
        List {
            if groups.isEmpty {
                ContentUnavailableView("No \(title.lowercased())", systemImage: icon, description: Text("Add one when you need it."))
            } else {
                ForEach(groups.indices, id: \.self) { index in
                    NavigationLink { RepeatedEntryEditor(title: "\(singular.capitalized) \(index + 1)", keys: keys, group: $groups[index], document: document) } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("\(singular.capitalized) \(index + 1)")
                            Text(entrySummary(groups[index])).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }.padding(.vertical, 4)
                    }
                }.onDelete { groups.remove(atOffsets: $0) }
            }
        }
        .navigationTitle(title)
        .toolbar { ToolbarItem(placement: .primaryAction) { Button("Add", systemImage: "plus") { groups.append(Dictionary(uniqueKeysWithValues: keys.map { ($0, "0") })) } } }
    }

    private func entrySummary(_ group: [String: String]) -> String {
        keys.compactMap { key in group[key].map { "\(ConfigurationSchema.byKey[key]?.label ?? key): \($0)" } }.joined(separator: " · ")
    }
}

private struct RepeatedEntryEditor: View {
    let title: String
    let keys: [String]
    @Binding var group: [String: String]
    let document: ConfigurationDocument?

    var body: some View {
        Form {
            ForEach(keys, id: \.self) { key in
                let field = repeatedField(for: key)
                Section { ConfigurationSettingEditor(field: field, value: Binding(get: { group[key, default: ""] }, set: { group[key] = $0 }), comment: document?.comment(for: key)) }
            }
        }.navigationTitle(title).navigationBarTitleDisplayMode(.inline)
    }

    private func repeatedField(for key: String) -> ConfigurationField {
        switch key {
        case "Sp_Mode": .init(key, "What to announce", title)
        case "Sp_Units": .init(key, "Units", title)
        case "Sp_Dec": .init(key, "Precision", title)
        case "Alarm_Elev": .init(key, "Elevation", title)
        case "Alarm_Type": .init(key, "Sound", title)
        case "Alarm_File": .init(key, "Audio file", title, .text)
        case "Win_Top": .init(key, "Top elevation", title)
        case "Win_Bottom": .init(key, "Bottom elevation", title)
        default: .init(key, key, title, .text)
        }
    }
}
