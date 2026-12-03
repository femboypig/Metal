//
//  SceneDelegate.swift
//  Metal
//
//  Created by Mac on 27.06.2026.
//

import UIKit

class SceneDelegate: UIResponder, UIWindowSceneDelegate {

    var window: UIWindow?
    private var pendingWidgetURL: URL?


    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options connectionOptions: UIScene.ConnectionOptions) {
        // Use this method to optionally configure and attach the UIWindow `window` to the provided UIWindowScene `scene`.
        // If using a storyboard, the `window` property will automatically be initialized and attached to the scene.
        // This delegate does not imply the connecting scene or session are new (see `application:configurationForConnectingSceneSession` instead).
        guard let _ = (scene as? UIWindowScene) else { return }
        pendingWidgetURL = connectionOptions.urlContexts.first?.url
        if let response = connectionOptions.notificationResponse {
            (UIApplication.shared.delegate as? AppDelegate)?.receiveVibeInvitation(response)
        }
    }

    func sceneDidDisconnect(_ scene: UIScene) {
        (window?.rootViewController as? ViewController)?.updateIntelligenceActivity(sceneActive: false)
        // Called as the scene is being released by the system.
        // This occurs shortly after the scene enters the background, or when its session is discarded.
        // Release any resources associated with this scene that can be re-created the next time the scene connects.
        // The scene may re-connect later, as its session was not necessarily discarded (see `application:didDiscardSceneSessions` instead).
    }

    func sceneDidBecomeActive(_ scene: UIScene) {
        // Called when the scene has moved from an inactive state to an active state.
        // Use this method to restart any tasks that were paused (or not yet started) when the scene was inactive.
        if let controller = window?.rootViewController as? ViewController {
            controller.loadViewIfNeeded()
            controller.updateIntelligenceActivity(sceneActive: true)
            YourVibeNotifications.shared.update(for: controller)
        }
        schedulePendingWidgetURLHandling()
        DispatchQueue.main.async {
            (UIApplication.shared.delegate as? AppDelegate)?.presentPendingVibe()
        }
    }

    func scene(_ scene: UIScene, openURLContexts URLContexts: Set<UIOpenURLContext>) {
        guard let url = URLContexts.first?.url else { return }
        pendingWidgetURL = url
        schedulePendingWidgetURLHandling()
    }

    private func schedulePendingWidgetURLHandling() {
        DispatchQueue.main.async { [weak self] in
            self?.handlePendingWidgetURL()
        }
    }

    private func handlePendingWidgetURL() {
        guard let windowScene = window?.windowScene,
              windowScene.activationState == .foregroundActive,
              let url = pendingWidgetURL,
              url.scheme?.lowercased() == "metal",
              let viewController = window?.rootViewController as? ViewController else { return }

        viewController.loadViewIfNeeded()
        viewController.view.layoutIfNeeded()

        switch url.host?.lowercased() {
        case "play":
            pendingWidgetURL = nil
            guard let request = MetalWidgetBridge.request(from: url) else { return }
            viewController.playTrackFromWidget(request)
        case "library":
            pendingWidgetURL = nil
            viewController.libraryCollection = .all; viewController.activeFilter = .all
            viewController.searchBar.text = ""; viewController.filterTracks(); viewController.rebuildFiltersRow()
            viewController.setPlayerPresented(false)
            viewController.scheduleWidgetRecommendationsPublish()
        case "your-vibe", "daily-mix":
            pendingWidgetURL = nil
            let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            let mode = query.first(where: { $0.name == "mode" })?.value.flatMap(PulseVibe.init(rawValue:)) ?? .forYou
            let autoplay = query.contains { $0.name == "autoplay" && $0.value == "1" }
            viewController.openYourVibe(mode, autoplay: autoplay)
        default:
            pendingWidgetURL = nil
        }
    }

    func sceneWillResignActive(_ scene: UIScene) {
        (window?.rootViewController as? ViewController)?.updateIntelligenceActivity(sceneActive: false)
        // Called when the scene will move from an active state to an inactive state.
        // This may occur due to temporary interruptions (ex. an incoming phone call).
    }

    func sceneWillEnterForeground(_ scene: UIScene) {
        // Called as the scene transitions from the background to the foreground.
        // Use this method to undo the changes made on entering the background.
    }

    func sceneDidEnterBackground(_ scene: UIScene) {
        let application = UIApplication.shared
        var flush = UIBackgroundTaskIdentifier.invalid
        let finish = {
            guard flush != .invalid else { return }
            application.endBackgroundTask(flush)
            flush = .invalid
        }
        flush = application.beginBackgroundTask(withName: "Save playback state", expirationHandler: finish)
        LocalStateFiles.whenWritesFinish(finish)
        (UIApplication.shared.delegate as? AppDelegate)?.saveContext()
    }


}
