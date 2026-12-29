import ApelinCore
import ApelinProtocol
import Foundation

/// Copies the app's bundled models.dev snapshot into the shared data folder at
/// launch so workers can read it. An existing newer snapshot is kept.
enum ModelCatalogSeed {
    private static let maximumBytes = 16 * 1024 * 1024

    static func installBundled() {
        guard let file = Bundle.main.url(forResource: "models.dev", withExtension: "json"),
              let data = try? Data(contentsOf: file), !data.isEmpty, data.count <= maximumBytes
        else { return }
        _ = try? ModelSnapshot.install(data, in: DataFolder.app.root)
    }
}
