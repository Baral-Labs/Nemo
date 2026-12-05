import CoreGraphics
import Testing
@testable import NemoCore

struct LauncherPlacementTests {
    let visible = CGRect(x: 0, y: 0, width: 1440, height: 875)
    let size = CGSize(width: 750, height: 474)

    @Test func defaultIsCenteredNearTop() {
        let origin = LauncherPlacement.defaultOrigin(size: size, in: visible)
        #expect(origin.x == 345)
        #expect(abs(origin.y - (875 - 875 * 0.18 - 474)) < 0.001)
    }

    @Test func savedOffsetRoundTrips() {
        let screen = CGRect(x: 1440, y: 100, width: 1920, height: 1000)
        let origin = CGPoint(x: 1600, y: 300)
        let offset = LauncherPlacement.offset(of: origin, in: screen)
        #expect(LauncherPlacement.origin(savedOffset: offset, size: size, in: screen) == origin)
    }

    @Test func missingOffsetUsesDefault() {
        #expect(LauncherPlacement.origin(savedOffset: nil, size: size, in: visible) == LauncherPlacement.defaultOrigin(size: size, in: visible))
    }

    @Test func offscreenPositionIsClamped() {
        let origin = LauncherPlacement.origin(savedOffset: CGPoint(x: 1300, y: -200), size: size, in: visible)
        #expect(origin == CGPoint(x: 690, y: 0))
        let high = LauncherPlacement.clamp(CGPoint(x: -50, y: 900), size: size, in: visible)
        #expect(high == CGPoint(x: 0, y: 401))
    }

    @Test func tooSmallScreenPinsTopLeft() {
        let small = CGRect(x: 0, y: 0, width: 600, height: 400)
        #expect(LauncherPlacement.clamp(CGPoint(x: 100, y: 100), size: size, in: small) == CGPoint(x: 0, y: -74))
    }
}

struct ShellTests {
    @Test func prefixParsing() {
        #expect(ShellPrefix.command(in: "> ls -la") == "ls -la")
        #expect(ShellPrefix.command(in: ">pwd") == "pwd")
        #expect(ShellPrefix.command(in: "  >  git status ") == "git status")
        #expect(ShellPrefix.command(in: ">") == "")
        #expect(ShellPrefix.command(in: "ls > out") == nil)
        #expect(ShellPrefix.command(in: "safari") == nil)
    }

    @Test func historyIsNewestFirstAndUnique() {
        var history = ShellHistory(limit: 3)
        history.record("ls")
        history.record("pwd")
        history.record(" ls ")
        #expect(history.commands == ["ls", "pwd"])
        history.record("whoami")
        history.record("date")
        #expect(history.commands == ["date", "whoami", "ls"])
        history.record("   ")
        #expect(history.commands.count == 3)
    }

    @Test func historyInitPreservesOrderAndLimit() {
        let history = ShellHistory(commands: ["a", "b", "a", "c"], limit: 2)
        #expect(history.commands == ["a", "b"])
    }

    @Test func historyShrinksWithLimit() {
        var history = ShellHistory(commands: ["a", "b", "c"])
        history.limit = 1
        #expect(history.commands == ["a"])
    }

    @Test func historyMatching() {
        let history = ShellHistory(commands: ["git status", "git log --oneline", "ls -la"])
        #expect(history.matching("git") == ["git status", "git log --oneline"])
        #expect(history.matching("LOG git") == ["git log --oneline"])
        #expect(history.matching("") == history.commands)
    }

    @Test func outputBufferKeepsTail() {
        var buffer = ShellOutputBuffer(limit: 10)
        buffer.append("12345")
        #expect(buffer.text == "12345")
        #expect(!buffer.isTruncated)
        buffer.append("67890abc")
        #expect(buffer.isTruncated)
        #expect(buffer.text.count <= 10)
        #expect(buffer.text.hasSuffix("abc"))
    }

    @Test func outputBufferStartsAtLineBoundary() {
        var buffer = ShellOutputBuffer(limit: 12)
        buffer.append("first line\nsecond\nthird")
        #expect(buffer.text == "third")
    }

    @Test func outputBufferStaysBoundedOverManyChunks() {
        var buffer = ShellOutputBuffer(limit: 1000)
        for i in 0..<5000 { buffer.append("line \(i)\r"); buffer.append("\n") }
        #expect(buffer.isTruncated)
        #expect(buffer.text.count <= 1000)
        #expect(buffer.text.count >= 700)
        #expect(buffer.text.hasSuffix("line 4999\r\n"))
        #expect(buffer.text.hasPrefix("line "))
    }

    @Test func shellScopeKeyword() {
        #expect(SearchScope.shell.defaultKeyword == "sh")
        #expect(!SearchScope.shell.offersFallback)
    }
}

struct FavoritesListTests {
    @Test func addRemoveToggle() {
        var list = FavoritesList(keys: ["a", "a", "", "b"])
        #expect(list.keys == ["a", "b"])
        list.add("c")
        list.add("a")
        #expect(list.keys == ["a", "b", "c"])
        list.toggle("b")
        #expect(list.keys == ["a", "c"])
        list.toggle("b")
        #expect(list.keys == ["a", "c", "b"])
        list.remove("a")
        #expect(!list.contains("a"))
    }

    @Test func moveUsesOnMoveSemantics() {
        var list = FavoritesList(keys: ["a", "b", "c", "d"])
        list.move(fromOffsets: [0], toOffset: 3)
        #expect(list.keys == ["b", "c", "a", "d"])
        list.move(fromOffsets: [3], toOffset: 0)
        #expect(list.keys == ["d", "b", "c", "a"])
        list.move(fromOffsets: [1, 2], toOffset: 4)
        #expect(list.keys == ["d", "a", "b", "c"])
    }

    @Test func shift() {
        var list = FavoritesList(keys: ["a", "b", "c"])
        list.shift("c", by: -1)
        #expect(list.keys == ["a", "c", "b"])
        list.shift("a", by: -1)
        #expect(list.keys == ["a", "c", "b"])
    }

    @Test func resolveSkipsMissingItems() {
        let items = SystemCommand.allCases.map(\.searchItem)
        let list = FavoritesList(keys: [SystemCommand.sleep.stableKey, "gone", SystemCommand.restart.stableKey])
        #expect(list.resolve(in: items).map(\.title) == ["Sleep", "Restart"])
    }
}

struct QuickToggleTests {
    let ports = """

    Hardware Port: Ethernet
    Device: en1
    Ethernet Address: aa:bb

    Hardware Port: Wi-Fi
    Device: en0
    Ethernet Address: cc:dd

    Hardware Port: Thunderbolt Bridge
    Device: bridge0
    """

    @Test func findsWiFiDevice() {
        #expect(NetworkSetupOutput.wifiDevice(fromHardwarePorts: ports) == "en0")
        #expect(NetworkSetupOutput.wifiDevice(fromHardwarePorts: "Hardware Port: Ethernet\nDevice: en1") == nil)
    }

    @Test func parsesAirportPower() {
        #expect(NetworkSetupOutput.isPowerOn("Wi-Fi Power (en0): On\n") == true)
        #expect(NetworkSetupOutput.isPowerOn("Wi-Fi Power (en0): Off") == false)
        #expect(NetworkSetupOutput.isPowerOn("en9 is not a Wi-Fi interface.") == nil)
    }

    @Test func parsesFinderHiddenDefault() {
        #expect(FinderDefaults.showsHiddenFiles("1\n"))
        #expect(FinderDefaults.showsHiddenFiles("YES"))
        #expect(!FinderDefaults.showsHiddenFiles("0"))
        #expect(!FinderDefaults.showsHiddenFiles(""))
    }

    @Test func togglesAreSearchable() {
        let items = SystemCommand.allCases.map(\.searchItem)
        #expect(SearchEngine.search("wifi", in: items).first?.item.title == "Toggle Wi-Fi")
        #expect(SearchEngine.search("bluetooth", in: items).first?.item.title == "Toggle Bluetooth")
        #expect(SearchEngine.search("dnd", in: items).first?.item.title == "Toggle Do Not Disturb")
        #expect(SearchEngine.search("hidden files", in: items).first?.item.title == "Toggle Hidden Files in Finder")
    }
}

struct UTF8ChunkDecoderTests {
    @Test func joinsCharactersSplitAcrossChunks() {
        let bytes = Array("héllo 😀 日本".utf8)
        for split in 0...bytes.count {
            var decoder = UTF8ChunkDecoder()
            let text = decoder.decode(bytes[..<split]) + decoder.decode(bytes[split...]) + decoder.finish()
            #expect(text == "héllo 😀 日本")
        }
    }

    @Test func handlesOneByteChunks() {
        var decoder = UTF8ChunkDecoder()
        var text = ""
        for byte in "a😀b".utf8 { text += decoder.decode([byte]) }
        #expect(text + decoder.finish() == "a😀b")
    }

    @Test func invalidBytesDoNotStall() {
        var decoder = UTF8ChunkDecoder()
        #expect(decoder.decode([0x61, 0xFF]) == "a\u{FFFD}")
        #expect(decoder.decode([0x80, 0x80, 0x80, 0x80]) == "\u{FFFD}\u{FFFD}\u{FFFD}\u{FFFD}")
        #expect(decoder.decode([0xF0, 0x9F]) == "")
        #expect(decoder.finish() == "\u{FFFD}")
    }
}
