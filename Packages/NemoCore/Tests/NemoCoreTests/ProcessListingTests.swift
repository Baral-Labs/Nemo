import Testing
@testable import NemoCore

struct ProcessListingTests {
    @Test func parsesPS() {
        let output = """
          1   0.0  12345 /sbin/launchd
        812  12.5 204800 /Applications/Safari.app/Contents/MacOS/Safari
        bad line
        """
        let rows = ProcessListing.parsePS(output)
        #expect(rows.count == 2)
        #expect(rows[1].pid == 812)
        #expect(rows[1].cpu == 12.5)
        #expect(rows[1].name == "Safari")
    }

    @Test func parsesProcessNamesWithSpaces() {
        let rows = ProcessListing.parsePS("42 1.0 100 /Applications/Visual Studio Code.app/Contents/MacOS/Electron")
        #expect(rows.first?.command == "/Applications/Visual Studio Code.app/Contents/MacOS/Electron")
    }

    @Test func parsesLsofAndDeduplicates() {
        let output = """
        p501
        cnode
        n*:3000
        n[::1]:3000
        p77
        cpostgres
        n127.0.0.1:5432
        """
        let ports = ProcessListing.parseLsof(output)
        #expect(ports.map(\.port) == [3000, 5432])
        #expect(ports[0].command == "node")
        #expect(ports[0].pid == 501)
        #expect(ports[1].address == "127.0.0.1")
    }

    @Test func portQueries() {
        #expect(ProcessListing.portQuery(":3000") == 3000)
        #expect(ProcessListing.portQuery("8080") == 8080)
        #expect(ProcessListing.portQuery("node") == nil)
        #expect(ProcessListing.portQuery("99999") == nil)
    }

    @Test func formatsMemoryAndColors() {
        #expect(ProcessListing.formatMemory(kilobytes: 204_800) == "200 MB")
        #expect(ProcessListing.formatMemory(kilobytes: 2_097_152) == "2.0 GB")
        #expect(ColorFormatter.hex(red: 1, green: 0.5, blue: 0) == "#FF8000")
    }
}
