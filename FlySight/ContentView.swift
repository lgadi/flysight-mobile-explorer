//
//  ContentView.swift
//  FlySight
//
//  Created by Michael Cooper on 2024-04-04.
//

import SwiftUI
import FlySightCore

struct ContentView: View {
    @ObservedObject var bluetoothManager: BluetoothManager
    @State private var selectedTab: Tab = .devices
    typealias BluetoothManager = FlySightCore.BluetoothManager

    enum Tab: Hashable { case devices, files, configuration }

    var body: some View {
        TabView(selection: $selectedTab) {
            ConnectView(bluetoothManager: bluetoothManager)
                .tabItem { Label("Devices", systemImage: "antenna.radiowaves.left.and.right") }
                .tag(Tab.devices)

            FileExplorerView(bluetoothManager: bluetoothManager)
                .tabItem { Label("Files", systemImage: "folder") }
                .tag(Tab.files)
                .disabled(!isConnected())

            ConfigurationView(bluetoothManager: bluetoothManager)
                .tabItem { Label("Configuration", systemImage: "slider.horizontal.3") }
                .tag(Tab.configuration)
                .disabled(!isConnected())
        }
        .onReceive(bluetoothManager.$connectionState) { newState in
            handleConnectionStateChange(newState)
        }
        .onAppear {
            // Initial check when the view appears
            handleConnectionStateChange(bluetoothManager.connectionState)
        }
    }

    private func isConnected() -> Bool {
        if case .connected = bluetoothManager.connectionState {
            return true
        }
        return false
    }

    private func handleConnectionStateChange(_ newState: BluetoothManager.ConnectionState) {
        switch newState {
        case .connected:
            if selectedTab == .devices {
                selectedTab = .files
            }
        case .idle, .scanningKnown, .scanningPairing, .connecting, .discoveringServices, .discoveringCharacteristics, .disconnecting:
            if selectedTab != .devices {
                if !isConnected() {
                    selectedTab = .devices
                }
            }
        }
    }
}

// Preview needs adjustment if BluetoothManager cannot be simply instantiated
// For preview purposes, you might need a mock BluetoothManager or ensure it can run in preview.
struct ContentView_Previews: PreviewProvider {
    static var previews: some View {
        // ContentView(bluetoothManager: FlySightCore.BluetoothManager()) // This might be problematic for preview
        // A more robust preview setup would involve a mock manager or specific preview initializers.
        // For now, let's assume the app runs on device/simulator for testing this part.
        Text("ContentView Preview (Run on simulator/device for full functionality)")
    }
}
