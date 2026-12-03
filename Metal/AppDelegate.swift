//
//  AppDelegate.swift
//  Metal
//
//  Created by Mac on 27.06.2026.
//

import UIKit
import UserNotifications

@main
class AppDelegate: UIResponder, UIApplicationDelegate, UNUserNotificationCenterDelegate {

    private var pendingVibe: PulseVibe?
    private var lastNotificationDelivery: String?

    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        IntelligenceBackgroundAnalysis.shared.register()
        UNUserNotificationCenter.current().delegate = self
        YourVibeNotifications.shared.register()
        return true
    }

    func applicationDidReceiveMemoryWarning(_ application: UIApplication) {
        IntelligenceIndexer.shared.memoryWarning()
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler(notification.request.content.categoryIdentifier == YourVibeNotifications.category
            ? [.banner, .list, .sound] : [])
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        DispatchQueue.main.async { [weak self] in
            self?.receiveVibeInvitation(response)
            completionHandler()
        }
    }

    func receiveVibeInvitation(_ response: UNNotificationResponse) {
        guard response.actionIdentifier == UNNotificationDefaultActionIdentifier,
              let vibe = YourVibeNotifications.mode(for: response.notification.request.content) else { return }
        let key = response.notification.request.identifier + "|" + String(response.notification.date.timeIntervalSince1970)
        guard lastNotificationDelivery != key else { return }
        lastNotificationDelivery = key
        pendingVibe = vibe
        presentPendingVibe()
    }

    func presentPendingVibe() {
        guard let vibe = pendingVibe,
              let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
                .first(where: { $0.activationState == .foregroundActive }),
              let delegate = scene.delegate as? SceneDelegate,
              let controller = delegate.window?.rootViewController as? ViewController else { return }
        pendingVibe = nil
        controller.openYourVibe(vibe, autoplay: true)
    }

    // MARK: UISceneSession Lifecycle

    func application(_ application: UIApplication, configurationForConnecting connectingSceneSession: UISceneSession, options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        // Called when a new scene session is being created.
        // Use this method to select a configuration to create the new scene with.
        return UISceneConfiguration(name: "Default Configuration", sessionRole: connectingSceneSession.role)
    }
}
