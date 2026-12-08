import Foundation

/// Where GranularCore finds its Metal kernels and color stocks.
///
/// In Granular itself and in `granular-cli` they come from the app's or the
/// package's resource bundle. A host such as the Premiere Pro and After
/// Effects effect runs inside another app, so `Bundle.main` is that app and
/// the package's bundle isn't beside it: the host sets `bundle` to its copy
/// of Granular_GranularCore.bundle before making a renderer.
public enum GranularResources {
    nonisolated(unsafe) public static var bundle: Bundle?

    static func url(forResource name: String, withExtension ext: String, subdirectory: String? = nil) -> URL? {
        if let bundle {
            return bundle.url(forResource: name, withExtension: ext, subdirectory: subdirectory)
        }
        return Bundle.main.url(forResource: name, withExtension: ext, subdirectory: subdirectory)
            ?? Bundle.module.url(forResource: name, withExtension: ext, subdirectory: subdirectory)
    }
}

/// The recipes saved in Granular, read from its preferences: the sandboxed
/// app's container first, then an unsandboxed development build's own domain.
public enum GranularPreferences {
    public static let domain = "com.danielmccullum.Granular"

    public static func savedRecipes() -> (recipes: [FilmRecipe], selectedID: String?) {
        let containerPlist = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Containers/\(domain)/Data/Library/Preferences/\(domain).plist")
        var values: [String: Any] = [:]
        if let data = try? Data(contentsOf: containerPlist),
           let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] {
            values = plist
        } else if let defaults = UserDefaults(suiteName: domain) {
            values = defaults.dictionaryRepresentation()
        }
        let recipes = (values[RecipeKey.saved] as? Data)
            .flatMap { try? JSONDecoder().decode([FilmRecipe].self, from: $0) } ?? []
        return (recipes, values[RecipeKey.selectedID] as? String)
    }
}
