import Foundation
import Testing
@testable import CrowsnestUI

@Suite("ANSI Log Parser")
struct ANSIParserTests {
    @Test func stripsANSIEscapeSequences() {
        let raw = "\u{1B}[31mERROR\u{1B}[0m: connection refused (\u{1B}[1;33mretry\u{1B}[0m)"
        #expect(ANSIParser.strip(raw) == "ERROR: connection refused (retry)")
    }

    @Test func rendersAttributedTextAndHighlightsMatches() {
        let raw = "[api-1] \u{1B}[32mOK\u{1B}[0m request handled"
        let rendered = ANSIParser.render(raw, highlightQuery: "handled", useRegex: false, colorizePodPrefixes: true)
        #expect(rendered.string == "[api-1] OK request handled")
        let matchRange = (rendered.string as NSString).range(of: "handled")
        let bg = rendered.attribute(.backgroundColor, at: matchRange.location, effectiveRange: nil)
        #expect(bg != nil)
    }
}
