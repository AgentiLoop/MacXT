// The off-screen page: file panels, downloads and navigation.
// From CLEANROOM_II.md, section 4.10.
// Manual: none; the guest's WebBrowser and its protocol are MacXT's own.
import AppKit
import WebKit

extension WebPage {
    // MARK: Files

    func webView(_ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters, initiatedByFrame frame: WKFrameInfo,
                 completionHandler: @escaping @MainActor ([URL]?) -> Void) {
        answerFileRequest(nil)
        guard let ask = onFileRequest else { return completionHandler(nil) }
        fileAnswer = completionHandler
        ask()
    }

    func answerFileRequest(_ urls: [URL]?) {
        let answer = fileAnswer
        fileAnswer = nil
        answer?(urls)
    }

    /// The guest's answer to a file request: its name and contents, or nil for none.
    func provideFile(name: String, data: Data?) {
        guard fileAnswer != nil else { return }
        guard let data else { return answerFileRequest(nil) }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("MacXT-upload-\(UUID().uuidString)", isDirectory: true)
        let last = (name as NSString).lastPathComponent
        let file = folder.appendingPathComponent(last.isEmpty ? "file" : last)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try data.write(to: file)
            answerFileRequest([file])
        } catch {
            answerFileRequest(nil)
        }
    }

    // MARK: Downloads

    func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse) async -> WKNavigationResponsePolicy {
        navigationResponse.canShowMIMEType ? .allow : .download
    }

    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
        download.delegate = self
    }

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
        download.delegate = self
    }

    func download(_ download: WKDownload, decideDestinationUsing response: URLResponse, suggestedFilename: String) async -> URL? {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("MacXT-download-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent(suggestedFilename.isEmpty ? "download" : suggestedFilename)
        downloads[ObjectIdentifier(download)] = file
        onStatus?("Downloading \(file.lastPathComponent)…")
        return file
    }

    func downloadDidFinish(_ download: WKDownload) {
        guard let file = downloads.removeValue(forKey: ObjectIdentifier(download)) else { return }
        if let data = try? Data(contentsOf: file) { onDownload?(file.lastPathComponent, data) }
        try? FileManager.default.removeItem(at: file.deletingLastPathComponent())
    }

    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        if let file = downloads.removeValue(forKey: ObjectIdentifier(download)) {
            try? FileManager.default.removeItem(at: file.deletingLastPathComponent())
        }
        onStatus?("Download failed: \(error.localizedDescription)")
    }

    // MARK: Navigation

    /// Links that want a new window open in this one.
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        webView.load(navigationAction.request)
        return nil
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        onStatus?(error.localizedDescription)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        let failure = error as NSError
        if failure.code == NSURLErrorCancelled || failure.code == 102 { return }   // 102: frame load interrupted
        onStatus?(error.localizedDescription)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { onStatus?("") }
}
