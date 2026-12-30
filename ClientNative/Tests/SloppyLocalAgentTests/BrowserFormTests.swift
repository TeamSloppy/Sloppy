import Foundation
import WebKit
import Testing
@testable import SloppyLocalAgent

@MainActor
struct BrowserFormTests {
    private func fixture() async throws -> (WKWebView, LocalBrowserDocument, URL) {
        let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 420, height: 790))
        let page = try #require(URL(string: "https://example.test/request"))
        view.loadHTMLString("""
            <!doctype html>
            <meta name="viewport" content="width=device-width">
            <h1>Request a visit</h1>
            <form onsubmit="event.preventDefault();window.sent++">
            <label>Name <input name="name" required></label><p></p>
            <label>City <select><option>Paris</option><option>Tokyo</option></select></label>
            <label>Morning <input type="checkbox"></label><p></p>
            <label>Notes <textarea>private default</textarea></label>
            <label>Password <input type="password" value="never expose"></label>
            <input autocomplete="one-time-code" value="129302">
            <input hidden value="hidden data"><input type="hidden" name="token" value="private token">
            <button type="submit">Send application</button>
            </form>
            <script>window.sent=0; window.changed=0; document.addEventListener("input",()=>window.changed++)</script>
            """, baseURL: page)
        for _ in 0..<120 {
            if !view.isLoading && view.url == page { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        try #require(view.url == page)
        return (view, LocalBrowserDocument(webView: view), page)
    }

    private func snapshot(_ doc: LocalBrowserDocument, _ url: URL) async throws -> [String: LocalValue] {
        let value = try await doc.run(.init(name: "browser.read", arguments: [:]), expectedURL: url) { _ in false }
        let text = String(decoding: try JSONEncoder().encode(value), as: UTF8.self)
        for secret in ["never expose", "private default", "129302", "private token", "hidden data"] {
            #expect(!text.contains(secret))
        }
        var result: [String: LocalValue] = [:]
        for item in try #require(value.asObject?["controls"]?.asArray) {
            let input = try #require(item.asObject)
            let label = try #require(input["label"]?.asString)
            if input["manual"]?.asBool == true { continue }
            result[label] = input["ref"]
        }
        return result
    }

    @Test
    func reviewFillReadAndConfirmSubmit() async throws {
        let (page, doc, url) = try await fixture()
        let controls = try await snapshot(doc, url)
        #expect(controls["Password"] == nil)
        let fields = try ["Name": "Aya", "City": "Tokyo", "Morning": "true", "Notes": "Not a script: ' + 3"].map {
            LocalValue.object(["ref": try #require(controls[$0.key]), "value": .string($0.value)])
        }
        let call = LocalDeviceCall(name: "browser.fill", arguments: ["fields": .array(fields)])
        do {
            _ = try await doc.run(call, expectedURL: url) { _ in false }
            Issue.record("Denied fill ran")
        } catch { #expect(error as? LocalToolError == .denied) }
        let count = try await page.evaluateJavaScript("window.changed") as? Int
        #expect(count == 0)
        let result = try await doc.run(call, expectedURL: url) { request in
            request.title.contains("example.test") && request.detail.contains("Tokyo") && !request.detail.contains("private default")
        }
        #expect(result.asObject?["filled"]?.asNumber == 4)
        let state = try await page.evaluateJavaScript("""
            [document.querySelector("input").value,document.querySelector("select").value,
             String(document.querySelector("input[type=checkbox]").checked),document.querySelector("textarea").value,
             String(window.changed),String(window.sent)]
            """) as? [String]
        #expect(state == ["Aya","Tokyo","true","Not a script: ' + 3","4","0"])
        let fresh = try await snapshot(doc, url)
        let click = LocalDeviceCall(name: "browser.click", arguments: ["ref": try #require(fresh["Send application"])])
        do {
            _ = try await doc.run(click, expectedURL: url) { _ in false }
            Issue.record("Submitted after denial")
        } catch { #expect(error as? LocalToolError == .denied) }
        let before = try await page.evaluateJavaScript("window.sent") as? Int
        #expect(before == 0)
        _ = try await doc.run(click, expectedURL: url) { $0.detail.contains("Send application") }
        let after = try await page.evaluateJavaScript("window.sent") as? Int
        #expect(after == 1)
    }

    @Test
    func staleReferencesAndChangedFieldsFailClosed() async throws {
        let (page, doc, url) = try await fixture()
        let controls = try await snapshot(doc, url)
        let original = try #require(controls["Name"])
        _ = try await page.evaluateJavaScript("document.querySelector('input').type='password'")
        do {
            _ = try await doc.run(.init(name: "browser.type", arguments: ["ref": original, "text": .string("No")]),
                                  expectedURL: url) { _ in true }
            Issue.record("Stale field was used")
        } catch { #expect(error as? LocalToolError == .changed) }
        let count = try await page.evaluateJavaScript("window.changed") as? Int
        #expect(count == 0)
    }
}
