import UIKit
import WebKit
import UserNotifications

/// 번들 안의 web/ 폴더를 appres:// 로 서빙한다.
/// file:// 대신 커스텀 스킴을 쓰는 이유: file:// 은 origin 이 null 이라
/// localStorage 가 앱을 껐다 켜면 날아간다. 커스텀 스킴은 제대로 된 origin 을 갖는다.
final class BundleSchemeHandler: NSObject, WKURLSchemeHandler {

    private static let mimes: [String: String] = [
        "html": "text/html; charset=utf-8",
        "js":   "text/javascript; charset=utf-8",
        "css":  "text/css; charset=utf-8",
        "json": "application/json; charset=utf-8",
        "webmanifest": "application/manifest+json; charset=utf-8",
        "png":  "image/png",
        "svg":  "image/svg+xml",
        "ico":  "image/x-icon",
    ]

    func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
        guard let url = task.request.url else { return }
        var name = (url.path as NSString).lastPathComponent
        if name.isEmpty { name = "index.html" }

        guard
            let base = Bundle.main.url(forResource: "web", withExtension: nil),
            case let fileURL = base.appendingPathComponent(name),
            let data = try? Data(contentsOf: fileURL)
        else {
            task.didFailWithError(NSError(domain: "appres", code: 404,
                userInfo: [NSLocalizedDescriptionKey: "not found: \(name)"]))
            return
        }

        let mime = Self.mimes[fileURL.pathExtension.lowercased()] ?? "application/octet-stream"
        let resp = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                                   headerFields: ["Content-Type": mime,
                                                  "Content-Length": "\(data.count)",
                                                  "Cache-Control": "no-cache"])!
        task.didReceive(resp)
        task.didReceive(data)
        task.didFinish()
    }

    func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) {}
}

final class ViewController: UIViewController, WKScriptMessageHandler, WKNavigationDelegate {

    private var webView: WKWebView!
    private let bg = UIColor(red: 0.059, green: 0.067, blue: 0.082, alpha: 1)

    override var preferredStatusBarStyle: UIStatusBarStyle { .lightContent }

    override func viewDidLoad() {
        super.viewDidLoad()
        AppRoot.vc = self
        view.backgroundColor = bg

        let ucc = WKUserContentController()
        ucc.add(self, name: "n1471")
        ucc.addUserScript(WKUserScript(source: "window.__NATIVE__ = true;",
                                       injectionTime: .atDocumentStart, forMainFrameOnly: true))

        let cfg = WKWebViewConfiguration()
        cfg.userContentController = ucc
        cfg.websiteDataStore = .default()
        cfg.allowsInlineMediaPlayback = true
        cfg.mediaTypesRequiringUserActionForPlayback = []
        cfg.setURLSchemeHandler(BundleSchemeHandler(), forURLScheme: "appres")

        webView = WKWebView(frame: view.bounds, configuration: cfg)
        webView.navigationDelegate = self
        webView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        webView.isOpaque = false
        webView.backgroundColor = bg
        webView.scrollView.backgroundColor = bg
        webView.scrollView.contentInsetAdjustmentBehavior = .always
        webView.scrollView.bounces = true
        webView.allowsLinkPreview = false
        view.addSubview(webView)

        webView.load(URLRequest(url: URL(string: "appres://study1471/index.html")!))

        NotificationCenter.default.addObserver(self, selector: #selector(didBecomeActive),
            name: UIApplication.didBecomeActiveNotification, object: nil)
    }

    @objc private func didBecomeActive() {
        AlarmEngine.shared.stopRinging()
        flushPendingDone()
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        flushPendingDone()
        // 첫 실행이면 알림 권한을 물어본다.
        UNUserNotificationCenter.current().getNotificationSettings { s in
            guard s.authorizationStatus == .notDetermined else { return }
            UNUserNotificationCenter.current()
                .requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
        }
    }

    /// 알림에서 "복습 완료"를 누른 항목을 웹앱에 전달한다.
    func flushPendingDone() {
        let keys = PendingDone.drain()
        guard !keys.isEmpty, let webView else { return }
        guard let data = try? JSONSerialization.data(withJSONObject: keys),
              let json = String(data: data, encoding: .utf8) else { return }
        webView.evaluateJavaScript("window.__nativeDone && window.__nativeDone(\(json));")
    }

    // MARK: - JS → Swift

    func userContentController(_ c: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any],
              let type = body["type"] as? String else { return }

        switch type {
        case "auth":
            UNUserNotificationCenter.current()
                .requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }

        case "schedule":
            let items = body["items"] as? [[String: Any]] ?? []
            AlarmEngine.shared.setLoud(body["loud"] as? Bool ?? false)
            AlarmEngine.shared.update(items.compactMap {
                guard let at = $0["at"] as? Double else { return nil }
                return AlarmEngine.Item(at: Date(timeIntervalSince1970: at),
                                        sound: $0["sound"] as? String,
                                        speak: $0["speak"] as? String)
            })
            schedule(items)

        case "preview":
            AlarmEngine.shared.playPreview(body["sound"] as? String,
                                           speak: body["speak"] as? String)

        default:
            break
        }
    }

    /// 웹앱이 보내온 목록으로 예약 알림을 통째로 다시 깐다.
    /// iOS 는 앱당 대기 중인 로컬 알림을 64개까지만 허용하므로 가까운 순으로 자른다.
    private func schedule(_ items: [[String: Any]]) {
        let center = UNUserNotificationCenter.current()
        center.removeAllPendingNotificationRequests()

        let now = Date().timeIntervalSince1970
        let planned = items.compactMap { it -> (String, String, String, TimeInterval, String?)? in
            guard let id = it["id"] as? String,
                  let at = it["at"] as? Double, at > now + 1 else { return nil }
            return (id, it["title"] as? String ?? "복습 시간",
                        it["body"]  as? String ?? "", at, it["sound"] as? String)
        }
        .sorted { $0.3 < $1.3 }
        .prefix(60)

        for (id, title, body, at, sound) in planned {
            let c = UNMutableNotificationContent()
            c.title = title
            c.body  = body
            if let n = sound, AlarmEngine.sounds.contains(n) {
                c.sound = UNNotificationSound(named: UNNotificationSoundName("\(n).caf"))
            } else {
                c.sound = .default
            }
            c.categoryIdentifier = "REVIEW"
            c.interruptionLevel = .timeSensitive   // 집중 모드를 뚫는다

            let comps = Calendar.current.dateComponents(
                [.year, .month, .day, .hour, .minute],
                from: Date(timeIntervalSince1970: at))
            let trigger = UNCalendarNotificationTrigger(dateMatching: comps, repeats: false)
            center.add(UNNotificationRequest(identifier: id, content: c, trigger: trigger))
        }

        // 실제로 몇 건이 예약됐는지 웹앱에 돌려준다 (메뉴에 표시).
        center.getPendingNotificationRequests { reqs in
            DispatchQueue.main.async { [weak self] in
                self?.webView?.evaluateJavaScript(
                    "window.__nativePending && window.__nativePending(\(reqs.count));")
            }
        }
    }
}
