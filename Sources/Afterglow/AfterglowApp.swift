import SwiftUI

@main
enum AfterglowMain {
    static func main() {
        if SnapshotCommand.isRequested(CommandLine.arguments) {
            MainActor.assumeIsolated {
                SnapshotCommand.run(arguments: CommandLine.arguments)
            }
        }
        AfterglowApp.main()
    }
}

struct AfterglowApp: App {
    @State private var model = DayModel()

    var body: some Scene {
        Window("Afterglow", id: "main") {
            SceneScreen(model: model)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1440, height: 900)
        .commands {
            DayCommands(model: model)
        }

        MenuBarExtra {
            MenuBarView(model: model)
        } label: {
            MenuBarLabel(model: model)
        }
        .menuBarExtraStyle(.window)
    }
}

struct DayCommands: Commands {
    let model: DayModel

    var body: some Commands {
        CommandMenu("Day") {
            Button("Previous Day") { model.changeDay(-1) }
                .keyboardShortcut(.leftArrow, modifiers: [])
            Button("Next Day") { model.changeDay(1) }
                .keyboardShortcut(.rightArrow, modifiers: [])
            Button("Today") { model.goToday() }
                .keyboardShortcut("t", modifiers: .command)
            Divider()
            Button("Replay Day") { model.replayDay() }
                .keyboardShortcut(.space, modifiers: [])
            Button("Clear Selection") { model.clearSelection() }
                .keyboardShortcut(.escape, modifiers: [])
            Divider()
            Button("Zoom In") { model.zoom(aroundUnitX: 0.5, factor: 1.4) }
                .keyboardShortcut("=", modifiers: .command)
            Button("Zoom Out") { model.zoom(aroundUnitX: 0.5, factor: 1 / 1.4) }
                .keyboardShortcut("-", modifiers: .command)
            Button("Reset View") { model.resetView() }
                .keyboardShortcut("0", modifiers: .command)
            Divider()
            Button("Connect Screen Time") { model.openAccessPanel() }
                .disabled(model.hasRealData)
        }
    }
}
