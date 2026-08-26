//
//  MPMM_Watch_AppApp.swift
//  MPMM Watch App Watch App
//
//  Created by 星健太 on 2026/08/14.
//

import SwiftUI

@main
struct MPMM_Watch_App_Watch_AppApp: App {
    init() {
        WatchAudioRecorderService.shared.activateSession()
    }

    var body: some Scene {
        WindowGroup {
            WatchRecordingView()
        }
    }
}
