import Foundation
import Testing
@testable import NemoCore

@Suite("Bounded public web page reader")
struct WebPageReaderTests {
    private static func response(
        _ text: String, type: String = "text/html", status: Int = 200,
        headers: [String: String] = [:]
    ) -> WebPageReader.Response {
        let body = Data(text.utf8)
        return .init(
            status: status, headers: headers.merging(["content-type": type]) { first, _ in first },
            body: body, receivedBytes: body.count + 100
        )
    }

    @Test func readsReadableHTMLWithoutExecutingOrFetchingResources() async throws {
        let reader = WebPageReader(
            resolve: { host, timeout in
                #expect(host == "www.swift.org")
                #expect(timeout > 0 && timeout <= WebPageReader.resourceTimeout)
                return ["93.184.215.14"]
            },
            transport: { url, host, address, limit, timeout in
                #expect(url.path == "/page")
                #expect(host == "www.swift.org")
                #expect(address == "93.184.215.14")
                #expect(limit == WebPageReader.maximumBytes)
                #expect(timeout <= WebPageReader.requestTimeout)
                return Self.response("""
                <head><title>Hidden</title><style>hidden</style></head>
                <p>Hello &amp; welcome &#x1F30D;</p><script src="/private">secret</script>
                <style>secret</style><img src="http://127.0.0.1/secret">
                <p>Next&nbsp;line &#65; &quot;quote&quot;</p><!-- hidden -->
                """)
            }
        )
        let url = URL(string: "https://www.swift.org/page")!
        let result = try await reader.read(url: url)
        #expect(result.url == url)
        #expect(result.text == "Hello & welcome 🌍 Next line A \"quote\"")
        #expect(!result.truncated)
    }

    @Test func capsTextAtCharacterBoundary() async throws {
        let reader = WebPageReader(
            resolve: { _, _ in ["2606:4700:4700::1111"] },
            transport: { _, _, _, _, _ in
                Self.response(String(repeating: "🌍", count: 20_001), type: "text/plain")
            }
        )
        let result = try await reader.read(url: URL(string: "https://www.swift.org/")!)
        #expect(result.text.count == 20_000)
        #expect(result.truncated)
        #expect(result.text.last == "🌍")
    }

    @Test func plainTextIsNotParsedAsHTML() async throws {
        let reader = WebPageReader(
            resolve: { _, _ in ["8.8.8.8"] },
            transport: { _, _, _, _, _ in Self.response("<script>text</script> &amp;\u{0} end", type: "text/plain") }
        )
        let result = try await reader.read(url: URL(string: "https://www.swift.org/")!)
        #expect(result.text == "<script>text</script> &amp; end")
    }

    @Test(arguments: [
        "http://www.swift.org/", "file:///etc/passwd",
        "https://www.swift.org:444/", "https://localhost/", "https://printer.local/",
        "https://service.internal/", "https://service.test/", "https://service.onion/",
        "https://127.0.0.1/", "https://10.0.0.1/", "https://169.254.169.254/",
        "https://[::1]/", "https://[fe80::1]/", "https://[::ffff:127.0.0.1]/",
        "https://[64:ff9b::7f00:1]/", "https://2130706433/", "https://0x7f000001/",
        "https://127.1/", "https://www.swift.org./", "https://[fe80::1%25en0]/",
    ])
    func rejectsUnsafeURLsBeforeResolution(_ input: String) async {
        guard let url = URL(string: input) else { return }
        let reader = WebPageReader(
            resolve: { _, _ in Issue.record("Unsafe URL reached DNS"); return ["8.8.8.8"] },
            transport: { _, _, _, _, _ in Issue.record("Unsafe URL reached transport"); return Self.response("bad") }
        )
        await #expect(throws: WebPageReader.Error.self) { try await reader.read(url: url) }
    }

    @Test func rejectsUserInformation() async throws {
        var components = try #require(URLComponents(string: "https://www.swift.org/"))
        components.user = "reader"
        components.password = "not-a-credential"
        let url = try #require(components.url)
        let reader = WebPageReader(
            resolve: { _, _ in Issue.record("User information reached DNS"); return ["8.8.8.8"] },
            transport: { _, _, _, _, _ in Self.response("bad") }
        )
        await #expect(throws: WebPageReader.Error.unsafeURL) { try await reader.read(url: url) }
    }

    @Test(arguments: [
        "0.1.2.3", "10.1.2.3", "100.64.0.1", "127.255.255.255", "169.254.1.1",
        "172.16.0.1", "172.31.255.255", "192.0.0.1", "192.0.2.1", "192.168.1.1",
        "192.31.196.1", "192.52.193.1", "192.88.99.1", "192.175.48.1",
        "198.18.0.1", "198.19.255.255", "198.51.100.1", "203.0.113.1",
        "224.0.0.1", "240.0.0.1", "255.255.255.255", "::", "::1", "fc00::1", "fdff::1",
        "fe80::1", "ff02::1", "::ffff:8.8.8.8", "64:ff9b::808:808", "2001::1",
        "2001:db8::1", "2002:7f00:1::1", "3fff::1", "2620:4f:8000::1", "not-an-ip",
    ])
    func deniesPrivateReservedAndTransitionAddresses(_ address: String) {
        #expect(!WebPageReader.isPublicAddress(address))
    }

    @Test(arguments: ["8.8.8.8", "93.184.215.14", "1.1.1.1", "172.32.0.1", "2606:4700:4700::1111", "2001:4860:4860::8888"])
    func acceptsPublicAddresses(_ address: String) {
        #expect(WebPageReader.isPublicAddress(address))
    }

    @Test(arguments: [
        ["8.8.8.8", "127.0.0.1"], ["2606:4700:4700::1111", "::1"], [], ["hostname.invalid"],
    ])
    func rejectsMixedOrUnresolvedDNSAnswers(_ addresses: [String]) async {
        let reader = WebPageReader(
            resolve: { _, _ in addresses },
            transport: { _, _, _, _, _ in Issue.record("Unsafe DNS answer reached transport"); return Self.response("bad") }
        )
        await #expect(throws: WebPageReader.Error.unsafeAddress) {
            try await reader.read(url: URL(string: "https://www.swift.org/")!)
        }
    }

    @Test func revalidatesEveryRedirectAndPinsResolvedAddress() async throws {
        let reader = WebPageReader(
            resolve: { host, _ in host == "www.swift.org" ? ["8.8.8.8"] : ["1.1.1.1"] },
            transport: { url, host, address, limit, _ in
                if host == "www.swift.org" {
                    #expect(address == "8.8.8.8")
                    return Self.response("", status: 302, headers: ["location": "https://swift.org/final"])
                }
                #expect(host == "swift.org")
                #expect(address == "1.1.1.1")
                #expect(url.path == "/final")
                #expect(limit == WebPageReader.maximumBytes - 100)
                return Self.response("Finished")
            }
        )
        let result = try await reader.read(url: URL(string: "https://www.swift.org/start")!)
        #expect(result.url.absoluteString == "https://swift.org/final")
        #expect(result.text == "Finished")
    }

    @Test func rejectsDNSRebindingOnSameOriginRedirect() async {
        let resolver = RebindingResolver()
        let reader = WebPageReader(
            resolve: { _, _ in await resolver.next() },
            transport: { url, _, address, _, _ in
                #expect(address == "8.8.8.8")
                #expect(url.path == "/start")
                return Self.response("", status: 302, headers: ["location": "/private"])
            }
        )
        await #expect(throws: WebPageReader.Error.unsafeAddress) {
            try await reader.read(url: URL(string: "https://www.swift.org/start")!)
        }
    }

    @Test(arguments: ["http://www.swift.org/", "https://127.0.0.1/"])
    func blocksUnsafeRedirect(_ location: String) async {
        let reader = WebPageReader(
            resolve: { _, _ in ["8.8.8.8"] },
            transport: { _, _, _, _, _ in Self.response("", status: 302, headers: ["location": location]) }
        )
        await #expect(throws: WebPageReader.Error.self) {
            try await reader.read(url: URL(string: "https://www.swift.org/")!)
        }
    }

    @Test func limitsRedirects() async {
        let reader = WebPageReader(
            resolve: { _, _ in ["8.8.8.8"] },
            transport: { _, _, _, _, _ in Self.response("", status: 302, headers: ["location": "/loop"]) }
        )
        await #expect(throws: WebPageReader.Error.tooManyRedirects) {
            try await reader.read(url: URL(string: "https://www.swift.org/")!)
        }
    }

    @Test func enforcesCumulativeByteLimit() async {
        let reader = WebPageReader(
            resolve: { _, _ in ["8.8.8.8"] },
            transport: { _, _, _, _, _ in
                .init(status: 302, headers: ["location": "/again"], body: Data(), receivedBytes: 300_000)
            }
        )
        await #expect(throws: WebPageReader.Error.responseTooLarge) {
            try await reader.read(url: URL(string: "https://www.swift.org/")!)
        }
    }

    @Test(arguments: ["", "; charset=utf-8", "application/pdf", "application/json", "image/png", "text/html; charset=utf-16"])
    func rejectsUnsupportedContent(_ type: String) async {
        let reader = WebPageReader(
            resolve: { _, _ in ["8.8.8.8"] },
            transport: { _, _, _, _, _ in Self.response("bad", type: type) }
        )
        await #expect(throws: WebPageReader.Error.unsupportedContent) {
            try await reader.read(url: URL(string: "https://www.swift.org/")!)
        }
    }

    @Test func rejectsCompressedBody() async {
        let reader = WebPageReader(
            resolve: { _, _ in ["8.8.8.8"] },
            transport: { _, _, _, _, _ in Self.response("bad", headers: ["content-encoding": "gzip"]) }
        )
        await #expect(throws: WebPageReader.Error.unsupportedContent) {
            try await reader.read(url: URL(string: "https://www.swift.org/")!)
        }
    }

    @Test func sanitizesUnderlyingErrors() async {
        let reader = WebPageReader(
            resolve: { _, _ in throw NSError(domain: "sensitive-origin-and-token", code: 1) },
            transport: { _, _, _, _, _ in Self.response("bad") }
        )
        do {
            _ = try await reader.read(url: URL(string: "https://www.swift.org/?token=secret")!)
            Issue.record("Expected failure")
        } catch {
            #expect(error.localizedDescription == "The page could not be retrieved.")
        }
    }

    @Test func honorsCancellationBeforeDNS() async {
        let reader = WebPageReader(
            resolve: { _, _ in Issue.record("Cancelled task resolved DNS"); return ["8.8.8.8"] },
            transport: { _, _, _, _, _ in Self.response("bad") }
        )
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await reader.read(url: URL(string: "https://www.swift.org/")!)
        }
        await #expect(throws: CancellationError.self) { try await task.value }
    }

    @Test func honorsCancellationDuringResolution() async {
        let started = AsyncStream<Void>.makeStream()
        let reader = WebPageReader(
            resolve: { _, _ in
                started.continuation.yield(())
                try await Task.sleep(for: .seconds(60))
                return ["8.8.8.8"]
            },
            transport: { _, _, _, _, _ in
                Issue.record("Cancelled DNS resolution reached transport")
                return Self.response("bad")
            }
        )
        let task = Task { try await reader.read(url: URL(string: "https://www.swift.org/")!) }
        for await _ in started.stream { break }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        started.continuation.finish()
    }

    @Test func honorsCancellationDuringRetrieval() async {
        let started = AsyncStream<Void>.makeStream()
        let reader = WebPageReader(
            resolve: { _, _ in ["8.8.8.8"] },
            transport: { _, _, _, _, _ in
                started.continuation.yield(())
                try await Task.sleep(for: .seconds(60))
                return Self.response("bad")
            }
        )
        let task = Task { try await reader.read(url: URL(string: "https://www.swift.org/")!) }
        for await _ in started.stream { break }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        started.continuation.finish()
    }

    @Test func overallDeadlineIncludesDNSAndResponse() async {
        let reader = WebPageReader(
            resourceTimeout: 0.02,
            resolve: { _, timeout in
                #expect(timeout <= 0.02)
                try await Task.sleep(for: .milliseconds(30))
                return ["8.8.8.8"]
            },
            transport: { _, _, _, _, _ in
                Issue.record("Expired DNS budget reached transport")
                return Self.response("bad")
            }
        )
        await #expect(throws: WebPageReader.Error.timedOut) {
            try await reader.read(url: URL(string: "https://www.swift.org/")!)
        }
        let slowResponse = WebPageReader(
            resourceTimeout: 0.02,
            resolve: { _, _ in ["8.8.8.8"] },
            transport: { _, _, _, _, timeout in
                #expect(timeout <= 0.02)
                try await Task.sleep(for: .milliseconds(30))
                return Self.response("too late")
            }
        )
        await #expect(throws: WebPageReader.Error.timedOut) {
            try await slowResponse.read(url: URL(string: "https://www.swift.org/")!)
        }
    }

    @Test func parsesBoundedFixedAndChunkedHTTP() throws {
        let fixed = Data("HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Length: 5\r\n\r\nHello".utf8)
        let parsed = try #require(try WebPageReader.parseResponse(fixed, eof: false, limit: 1_000))
        #expect(String(decoding: parsed.body, as: UTF8.self) == "Hello")
        #expect(parsed.receivedBytes == fixed.count)
        let chunked = Data("HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nTransfer-Encoding: chunked\r\n\r\n5\r\nHello\r\n0\r\n\r\n".utf8)
        let chunks = try #require(try WebPageReader.parseResponse(chunked, eof: false, limit: 1_000))
        #expect(String(decoding: chunks.body, as: UTF8.self) == "Hello")
        #expect(try WebPageReader.parseResponse(Data(chunked.dropLast()), eof: false, limit: 1_000) == nil)
    }

    @Test(arguments: [
        "HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Length: 9\r\n\r\nshort",
        "HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Length: 1\r\nContent-Length: 1\r\n\r\na",
        "HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Length: 1\r\nTransfer-Encoding: chunked\r\n\r\na",
        "HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nTransfer-Encoding: chunked\r\n\r\n1\r\naXX0\r\n\r\n",
        "HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nTransfer-Encoding: chunked\r\n\r\n0\r\nLocation: http://localhost\r\n\r\n",
        "HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\n Location: /hidden\r\n\r\n",
        "HTTP/1.1 200 OK\r\n\r\nbody",
    ])
    func rejectsInvalidHTTPFraming(_ wire: String) {
        #expect(throws: WebPageReader.Error.self) {
            try WebPageReader.parseResponse(Data(wire.utf8), eof: true, limit: 1_000)
        }
    }

    @Test func rejectsOversizedHeadersAndDeclaredBodiesBeforeBuffering() {
        #expect(throws: WebPageReader.Error.responseTooLarge) {
            try WebPageReader.parseResponse(Data(repeating: 65, count: 32_769), eof: false, limit: 100_000)
        }
        let wire = Data("HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Length: 9999999\r\n\r\n".utf8)
        #expect(throws: WebPageReader.Error.responseTooLarge) {
            try WebPageReader.parseResponse(wire, eof: false, limit: 1_000)
        }
    }

    @Test func stripsUnclosedActiveMarkupAndControlCharacters() {
        #expect(WebPageReader.readableText("<p>Visible</p><script>never closes", html: true) == "Visible")
        #expect(WebPageReader.readableText("<p>Visible</p><!-- never closes", html: true) == "Visible")
        #expect(WebPageReader.readableText("A&#x202E;B&#0;C", html: true) == "A B C")
        #expect(WebPageReader.readableText("<p title='a > b'>Visible</p>", html: true) == "Visible")
        #expect(WebPageReader.readableText("<template><template>hidden</template>also hidden</template>Visible", html: true) == "Visible")
        #expect(WebPageReader.readableText(String(repeating: "<", count: 100_000), html: true).isEmpty)
    }
}

private actor RebindingResolver {
    private var calls = 0

    func next() -> [String] {
        calls += 1
        return calls == 1 ? ["8.8.8.8"] : ["127.0.0.1"]
    }
}
