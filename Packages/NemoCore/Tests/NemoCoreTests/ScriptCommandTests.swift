import Testing
@testable import NemoCore

@Suite("ScriptCommand")
struct ScriptCommandTests {
    let path = "/Users/me/scripts/tools/Open Repo_Now.sh"

    func script(_ header: String, path: String? = nil) -> ScriptCommand? {
        ScriptCommand.parse(source: "#!/bin/bash\n" + header + "\necho hi\n", path: path ?? self.path, home: "/Users/me")
    }

    @Test func parsesRequiredMetadata() throws {
        let command = try #require(script("""
        # @raycast.schemaVersion 1
        # @raycast.title Open Repo
        # @raycast.mode compact
        # @raycast.description Opens the repo
        """))
        #expect(command.title == "Open Repo")
        #expect(command.mode == .compact)
        #expect(command.description == "Opens the repo")
        #expect(command.packageName == "tools")
        #expect(command.currentDirectoryPath == "/Users/me/scripts/tools")
        #expect(command.slug == "open-repo-now")
        #expect(command.id.hasPrefix("script-"))
        #expect(command.id.count == "script-".count + 16)
        #expect(command.keywords.contains("repo"))
        #expect(command.keywords.contains("tools"))
        #expect(command.keywords.suffix(2) == ["script", "command"])
        #expect(command.searchItem.target == .command(id: "script:" + command.id))
        #expect(command.searchItem.subtype == .scriptCommand)
    }

    @Test func managedScriptIDsSurviveFolderMove() throws {
        let header = "# @raycast.schemaVersion 1\n# @raycast.title X\n# @raycast.mode compact"
        func id(_ path: String, managed: String?) throws -> String {
            try #require(ScriptCommand.parse(source: "#!/bin/bash\n" + header, path: path, managedFolder: managed)).id
        }
        let old = try id("/Users/me/Library/Application Support/SuperSpot/Script Commands/a/x.sh",
                         managed: "/Users/me/Library/Application Support/SuperSpot/Script Commands")
        let new = try id("/Users/me/Library/Application Support/Nemo/Script Commands/a/x.sh",
                         managed: "/Users/me/Library/Application Support/Nemo/Script Commands/")
        #expect(old == new)
        #expect(try id("/Users/me/scripts/x.sh", managed: "/Users/me/Library/Application Support/Nemo/Script Commands")
                == id("/Users/me/scripts/x.sh", managed: nil))
        #expect(ScriptCommand.idPath("/a/bc/x.sh", managedFolder: "/a/b") == "/a/bc/x.sh")
    }

    @Test func rejectsIncompleteHeaders() {
        #expect(script("# @raycast.title X\n# @raycast.mode compact") == nil)
        #expect(script("# @raycast.schemaVersion 2\n# @raycast.title X\n# @raycast.mode compact") == nil)
        #expect(script("# @raycast.schemaVersion 1\n# @raycast.mode compact") == nil)
        #expect(script("# @raycast.schemaVersion 1\n# @raycast.title X\n# @raycast.mode loud") == nil)
        #expect(ScriptCommand.parse(source: "  \n", path: path) == nil)
    }

    @Test func acceptsOtherCommentStyles() {
        let js = script("// @raycast.schemaVersion 1\n// @raycast.title JS\n// @raycast.mode silent")
        #expect(js?.mode == .silent)
        let lua = script("-- @raycast.schemaVersion 1\n-- @raycast.title Lua\n-- @raycast.mode fullOutput")
        #expect(lua?.mode == .fullOutput)
    }

    @Test func inlineNeedsRefreshTime() {
        let base = "# @raycast.schemaVersion 1\n# @raycast.title T\n# @raycast.mode inline"
        #expect(script(base)?.mode == .compact)
        let refreshing = script(base + "\n# @raycast.refreshTime 5s")
        #expect(refreshing?.mode == .inline)
        #expect(refreshing?.refreshTime == "10s")
        #expect(ScriptCommand.normalizeRefreshTime("2h") == "2h")
        #expect(ScriptCommand.normalizeRefreshTime("2 weeks") == nil)
    }

    @Test func overridesAndIcons() {
        let base = "# @raycast.schemaVersion 1\n# @raycast.title T\n# @raycast.mode compact\n"
        let command = script(base + """
        # @raycast.packageName Dev Tools
        # @raycast.icon icon.png
        # @raycast.iconDark 🚀
        # @raycast.currentDirectoryPath ~/code
        # @raycast.needsConfirmation true
        """)
        #expect(command?.packageName == "Dev Tools")
        #expect(command?.icon == .emoji("🚀"))
        #expect(command?.currentDirectoryPath == "/Users/me/code")
        #expect(command?.needsConfirmation == true)
        #expect(script(base + "# @raycast.icon images/logo.png")?.icon == .file(path: "/Users/me/scripts/tools/images/logo.png"))
        #expect(script(base + "# @raycast.icon https://x.dev/i.png")?.icon == .remote("https://x.dev/i.png"))
        #expect(script(base + "# @raycast.icon README")?.icon == nil)
        #expect(script(base + "# @raycast.currentDirectoryPath ../other")?.currentDirectoryPath == "/Users/me/scripts/other")
    }

    @Test func parsesArguments() throws {
        let command = try #require(script("""
        # @raycast.schemaVersion 1
        # @raycast.title Search
        # @raycast.mode silent
        # @raycast.argument2 { "type": "dropdown", "placeholder": "Engine", "data": [{"title": "Google", "value": "g"}, {"value": "d"}] }
        # @raycast.argument1 { "type": "text", "placeholder": "Query", "percentEncoded": true }
        # @raycast.argument3 { "type": "password", "optional": true }
        # @raycast.argument4 { "type": "text" }
        """))
        #expect(command.arguments.map(\.index) == [1, 2, 3])
        #expect(command.arguments[0].placeholder == "Query")
        #expect(command.arguments[0].percentEncoded)
        #expect(command.arguments[1].kind == .dropdown)
        #expect(command.arguments[1].options == [.init(title: "Google", value: "g"), .init(title: "d", value: "d")])
        #expect(command.arguments[2].kind == .password)
        #expect(command.arguments[2].placeholder == "Argument 3")
        #expect(!command.arguments[2].isRequired)

        #expect(command.argumentValues(["a b&c", "g"]) == .success(["a%20b%26c", "g", ""]))
        guard case .failure(let missing) = command.argumentValues(["", "g", "pw"]) else {
            Issue.record("expected missing argument")
            return
        }
        #expect(missing.arguments.map(\.index) == [1])
    }

    @Test func invocationUsesShebang() throws {
        let command = try #require(script("# @raycast.schemaVersion 1\n# @raycast.title T\n# @raycast.mode compact"))
        let env = command.invocation(firstLine: "#!/usr/bin/env python3", arguments: ["x"])
        #expect(env.executable == "/usr/bin/env")
        #expect(env.arguments == ["python3", path, "x"])
        let none = command.invocation(firstLine: "echo", arguments: [])
        #expect(none.executable == "/bin/bash")
        #expect(none.arguments == [path])
    }

    @Test func candidateFiles() {
        #expect(ScriptCommand.isCandidate(fileName: "hello.sh"))
        #expect(!ScriptCommand.isCandidate(fileName: ".hidden.sh"))
        #expect(!ScriptCommand.isCandidate(fileName: "hello.template.sh"))
        #expect(!ScriptCommand.isCandidate(fileName: "node_modules"))
    }
}

@Suite("ScriptOutput")
struct ScriptOutputTests {
    @Test func messageIsLastLine() {
        let output = ScriptOutput(exitCode: 0, stdout: "\u{1B}[32mfirst\u{1B}[0m\n\nlast line  \n", stderr: "")
        #expect(output.message == "last line")
        #expect(output.combined == "first\n\nlast line")
    }

    @Test func failureFallsBack() {
        #expect(ScriptOutput(exitCode: 1, stdout: "", stderr: "").message == "Script failed")
        #expect(ScriptOutput(exitCode: 2, stdout: "x", stderr: "boom").message == "boom")
    }

    @Test func shortcutNames() {
        #expect(ShortcutCatalog.names(fromListOutput: "A\n\n B \nA\n") == ["A", "B"])
        #expect(ShortcutCatalog.searchItem(name: "A").target == .command(id: "shortcut:A"))
    }
}
