// App mínima que ejecuta los tests dentro del simulador. La monta scripts/test-ios.sh; no forma parte de PDF Simple.
import Testing
import UIKit

/// iOS 27 cierra las apps que no usan escenas.
final class SceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options: UIScene.ConnectionOptions) {
        guard let scene = scene as? UIWindowScene else { return }
        window = UIWindow(windowScene: scene)
        window?.rootViewController = UIViewController()
        window?.makeKeyAndVisible()
    }
}

final class AppDelegate: UIResponder, UIApplicationDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        setvbuf(stdout, nil, _IOLBF, 0)
        guard let folder = Bundle.main.builtInPlugInsPath, dlopen(folder + "/PDFSimpleTests.xctest/PDFSimpleTests", RTLD_NOW) != nil else {
            print("No se han podido cargar los tests: \(String(cString: dlerror()))")
            exit(1)
        }
        Task { @MainActor in
            // La interfaz necesita una escena activa.
            while !application.connectedScenes.contains(where: { $0.activationState == .foregroundActive }) { try? await Task.sleep(for: .milliseconds(50)) }
            let status: CInt = await Testing.__swiftPMEntryPoint()
            print("RESULTADO \(status)")
            exit(status)
        }
        // Si un test se queda esperando para siempre, se nota.
        DispatchQueue.global().asyncAfter(deadline: .now() + 300) {
            print("Fatal: los tests no han terminado en 5 minutos")
            exit(2)
        }
        return true
    }

    func application(_ application: UIApplication, configurationForConnecting session: UISceneSession, options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        let configuration = UISceneConfiguration(name: nil, sessionRole: session.role)
        configuration.delegateClass = SceneDelegate.self
        return configuration
    }
}

UIApplicationMain(CommandLine.argc, CommandLine.unsafeArgv, nil, NSStringFromClass(AppDelegate.self))
