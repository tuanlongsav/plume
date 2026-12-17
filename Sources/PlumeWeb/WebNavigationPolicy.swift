import Foundation
import PlumeCore
import WebKit

/// Shared navigation, response and media-capture policy for both the main
/// `WebViewController` and `PopupWindowController`.
public enum WebNavigationPolicy {
    public enum ActionDecision: Equatable {
        case allow
        /// Main-frame attachment CDN load: allow so `decidePolicyFor
        /// navigationResponse` can turn it into a download, and tag the nav so
        /// a redirect off the CDN to something renderable cannot overwrite the
        /// live page.
        case allowAttachment
        case download
        case openExternalAndCancel(URL)
    }

    public enum ResponseDecision: Equatable {
        case allow
        case download
        /// A tagged attachment fetch redirected somewhere renderable — hand it
        /// to the browser instead of committing over the live inbox.
        case openExternalAndCancel(URL)
    }

    /// Classify a navigation action. Pure so unit tests can exercise every
    /// branch without constructing a `WKNavigationAction`.
    public static func actionDecision(url: URL?,
                                      isMainFrame: Bool,
                                      isLinkActivated: Bool,
                                      shouldPerformDownload: Bool) -> ActionDecision {
        if shouldPerformDownload { return .download }
        guard let url else { return .allow }

        if Plume.isAttachmentHost(url) {
            return isMainFrame ? .allowAttachment : .allow
        }

        if Plume.isInternal(url) { return .allow }

        // User-clicked outbound links (and non-web schemes) never load over the
        // Messenger page.
        if isLinkActivated {
            return .openExternalAndCancel(url)
        }

        // Non-linkActivated main-frame navigation (e.g. an HTTP redirect or a
        // script-driven location change) to an external http(s) site or link
        // shim must not hijack the inbox; keep non-web schemes (`about:blank`
        // for call windows, `blob:`, `data:`) allowed.
        if isMainFrame, isWebScheme(url) {
            return .openExternalAndCancel(url)
        }

        return .allow
    }

    public static func actionDecision(for navigationAction: WKNavigationAction) -> ActionDecision {
        actionDecision(
            url: navigationAction.request.url,
            isMainFrame: navigationAction.targetFrame?.isMainFrame == true,
            isLinkActivated: navigationAction.navigationType == .linkActivated,
            shouldPerformDownload: navigationAction.shouldPerformDownload
        )
    }

    /// Classify a navigation response.
    public static func responseDecision(url: URL?,
                                        isForMainFrame: Bool,
                                        canShowMIMEType: Bool,
                                        contentDisposition: String?,
                                        wasPendingAttachment: Bool) -> ResponseDecision {
        guard let url else { return .allow }
        // Compare the disposition *type* (the token before ';'), per RFC 6266 —
        // a filename like `inline; filename="q-attachment.pdf"` must not be
        // treated as an attachment.
        let dispositionType = (contentDisposition ?? "")
            .split(separator: ";").first?
            .trimmingCharacters(in: .whitespaces).lowercased() ?? ""
        if dispositionType == "attachment"
            || (!canShowMIMEType && isForMainFrame)
            || (Plume.isAttachmentHost(url) && isForMainFrame) {
            return .download
        }
        if wasPendingAttachment {
            return .openExternalAndCancel(url)
        }
        return .allow
    }

    public static func responseDecision(for navigationResponse: WKNavigationResponse,
                                        wasPendingAttachment: Bool) -> ResponseDecision {
        let http = navigationResponse.response as? HTTPURLResponse
        return responseDecision(
            url: navigationResponse.response.url,
            isForMainFrame: navigationResponse.isForMainFrame,
            canShowMIMEType: navigationResponse.canShowMIMEType,
            contentDisposition: http?.value(forHTTPHeaderField: "Content-Disposition"),
            wasPendingAttachment: wasPendingAttachment
        )
    }

    /// Silent camera/mic only when both the top-level origin and the requesting
    /// frame are call surfaces (`Plume.callHosts`).
    public static func mediaCapturePermission(originHost: String,
                                              frameHost: String) -> WKPermissionDecision {
        Plume.shouldAutoGrantCapture(originHost: originHost, frameHost: frameHost)
            ? .grant : .prompt
    }

    private static func isWebScheme(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased() else { return false }
        return scheme == "http" || scheme == "https"
    }
}
