import Foundation
import Testing
@testable import OutlineCore

@Suite struct OutlineLinkTests {
    /// The part of the text each link is clicked on, and where it leads.
    private func links(_ text: String) -> [String] {
        InlineMarkdown.spans(in: text).filter { $0.style == .link }.map {
            (text as NSString).substring(with: $0.content) + " > " + ($0.url?.absoluteString ?? "nil")
        }
    }

    @Test func findsAddressesOnTheirOwn() {
        #expect(links("See https://a.com/b?c=d#e.") == ["https://a.com/b?c=d#e > https://a.com/b?c=d#e"])
        #expect(links("(www.a.com/x), 🎉 HTTP://B.com!") == ["www.a.com/x > https://www.a.com/x", "HTTP://B.com > HTTP://B.com"])
        #expect(links("Mail:me+x@a.co.uk, ok") == ["me+x@a.co.uk > mailto:me+x@a.co.uk"])
        #expect(links("https://en.wikipedia.org/wiki/A_(b) (https://a.com/c)")
            == ["https://en.wikipedia.org/wiki/A_(b) > https://en.wikipedia.org/wiki/A_(b)", "https://a.com/c > https://a.com/c"])
    }

    @Test func leavesOtherTextAlone() {
        for text in ["notes.md", "a.com", "https://", "www.", "@fri", "a@b", "3.14/2", "`https://a.com`", "me@", "and/or"] {
            #expect(links(text).isEmpty, "\(text)")
        }
    }

    @Test func readsWrittenOutLinks() {
        #expect(links("[a b](https://x.com/A_(b)) c") == ["a b > https://x.com/A_(b)"])
        #expect(links("[a](x.com/p) [b](me@x.com) [c](things:///show?id=1)")
            == ["a > https://x.com/p", "b > mailto:me@x.com", "c > things:///show?id=1"])
        #expect(links("[https://a.com](https://b.com)") == ["https://a.com > https://b.com"])
        for address in ["#part", "/page", "file:///etc/hosts", "javascript:alert(1)", "word"] {
            #expect(links("[a](\(address))") == ["a > nil"], "\(address)")
        }
    }

    @Test func addressesAreLiteralButCanBeStyled() {
        #expect(InlineMarkdown.spans(in: "https://a.com/_b_/*c*/x").map(\.style) == [.link])
        #expect(InlineMarkdown.spans(in: "[t](https://a.com/_b_/x)").map(\.style) == [.link])
        #expect(OutlineTags.tags(in: "https://a.com/?#work #home").map(\.name) == ["home"])
        for (text, style) in [("**https://a.com**", InlineMarkdown.Style.bold), ("_https://a.com_", .italic), ("~~https://a.com~~", .strikethrough)] {
            #expect(Set(InlineMarkdown.spans(in: text).map(\.style)) == [style, .link], "\(text)")
            #expect(links(text) == ["https://a.com > https://a.com"])
        }
        #expect(InlineMarkdown.plainText("**Go** https://a.com/_b_ now") == "Go https://a.com/_b_ now")
    }

    @Test func makesALinkFromPastedAddress() {
        func link(_ address: String, _ title: String, in text: String) -> String? {
            OutlineLinks.link(to: address, titled: (text as NSString).range(of: title), in: text)
        }
        #expect(link("https://a.com\n", "brief", in: "🎉 the brief") == "[brief](https://a.com)")
        #expect(link("https://a.com/(b", "x", in: "x") == "[x](https://a.com/%28b)")
        #expect(link("https://a.com and more", "x", in: "x") == nil)
        #expect(link("hello", "x", in: "x") == nil)
        #expect(link("https://b.com", "https://a.com", in: "https://a.com") == nil)
        #expect(link("https://b.com", "old", in: "[old](https://a.com)") == nil)
        #expect(link("https://b.com", "x", in: "`x`") == nil)
        #expect(link("https://b.com", "a\nb", in: "a\nb") == nil)
    }
}
