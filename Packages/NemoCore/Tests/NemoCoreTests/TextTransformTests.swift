import Testing
@testable import NemoCore

@Suite("TextTransform")
struct TextTransformTests {
    @Test func json() {
        #expect(TextTransform.jsonPretty.apply(#"{"b":1,"a":[1,2]}"#) == "{\n  \"a\" : [\n    1,\n    2\n  ],\n  \"b\" : 1\n}")
        #expect(TextTransform.jsonMinify.apply("{\n \"a\" : \"x/y\"\n}") == #"{"a":"x/y"}"#)
        #expect(TextTransform.jsonPretty.apply("not json") == nil)
        #expect(TextTransform.jsonMinify.apply("  ") == nil)
    }

    @Test func base64() {
        #expect(TextTransform.base64Encode.apply("hello world") == "aGVsbG8gd29ybGQ=")
        #expect(TextTransform.base64Decode.apply("aGVsbG8gd29ybGQ=") == "hello world")
        #expect(TextTransform.base64Decode.apply("aGVsbG8gd29ybGQ") == "hello world")
        #expect(TextTransform.base64Decode.apply("PDw_Pz4-") == "<<??>>")
        #expect(TextTransform.base64Decode.apply("%%%") == nil)
    }

    @Test func url() {
        #expect(TextTransform.urlEncode.apply("a b&c=d/é") == "a%20b%26c%3Dd%2F%C3%A9")
        #expect(TextTransform.urlDecode.apply("a%20b+c%26") == "a b c&")
        #expect(TextTransform.urlDecode.apply("plain") == nil)
    }

    @Test func cases() {
        let input = "parseHTTPResponse body_text"
        #expect(TextTransform.words(in: "parseHTTPResponse") == ["parse", "HTTP", "Response"])
        #expect(TextTransform.camelCase.apply(input) == "parseHttpResponseBodyText")
        #expect(TextTransform.pascalCase.apply("hello world") == "HelloWorld")
        #expect(TextTransform.snakeCase.apply(input) == "parse_http_response_body_text")
        #expect(TextTransform.kebabCase.apply("Hello World 2") == "hello-world-2")
        #expect(TextTransform.constantCase.apply("max-retry count") == "MAX_RETRY_COUNT")
        #expect(TextTransform.titleCase.apply("the QUICK fox\nsecond line") == "The Quick Fox\nSecond Line")
        #expect(TextTransform.uppercase.apply("abc") == "ABC")
    }

    @Test func lines() {
        #expect(TextTransform.sortLines.apply("b\na10\na2") == "a2\na10\nb")
        #expect(TextTransform.uniqueLines.apply("a\nb\na") == "a\nb")
        #expect(TextTransform.reverseLines.apply("1\n2\n3") == "3\n2\n1")
        #expect(TextTransform.trimWhitespace.apply("  a  \n  b \n") == "a\nb")
        #expect(TextTransform.countCharacters.apply("hi there\nyou") == "12 characters · 3 words · 2 lines · 12 bytes")
    }
}
