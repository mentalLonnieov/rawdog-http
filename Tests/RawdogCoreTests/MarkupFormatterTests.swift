import Foundation
import Testing
@testable import RawdogCore

@Suite("Formatting HTML and XML")
struct MarkupFormatterTests {
    private func lines(_ text: String, html: Bool = true) -> [String]? {
        MarkupFormatter.prettyPrint(text, html: html)?.components(separatedBy: "\n")
    }

    @Test("An nginx error page gets one element per line, text-only elements kept whole")
    func nginxErrorPage() {
        let body = """
        <html>
        <head><title>503 Service Temporarily Unavailable</title></head>
        <body>
        <center><h1>503 Service Temporarily Unavailable</h1></center>
        <hr><center>nginx</center>
        </body>
        </html>

        """
        #expect(lines(body) == [
            "<html>",
            "    <head>",
            "        <title>503 Service Temporarily Unavailable</title>",
            "    </head>",
            "    <body>",
            "        <center>",
            "            <h1>503 Service Temporarily Unavailable</h1>",
            "        </center>",
            "        <hr>",
            "        <center>nginx</center>",
            "    </body>",
            "</html>",
        ])
    }

    @Test("Void and self-closing elements don't open a level; a doctype and comments get their own line")
    func voidElements() {
        let body = #"<!DOCTYPE html><HTML><Head><meta charset="utf-8"><link rel="x" href="/a>b"/><!-- note --></head></html>"#
        #expect(lines(body) == [
            "<!DOCTYPE html>",
            "<HTML>",
            "    <Head>",
            #"        <meta charset="utf-8">"#,
            #"        <link rel="x" href="/a>b"/>"#,
            "        <!-- note -->",
            "    </head>",
            "</html>",
        ])
    }

    @Test("Script contents aren't parsed as tags and keep their own indentation; pre stays as sent")
    func rawText() {
        let body = """
        <body><script>
                if (a < b) { x = "</div>"; }
                  go();
            </script><pre>  keep
           this</pre></body>
        """
        #expect(lines(body) == [
            "<body>",
            "    <script>",
            #"        if (a < b) { x = "</div>"; }"#,
            "          go();",
            "    </script>",
            "    <pre>  keep",
            "   this</pre>",
            "</body>",
        ])
    }

    @Test func similarTagNameDoesNotEndRawText() {
        let markup = #"<script>const tag = "</script-like>";</SCRIPT ><div>after</div>"#
        #expect(lines(markup) == [
            "<script>",
            #"    const tag = "</script-like>";"#,
            "</SCRIPT >",
            "<div>after</div>",
        ])
    }

    @Test("Mixed content puts text and inline elements on their own lines")
    func mixedContent() {
        #expect(lines("<p>Hello <b>world</b>! 1 < 2</p>") == [
            "<p>",
            "    Hello",
            "    <b>world</b>",
            "    ! 1 < 2",
            "</p>",
        ])
    }

    @Test("List items and table cells without end tags close each other")
    func implicitEndTags() {
        #expect(lines("<ul><li>a<li>b</ul><table><tr><td>1<td>2<tr><td>3</table>") == [
            "<ul>",
            "    <li>",
            "        a",
            "    <li>",
            "        b",
            "</ul>",
            "<table>",
            "    <tr>",
            "        <td>",
            "            1",
            "        <td>",
            "            2",
            "    <tr>",
            "        <td>",
            "            3",
            "</table>",
        ])
    }

    @Test("XML keeps the declaration, CDATA and case-sensitive names")
    func xml() {
        let body = #"<?xml version="1.0"?><Envelope><Body><Fault code="1"/><Msg><![CDATA[<raw>]]></Msg><msg>x</msg></Body></Envelope>"#
        #expect(lines(body, html: false) == [
            #"<?xml version="1.0"?>"#,
            "<Envelope>",
            "    <Body>",
            #"        <Fault code="1"/>"#,
            "        <Msg>",
            "            <![CDATA[<raw>]]>",
            "        </Msg>",
            "        <msg>x</msg>",
            "    </Body>",
            "</Envelope>",
        ])
    }

    @Test("Text that isn't markup is left alone")
    func notMarkup() {
        #expect(MarkupFormatter.prettyPrint("Service Unavailable", html: true) == nil)
        #expect(MarkupFormatter.prettyPrint("<<<>>>", html: true) == nil)
    }

    @Test("HTML and XML sent as plain text are recognised by their first tag")
    func sniffing() {
        func type(_ body: String, _ contentType: String = "text/plain") -> ResponseContentType {
            HTTPResponse(headers: [KeyValuePair(key: "Content-Type", value: contentType)], bodyData: Data(body.utf8))
                .detectedContentType
        }
        #expect(type("<!DOCTYPE html><p>x</p>") == .html)
        #expect(type("\n<html><body>x</body></html>\n") == .html)
        #expect(type(#"<?xml version="1.0"?><a/>"#) == .xml)
        #expect(type("<b>just a tag</b>") == .text)
        #expect(type("<a/>", "application/soap+xml") == .xml)
    }
}
