import SwiftUI

@main
struct CodexDEVApp: App {
    var body: some Scene {
        WindowGroup {
            if let endpoint = SelfTest.endpoint {
                ProgressView("Funktionstest").task { await SelfTest.run(endpoint) }
            } else {
                Text("CodexDEV")
            }
        }
    }
}
