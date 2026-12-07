import SwiftUI

@main
struct ArtaApp: App {
    @StateObject private var model = AppModel()

    init() {
        if CommandLine.arguments.contains("--loudness-selftest") {
            LoudnessSelfTest.run()
            exit(0)
        }
        if CommandLine.arguments.contains("--bench-plots") {
            MainActor.assumeIsolated { PlotBench.run() }
            exit(0)
        }
    }

    var body: some Scene {
        WindowGroup("smARTA v8 — Acoustic Measurement") {
            MainView()
                .environmentObject(model)
                .environmentObject(model.viewport)
                .frame(minWidth: 1000, minHeight: 640)
        }
        .commands {
            CommandGroup(replacing: .newItem) {}
        }
    }
}
