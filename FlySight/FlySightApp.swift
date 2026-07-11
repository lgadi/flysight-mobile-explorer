//
//  FlySightApp.swift
//  FlySight
//
//  Created by Michael Cooper on 2024-04-04.
//

import SwiftUI
import FlySightCore // Ensure this is imported

@main
struct FlySightApp: App {
    @StateObject private var bluetoothManager = FlySightCore.BluetoothManager()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            ContentView(bluetoothManager: bluetoothManager)
                .onChange(of: scenePhase) { _, phase in
                    if phase != .active {
                        bluetoothManager.cancelDownload()
                        bluetoothManager.cancelUpload()
                    }
                }
        }
    }
}
