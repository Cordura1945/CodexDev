import XCTest

/// Walks through the app like a person would, against the stand-ins in tests/, and takes pictures on the way.
/// scripts/ui_test.sh starts the stand-ins and collects the pictures.
final class TourTests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = false
        app = XCUIApplication()
    }

    private func launch(_ extra: [String] = []) {
        app.launchArguments = ["-demo", "http://127.0.0.1:18080/v1", "http://127.0.0.1:18081", "-github", "http://127.0.0.1:18082", "-AppleLanguages", "(de)", "-AppleLocale", "de_DE"] + extra
        app.launch()
    }

    private func picture(_ name: String) {
        Thread.sleep(forTimeInterval: 0.7)
        let shot = XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: shot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        if let folder = ProcessInfo.processInfo.environment["SHOTS"] { try? shot.pngRepresentation.write(to: URL(fileURLWithPath: folder).appendingPathComponent(name + ".png")) }
    }

    @discardableResult
    private func wait(_ element: XCUIElement, _ seconds: TimeInterval = 30, file: StaticString = #filePath, line: UInt = #line) -> XCUIElement {
        if !element.waitForExistence(timeout: seconds) {
            picture("fehler")
            XCTFail("missing: \(element)\n\(app.debugDescription.prefix(6000))", file: file, line: line)
        }
        return element
    }
    private func text(_ part: String) -> XCUIElement { app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", part)).firstMatch }

    /// Something in the menu at the left.
    private func go(_ id: String) {
        wait(app.buttons["menu"]).tap()
        wait(app.buttons[id]).tap()
        Thread.sleep(forTimeInterval: 0.4)
    }

    func testTour() {
        launch(["-fresh"])
        wait(app.buttons["signIn"])
        picture("01-willkommen")
        app.buttons["signIn"].tap()

        wait(app.buttons["add"]).tap()
        wait(app.buttons["Neues Projekt"].firstMatch).tap()
        let name = wait(app.textFields["name"])
        name.tap()
        name.typeText("Wetterseite")
        app.buttons["create"].tap()

        let composer = wait(app.descendants(matching: .any)["composer"].firstMatch)
        picture("02-neues-projekt")
        composer.tap()
        composer.typeText("Teste die Werkzeuge")
        app.buttons["send"].tap()

        // A command, then a change to a file; both only after a yes.
        wait(text("Befehl ausführen?"), 60)
        picture("03-befehl-bestaetigen")
        app.buttons["approve"].tap()
        wait(text("Dateien ändern?"), 60)
        picture("04-aenderung-bestaetigen")
        app.buttons["approve"].tap()
        wait(text("codexdev-42"), 60)
        picture("05-antwort")
        text("Datei geändert").tap()
        wait(text("Hallo aus Codex"))
        picture("05b-unterschiede")
        app.buttons["Fertig"].firstMatch.tap()

        wait(app.buttons["menu"]).tap()
        wait(app.buttons["agentsFile"])
        picture("05a-menue")
        app.buttons["agentsFile"].tap()
        let agents = wait(app.textViews["agents"])
        agents.tap()
        agents.typeText("# Wetterseite\n\nAntworte kurz.")
        picture("05c-agents")
        app.buttons["Sichern"].firstMatch.tap()

        app.buttons["options"].tap()
        wait(text("Gründlichkeit"))
        picture("06-modelle")
        app.buttons["Fertig"].tap()

        go("tab-Dateien")
        wait(app.staticTexts["AGENTS.md"])
        picture("06b-dateien")
        wait(app.staticTexts["hallo.txt"]).tap()
        wait(app.textViews.firstMatch)
        picture("07-editor")
        app.buttons["Schließen"].tap()

        go("tab-Git")
        wait(app.buttons["stageAll"])
        picture("08-git")
        app.buttons["stageAll"].tap()
        let message = wait(app.descendants(matching: .any)["message"].firstMatch)
        message.tap()
        message.typeText("Erster Stand")
        app.buttons["Commit"].tap()
        // Without a name for commits Git says what is missing.
        wait(app.alerts.firstMatch)
        app.alerts.buttons["OK"].firstMatch.tap()

        go("tab-Terminal")
        let command = wait(app.textFields["command"])
        command.tap()
        command.typeText("git config --global user.name Test && git config --global user.email test@example.com && git commit -qm Start && git log --oneline | wc -l && ls\n")
        wait(text("hallo.txt"))
        picture("09-terminal")

        go("tab-Git")
        wait(app.buttons.containing(NSPredicate(format: "label CONTAINS 'Start'")).firstMatch)
        picture("10-git-verlauf")

        // A no is a no: the file of this second conversation stays away.
        go("tab-Codex")
        app.buttons["Neue Sitzung"].tap()
        let second = wait(app.descendants(matching: .any)["composer"].firstMatch)
        second.tap()
        second.typeText("Zweiter Versuch")
        app.buttons["send"].tap()
        wait(text("Befehl ausführen?"), 60)
        app.buttons["Ablehnen"].tap()
        wait(text("Dateien ändern?"), 60)
        app.buttons["Ablehnen"].tap()
        wait(text("Änderung abgelehnt"), 60)
        picture("10b-abgelehnt")

        go("allProjects")
        wait(app.buttons["project-Wetterseite"])
        wait(text("Teste die Werkzeuge"))
        picture("11-start")
        app.buttons["settings"].tap()
        wait(text("test@example.com"))
        picture("12-einstellungen")
        app.swipeUp()
        app.swipeUp()
        wait(app.buttons["Lizenzen"].firstMatch).tap()
        wait(text("libgit2"))
        app.terminate()

        // A new start: signed in still, and the conversation is there again.
        launch(["-AppleInterfaceStyle", "Dark", "-appearance", "dark"])
        wait(app.buttons["project-Wetterseite"], 60)
        wait(text("Teste die Werkzeuge"), 60).tap()
        wait(text("codexdev-42"), 60)
        picture("13-fortgesetzt-dunkel")
        go("allProjects")
        wait(app.buttons["project-Wetterseite"])
        picture("14-start-dunkel")
        app.buttons["project-Wetterseite"].tap()
        wait(app.buttons["Neue Sitzung"].firstMatch).tap()
        wait(text("Wie kann ich dir heute helfen?"))
        picture("15-chat-dunkel")
        wait(app.buttons["menu"]).tap()
        wait(app.buttons["agentsFile"])
        picture("16-menue-dunkel")
    }

    /// From an empty project to a finished file: template, repository in an organization, a failed build that Codex looks at, a good one.
    func testBuild() {
        launch(["-fresh"])
        wait(app.buttons["signIn"]).tap()
        wait(app.buttons["add"]).tap()
        wait(app.buttons["Neues Projekt"].firstMatch).tap()
        let name = wait(app.textFields["name"])
        name.tap()
        name.typeText("Rechner")
        app.buttons["create"].tap()
        wait(app.descendants(matching: .any)["composer"].firstMatch)
        go("tab-Terminal")
        let command = wait(app.textFields["command"])
        command.tap()
        command.typeText("git config --global user.name Test && git config --global user.email test@example.com && echo gemacht\n")
        wait(app.staticTexts["gemacht"])

        go("tab-Bauen")
        wait(app.buttons["kind-windows"])
        picture("20-bauen")
        app.buttons["kind-windows"].tap()
        wait(app.buttons["newRepository"]).tap()
        let owner = wait(app.textFields["owner"])
        owner.tap()
        owner.typeText("Test-Apps")
        picture("21-repository")
        app.buttons["createRepository"].tap()
        wait(app.buttons["build"])
        picture("22-bereit")
        app.buttons["build"].tap()
        wait(app.buttons["Senden und bauen"].firstMatch).tap()
        wait(text("Programm bauen"), 60)
        picture("23-laeuft")
        wait(app.buttons["repair"], 60)
        picture("24-fehler")
        app.buttons["repair"].tap()
        wait(text("error CS1002"), 60)
        picture("25-an-codex")
        wait(text("Befehl ausführen?"), 60)
        app.buttons["approve"].tap()
        wait(text("Dateien ändern?"), 60)
        app.buttons["approve"].tap()
        wait(text("codexdev-42"), 60)

        go("tab-Bauen")
        wait(app.buttons["build"]).tap()
        wait(app.buttons["Senden und bauen"].firstMatch).tap()
        wait(app.buttons["fetch"], 90)
        picture("26-erfolg")
        app.buttons["fetch"].tap()
        wait(app.buttons["result-Rechner.exe"], 30)
        picture("27-datei")
        go("tab-Git")
        wait(text("Alles festgehalten"))
    }
}
