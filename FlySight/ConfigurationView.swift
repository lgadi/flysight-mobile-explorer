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
                else { structuredEditor }
            }
            .navigationTitle("Configuration")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { Task { await model.load(using: bluetoothManager) } } label: { Image(systemName: "arrow.clockwise") }
                        .disabled(model.isBusy)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button(model.rawMode ? "Structured" : "Raw") { model.rawMode.toggle() }.disabled(model.document == nil)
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

    private var structuredEditor: some View {
        Form {
            Picker("Display units", selection: $model.units) {
                Text("Metric").tag(ConfigurationUnits.metric.rawValue)
                Text("Imperial").tag(ConfigurationUnits.imperial.rawValue)
            }
            ForEach(groupedSections, id: \.0) { section, fields in
                Section(section) { ForEach(fields) { field in fieldEditor(field) } }
            }
            repeatedSection(title: "Speech entries", keys: ConfigurationSchema.speechKeys, groups: $model.speech)
            repeatedSection(title: "Alarms", keys: ConfigurationSchema.alarmKeys, groups: $model.alarms)
            repeatedSection(title: "Silence windows", keys: ConfigurationSchema.silenceWindowKeys, groups: $model.windows)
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

    @ViewBuilder private func fieldEditor(_ field: ConfigurationField) -> some View {
        TextField(field.label, text: Binding(get: { model.values[field.key, default: ""] }, set: { model.values[field.key] = $0 }))
            .keyboardType(field.kind == .text ? .default : .numbersAndPunctuation)
    }

    private func repeatedSection(title: String, keys: [String], groups: Binding<[[String: String]]>) -> some View {
        Section(title) {
            ForEach(groups.wrappedValue.indices, id: \.self) { index in
                VStack(alignment: .leading) {
                    HStack { Text("Entry \(index + 1)").font(.headline); Spacer(); Button(role: .destructive) { groups.wrappedValue.remove(at: index) } label: { Image(systemName: "trash") } }
                    ForEach(keys, id: \.self) { key in
                        TextField(ConfigurationSchema.byKey[key]?.label ?? key, text: Binding(get: { groups.wrappedValue[index][key, default: ""] }, set: { groups.wrappedValue[index][key] = $0 }))
                            .textFieldStyle(.roundedBorder)
                    }
                }
            }
            Button("Add entry", systemImage: "plus") { groups.wrappedValue.append(Dictionary(uniqueKeysWithValues: keys.map { ($0, "0") })) }
        }
    }

    private var rawEditor: some View {
        TextEditor(text: $model.rawText).font(.system(.body, design: .monospaced)).padding(8)
    }
}
