import UIKit
import UserNotifications

/// 알림에서 "복습 완료"를 누른 항목을 웹앱에 넘길 때까지 잠시 보관한다.
enum PendingDone {
    private static let key = "pendingDoneKeys"
    static func add(_ k: String) {
        var a = UserDefaults.standard.stringArray(forKey: key) ?? []
        if !a.contains(k) { a.append(k) }
        UserDefaults.standard.set(a, forKey: key)
    }
    static func drain() -> [String] {
        let a = UserDefaults.standard.stringArray(forKey: key) ?? []
        if !a.isEmpty { UserDefaults.standard.removeObject(forKey: key) }
        return a
    }
}

/// 화면을 들고 있는 ViewController 로 가는 통로 (알림 액션 처리용)
enum AppRoot {
    weak static var vc: ViewController?
}

@main
final class AppDelegate: UIResponder, UIApplicationDelegate, UNUserNotificationCenterDelegate {

    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {

        let center = UNUserNotificationCenter.current()
        center.delegate = self
        center.setNotificationCategories([
            UNNotificationCategory(
                identifier: "REVIEW",
                actions: [
                    UNNotificationAction(identifier: "DONE",   title: "복습 완료",    options: []),
                    UNNotificationAction(identifier: "SNOOZE", title: "10분 뒤 다시", options: []),
                ],
                intentIdentifiers: [],
                options: []
            )
        ])
        return true
    }

    func application(_ application: UIApplication,
                     configurationForConnecting session: UISceneSession,
                     options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        let cfg = UISceneConfiguration(name: "Default", sessionRole: session.role)
        cfg.delegateClass = SceneDelegate.self
        return cfg
    }

    // 앱이 열려 있을 때도 배너와 소리를 낸다.
    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                willPresent notification: UNNotification,
                                withCompletionHandler handler: @escaping (UNNotificationPresentationOptions) -> Void) {
        handler([.banner, .list, .sound])
    }

    // 알림을 탭하거나 액션 버튼을 눌렀을 때.
    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                didReceive response: UNNotificationResponse,
                                withCompletionHandler handler: @escaping () -> Void) {
        let req = response.notification.request
        switch response.actionIdentifier {
        case "SNOOZE":
            let c = UNMutableNotificationContent()
            c.title = req.content.title
            c.body  = req.content.body
            c.sound = .default
            c.categoryIdentifier = "REVIEW"
            let t = UNTimeIntervalNotificationTrigger(timeInterval: 600, repeats: false)
            center.add(UNNotificationRequest(identifier: req.identifier, content: c, trigger: t))
        case "DONE":
            PendingDone.add(req.identifier)
            AppRoot.vc?.flushPendingDone()
        default:
            break
        }
        handler()
    }
}
