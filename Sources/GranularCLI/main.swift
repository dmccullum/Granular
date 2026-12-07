import Foundation
import GranularCore
import UniformTypeIdentifiers

// granular-cli: develops photos and movies with a Granular recipe from the
// command line. Outputs are printed to standard output, one path per line;
// progress and errors go to standard error.

let usage = """
USAGE: granular-cli [options] <file or folder>...

Develops photos (JPEG, HEIC, PNG, TIFF, WebP, AVIF) and movies (MOV, MP4, M4V).
A folder means the supported files directly inside it.

OPTIONS:
  -r, --recipe <name|file>  A built-in or saved recipe's name, or a .granularrecipe
                            file. Defaults to the recipe selected in Granular.
  -o, --output <folder>     Where outputs go. Defaults to each source's folder.
  -n, --name <template>     Output name: {name}, {recipe}, {date}, {counter}.
                            Defaults to "\(OutputNaming.defaultTemplate)".
  -f, --format <format>     Photo format: jpeg, heic, png or tiff. Defaults to the
                            source's own. Movies keep their container.
  -q, --quality <0-1>       JPEG and HEIC quality. Defaults to 0.94.
      --resize <pixels>     Scale down to this long edge.
      --keep-location       Keep GPS location metadata.
      --list-recipes        Print the recipes available, then exit.
  -h, --help                Print this help.
"""

struct Failure: LocalizedError, CustomStringConvertible {
    var errorDescription: String? { description }
    let description: String
    init(_ description: String) { self.description = description }
}

func printError(_ message: String) {
    FileHandle.standardError.write(Data((message + "\n").utf8))
}

// MARK: Recipes

/// Saved recipes from Granular's preferences: the sandboxed app's container
/// first, then an unsandboxed development build's own domain.
func savedRecipes() -> (recipes: [FilmRecipe], selectedID: String?) {
    let domain = "com.danielmccullum.Granular"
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

func resolveRecipe(_ argument: String?) throws -> FilmRecipe {
    let saved = savedRecipes()
    let all = FilmRecipe.builtIns + saved.recipes
    guard let argument else {
        return all.first { $0.id == saved.selectedID } ?? FilmRecipe.builtIns[0]
    }
    let fileURL = URL(fileURLWithPath: (argument as NSString).expandingTildeInPath)
    if RecipeFile.isRecipeFile(fileURL) || FileManager.default.fileExists(atPath: fileURL.path) {
        let data = try Data(contentsOf: fileURL)
        return try RecipeFile.decode(data, fallbackName: fileURL.deletingPathExtension().lastPathComponent).recipe
    }
    if let match = all.first(where: { $0.name.compare(argument, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame })
        ?? all.first(where: { $0.id == argument }) {
        return match
    }
    throw Failure("No recipe named “\(argument)”. Try --list-recipes.")
}

// MARK: Files

let imageTypes: [UTType] = [.jpeg, .heic, .png, .tiff, .webP, UTType("public.avif")].compactMap(\.self)

func isImage(_ url: URL) -> Bool {
    UTType(filenameExtension: url.pathExtension.lowercased()).map(imageTypes.contains) ?? false
}

func sources(from paths: [String]) throws -> [URL] {
    var urls: [URL] = []
    for path in paths {
        let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath).standardizedFileURL
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else {
            throw Failure("\(path): no such file or folder.")
        }
        if isDirectory.boolValue {
            let contents = try FileManager.default.contentsOfDirectory(
                at: url, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]
            )
            urls += contents
                .filter { isImage($0) || VideoProcessor.isSupportedVideo($0) }
                .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        } else if isImage(url) || VideoProcessor.isSupportedVideo(url) {
            urls.append(url)
        } else {
            throw Failure("\(path): not a supported photo or movie.")
        }
    }
    return urls
}

// MARK: Arguments

struct Arguments {
    var recipe: String?
    var output: String?
    var options = OutputOptions()
    var paths: [String] = []
    var listRecipes = false
}

func parse(_ arguments: [String]) throws -> Arguments? {
    var parsed = Arguments()
    var remaining = arguments[...]
    func value(for flag: String) throws -> String {
        guard let next = remaining.popFirst() else { throw Failure("\(flag) needs a value.") }
        return next
    }
    while let argument = remaining.popFirst() {
        switch argument {
        case "-h", "--help":
            return nil
        case "-r", "--recipe":
            parsed.recipe = try value(for: argument)
        case "-o", "--output":
            parsed.output = try value(for: argument)
        case "-n", "--name":
            parsed.options.filenameTemplate = try value(for: argument)
        case "-f", "--format":
            let name = try value(for: argument).lowercased()
            guard let format = ["jpeg": OutputFormat.jpeg, "jpg": .jpeg, "heic": .heic, "png": .png,
                                "tiff": .tiff, "tif": .tiff][name] else {
                throw Failure("--format must be jpeg, heic, png or tiff.")
            }
            parsed.options.format = format
        case "-q", "--quality":
            guard let quality = Double(try value(for: argument)), (0 ... 1).contains(quality) else {
                throw Failure("--quality must be a number from 0 to 1.")
            }
            parsed.options.compressionQuality = quality
        case "--resize":
            guard let pixels = Int(try value(for: argument)), pixels > 0 else {
                throw Failure("--resize must be a whole number of pixels.")
            }
            parsed.options.resizeLongEdge = pixels
        case "--keep-location":
            parsed.options.stripLocationMetadata = false
        case "--list-recipes":
            parsed.listRecipes = true
        case "--":
            parsed.paths += remaining
            remaining = []
        default:
            if argument.hasPrefix("-"), argument.count > 1 {
                throw Failure("Unknown option \(argument).")
            }
            parsed.paths.append(argument)
        }
    }
    return parsed
}

// MARK: Running

func run() async -> Int32 {
    let arguments: Arguments
    do {
        guard let parsed = try parse(Array(CommandLine.arguments.dropFirst())) else {
            print(usage)
            return 0
        }
        arguments = parsed
    } catch {
        printError("granular-cli: \(error)\n\n\(usage)")
        return 64
    }

    if arguments.listRecipes {
        let saved = savedRecipes()
        for recipe in FilmRecipe.builtIns + saved.recipes {
            let marker = recipe.id == saved.selectedID ? "*" : " "
            print("\(marker) \(recipe.name)")
        }
        return 0
    }
    guard !arguments.paths.isEmpty else {
        printError(usage)
        return 64
    }

    let recipe: FilmRecipe
    let files: [URL]
    let outputFolder: URL?
    let imageService: ImageProcessingService
    let videoProcessor: VideoProcessor
    do {
        recipe = try resolveRecipe(arguments.recipe)
        files = try sources(from: arguments.paths)
        outputFolder = arguments.output.map {
            URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath, isDirectory: true)
        }
        if let outputFolder {
            try FileManager.default.createDirectory(at: outputFolder, withIntermediateDirectories: true)
        }
        imageService = try ImageProcessingService()
        videoProcessor = VideoProcessor(renderer: try FilmRenderer())
    } catch {
        printError("granular-cli: \(error.localizedDescription)")
        return 1
    }
    guard !files.isEmpty else {
        printError("granular-cli: nothing to develop.")
        return 1
    }

    let showsProgress = isatty(STDERR_FILENO) != 0
    printError("Developing \(files.count) \(files.count == 1 ? "file" : "files") with \(recipe.name)")
    var failures = 0
    for (index, file) in files.enumerated() {
        guard !Task.isCancelled else { break }
        let destination = outputFolder ?? file.deletingLastPathComponent()
        let label = "[\(index + 1)/\(files.count)] \(file.lastPathComponent)"
        let started = Date()
        do {
            let output: URL
            if VideoProcessor.isSupportedVideo(file) {
                let progress: (@Sendable (Double) -> Void)?
                if showsProgress {
                    progress = { fraction in printErrorInline("\(label) \(Int(fraction * 100))%") }
                } else {
                    progress = nil
                }
                output = try await videoProcessor.process(
                    sourceURL: file,
                    destinationFolder: destination,
                    recipe: recipe,
                    options: arguments.options,
                    progress: progress
                )
            } else {
                output = try await imageService.process(
                    sourceURL: file, destinationFolder: destination, recipe: recipe, options: arguments.options
                )
            }
            let seconds = Date().timeIntervalSince(started)
            if showsProgress { printErrorInline("") }
            printError("\(label) done in \(String(format: "%.1f", seconds)) s")
            print(output.path)
        } catch is CancellationError {
            if showsProgress { printErrorInline("") }
            printError("\(label) cancelled")
            return 130
        } catch {
            if showsProgress { printErrorInline("") }
            printError("\(label) failed: \(error.localizedDescription)")
            failures += 1
        }
    }
    return failures == 0 ? 0 : 1
}

/// Rewrites the current line of standard error, for progress.
func printErrorInline(_ message: String) {
    FileHandle.standardError.write(Data("\r\u{1B}[K\(message)".utf8))
}

// Control-C cancels the file in progress; its partial output is removed.
signal(SIGINT, SIG_IGN)
let task = Task { await run() }
let interrupt = DispatchSource.makeSignalSource(signal: SIGINT, queue: .main)
interrupt.setEventHandler { task.cancel() }
interrupt.resume()
exit(await task.value)
