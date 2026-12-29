import ApelinCore
import ApelinProtocol
import UIKit

/// Not `@main`: `main.swift` clears saved scenes before `UIApplicationMain`.
final class AppDelegate: UIResponder, UIApplicationDelegate {
    @objc dynamic func application(_ application: UIApplication, didFinishLaunchingWithOptions _: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        ExecutableWatch.start {
            let alert = UIAlertController(title: String(localized: "Apelin Updated or Removed"), message: String(localized: "Quit to apply the change, or keep using this version for now."), preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: String(localized: "Later"), style: .cancel))
            alert.addAction(UIAlertAction(title: String(localized: "Quit"), style: .destructive) { _ in QuietExit.run() })
            Self.presentWhenActive(alert, in: application)
        }
        // Recover container data before anything reads DataFolder.app.
        let recovered = DataFolder.container.flatMap { ContainerDataFolder.recover(from: $0, into: .app) }
        AppJournal.start()
        recovered.map(AppJournal.note)
        ModelCatalogSeed.installBundled()
        NetworkAccess.start()
        EnabledModels.forgetRetiredProviders()
        EnabledModels.startSyncing(dataRoot: DataFolder.app.root)
        ConversationNotices.start()
        ConsoleLaunch.start()
        // The chat channels answer in the app's own language, which the host
        // cannot read for itself: told at launch, and again when the channel's
        // page opens. The host may still be starting, hence the retries.
        Task { await ChannelLanguage.pushWeChatIfChanged(retries: 5) }
        return true
    }

    @objc dynamic func applicationWillTerminate(_: UIApplication) {
        ChatWidgetPublisher.endActivitiesForQuit()
    }

    @objc dynamic func application(_: UIApplication, configurationForConnecting session: UISceneSession, options _: UIScene.ConnectionOptions) -> UISceneConfiguration {
        let configuration = UISceneConfiguration(name: nil, sessionRole: session.role)
        configuration.delegateClass = SceneDelegate.self
        return configuration
    }

    /// Presents once a scene is active, deferring via `didActivateNotification` if fired at launch or in background.
    @objc private dynamic static func presentWhenActive(_ alert: UIAlertController, in application: UIApplication) {
        guard let scene = application.connectedScenes.first(where: { $0.activationState == .foregroundActive }) as? UIWindowScene else {
            var observer: NSObjectProtocol?
            observer = NotificationCenter.default.addObserver(forName: UIScene.didActivateNotification, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated {
                    observer.map(NotificationCenter.default.removeObserver)
                    presentWhenActive(alert, in: application)
                }
            }
            return
        }
        scene.keyWindow?.rootViewController?.topmostPresented.present(alert, animated: true)
    }
}

final class SceneDelegate: UIResponder, UIWindowSceneDelegate {
    @objc dynamic var window: UIWindow?

    @objc dynamic func scene(_ scene: UIScene, willConnectTo _: UISceneSession, options connectionOptions: UIScene.ConnectionOptions) {
        guard let scene = scene as? UIWindowScene else { return }
        let window = UIWindow(windowScene: scene)
        window.tintColor = AppAccent.windowTint
        window.rootViewController = RootInterfaceController()
        window.makeKeyAndVisible()
        self.window = window
        // Keep the file grants and queue attachments before normal launch restoration can run.
        openURLs(connectionOptions.urlContexts, in: scene)
    }

    @objc dynamic func scene(_ scene: UIScene, openURLContexts contexts: Set<UIOpenURLContext>) {
        guard let scene = scene as? UIWindowScene else { return }
        openURLs(contexts, in: scene)
    }

    @objc private dynamic func openURLs(_ contexts: Set<UIOpenURLContext>, in scene: UIWindowScene) {
        let batch = ExternalOpenBatch(contexts.map(\.url))
        for url in batch.links { ApelinLinkRouter.open(url, in: scene) }
        for url in batch.transfers {
            // Give the scene a chance to connect before presenting the import sheet.
            DispatchQueue.main.async { TransferOpener.open(url, in: scene) }
        }
        (window?.rootViewController as? RootInterfaceController)?.attachExternalFiles(batch.attachments)
    }
}

@MainActor
enum ApelinLinkRouter {
    @discardableResult
    static func open(_ url: URL, in scene: UIWindowScene?) -> Bool {
        guard let link = ApelinLink(url: url) else { return false }
        let scenes = ([scene] + UIApplication.shared.connectedScenes.map { $0 as? UIWindowScene }).compactMap(\.self)
        scenes.lazy.flatMap(\.windows).compactMap { $0.rootViewController as? RootInterfaceController }.first?.open(link)
        return true
    }
}
