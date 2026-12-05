import Foundation
import Testing
@testable import NemoCore

struct WebResultsTests {
    private let configured = WebResultsConfiguration(apiKey: "secret", endpoint: "https://searx.example.org/", engineID: "cx123")

    @Test func braveRequest() throws {
        let request = try #require(WebResultsProvider.brave.request(for: " swift actors ", configuration: configured))
        #expect(request.url?.absoluteString == "https://api.search.brave.com/res/v1/web/search?q=swift%20actors&count=10")
        #expect(request.value(forHTTPHeaderField: "X-Subscription-Token") == "secret")
        #expect(request.value(forHTTPHeaderField: "Accept") == "application/json")
    }

    @Test func kagiRequest() throws {
        let request = try #require(WebResultsProvider.kagi.request(for: "swift", configuration: configured))
        #expect(request.url?.absoluteString == "https://kagi.com/api/v0/search?q=swift&limit=10")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bot secret")
    }

    @Test func searxngRequestUsesEndpointAndOptionalKey() throws {
        let request = try #require(WebResultsProvider.searxng.request(for: "a&b", configuration: configured))
        #expect(request.url?.absoluteString == "https://searx.example.org/search?q=a%26b&format=json")
        let keyless = WebResultsConfiguration(endpoint: "http://localhost:8080")
        let local = try #require(WebResultsProvider.searxng.request(for: "x", configuration: keyless))
        #expect(local.url?.absoluteString == "http://localhost:8080/search?q=x&format=json")
        #expect(local.value(forHTTPHeaderField: "Authorization") == nil)
    }

    @Test func googleRequest() throws {
        let request = try #require(WebResultsProvider.google.request(for: "swift", configuration: configured))
        #expect(request.url?.absoluteString == "https://www.googleapis.com/customsearch/v1?key=secret&cx=cx123&q=swift&num=10")
    }

    @Test func missingConfigurationGivesNoRequest() {
        #expect(WebResultsProvider.brave.request(for: "x", configuration: .init()) == nil)
        #expect(WebResultsProvider.google.request(for: "x", configuration: .init(apiKey: "k")) == nil)
        #expect(WebResultsProvider.searxng.request(for: "x", configuration: .init(endpoint: "not a url")) == nil)
        #expect(WebResultsProvider.brave.request(for: "  ", configuration: configured) == nil)
    }

    @Test func parsesBraveAndStripsHTML() {
        let json = """
        {"web":{"results":[
          {"title":"Swift &amp; <strong>Actors</strong>","url":"https://www.swift.org/actors","description":"Learn <strong>actors</strong>&#39; isolation\\n here"},
          {"title":"Dup","url":"https://www.swift.org/actors","description":""},
          {"title":"Bad","url":"javascript:alert(1)","description":""}
        ]}}
        """
        let results = WebResultsProvider.brave.parse(Data(json.utf8))
        #expect(results == [WebResult(title: "Swift & Actors", url: "https://www.swift.org/actors", snippet: "Learn actors' isolation here")])
        #expect(results.first?.host == "swift.org")
        #expect(results.first?.searchItem.stableKey == "web.result.https://www.swift.org/actors")
        #expect(results.first?.searchItem.source == .browser)
    }

    @Test func parsesKagiSkippingRelatedSearches() {
        let json = """
        {"data":[{"t":0,"url":"https://a.com","title":"A","snippet":"one"},{"t":1,"list":["related"]},{"t":0,"url":"https://b.com","title":"B"}]}
        """
        #expect(WebResultsProvider.kagi.parse(Data(json.utf8)).map(\.url) == ["https://a.com", "https://b.com"])
    }

    @Test func parsesSearxngAndGoogle() {
        let searx = #"{"results":[{"url":"https://a.com","title":"A","content":"x"}]}"#
        #expect(WebResultsProvider.searxng.parse(Data(searx.utf8)) == [WebResult(title: "A", url: "https://a.com", snippet: "x")])
        let google = #"{"items":[{"link":"https://g.com","title":"G","snippet":"y"},{"title":"no link"}]}"#
        #expect(WebResultsProvider.google.parse(Data(google.utf8)) == [WebResult(title: "G", url: "https://g.com", snippet: "y")])
    }

    @Test func parseLimitsAndToleratesGarbage() {
        let rows = (0..<20).map { #"{"url":"https://a.com/\#($0)","title":"t"}"# }.joined(separator: ",")
        #expect(WebResultsProvider.searxng.parse(Data(#"{"results":[\#(rows)]}"#.utf8)).count == 10)
        #expect(WebResultsProvider.brave.parse(Data("nope".utf8)).isEmpty)
        #expect(WebResultsProvider.searxng.parse(Data(#"{"results":[\#(rows)]}"#.utf8), limit: 0).isEmpty)
    }

    @Test func validatesSuccessfulAndEmptyResponses() throws {
        let data = Data(#"{"results":[{"url":"https://example.com","title":"Example"}]}"#.utf8)
        #expect(try WebResultsProvider.searxng.validatedResults(data, status: 200).count == 1)
        for (provider, response) in [
            (WebResultsProvider.brave, #"{"query":{"original":"x"}}"#),
            (.kagi, #"{"data":[]}"#),
            (.searxng, #"{"results":[]}"#),
            (.google, #"{"searchInformation":{"totalResults":"0"}}"#),
        ] {
            #expect(try provider.validatedResults(Data(response.utf8), status: 200).isEmpty)
        }
    }

    @Test func rejectsMalformedAndProviderErrors() {
        for provider in WebResultsProvider.allCases {
            for body in ["nope", "{}", #"{"error":{"message":"sensitive provider response"}}"#] {
                #expect(throws: WebSearchError.self) {
                    try provider.validatedResults(Data(body.utf8), status: 200)
                }
            }
        }
    }

    @Test func errorsDistinguishAuthorizationQuotaAndOutagesWithoutLeakingBody() {
        for (status, expected) in [(401, "authorization"), (403, "authorization"), (402, "quota"),
                                   (429, "quota"), (503, "unavailable"), (400, "HTTP 400")] {
            do {
                _ = try WebResultsProvider.brave.validatedResults(Data("sensitive".utf8), status: status)
                Issue.record("Expected a search error.")
            } catch {
                #expect(error.localizedDescription.contains(expected))
                #expect(!error.localizedDescription.contains("sensitive"))
            }
        }
    }
}

@Suite("SafeURL")
struct SafeURLTests {
    @Test func allowsWebContactAndMeetingLinks() {
        for link in ["https://example.com/a?b=c", "HTTP://example.com", "mailto:a@b.com", "tel:+15551234",
                     "sms:+15551234", "facetime-audio:a@b.com", "maps://?q=Paris", "addressbook://ABC",
                     "zoommtg://zoom.us/join?confno=1", "msteams:/l/meetup-join/x",
                     "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility",
                     ContactLinks.map("1 Infinite Loop"), ContactLinks.email("a b@c.com")] {
            #expect(SafeURL.isAllowedExternal(link), "\(link)")
        }
    }

    @Test func rejectsFilesScriptsAndUnknownSchemes() {
        for link in ["file:///Applications/Calculator.app", "FILE:///tmp/x.command", "javascript:alert(1)",
                     "ssh://host", "vnc://host", "smb://server/share", "someapp://do-something",
                     "https://", "https:///path", "not a url", "", "/Applications/Terminal.app"] {
            #expect(!SafeURL.isAllowedExternal(link), "\(link)")
        }
    }
}
