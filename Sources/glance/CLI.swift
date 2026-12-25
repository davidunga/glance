import Foundation

/// Command-line handling that must finish before any window appears.
enum CLI {
    struct Result: Equatable {
        var status: Int32
        var out = ""
        var err = ""
    }

    static let usage = """
    usage: glance [file ...]          open files in the viewer
           glance --render <file>     print rendered HTML to stdout
           glance --version

    """

    /// Nil means "not a command-line request": start the app.
    static func handle(_ arguments: [String], stdin: () -> Data) -> Result? {
        guard let first = arguments.dropFirst().first else { return nil }
        switch first {
        case "--help", "-h":
            return Result(status: 0, out: usage)
        case "--version":
            let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "development"
            return Result(status: 0, out: version + "\n")
        case "--render":
            return render(Array(arguments.dropFirst(2)), stdin: stdin)
        default:
            return nil
        }
    }

    /// `--render <file>`, or `--render - <name>` for text on stdin, where the
    /// name only picks the format. The latter is what the installed command
    /// uses: the shell opens the file, so the sandbox needs no exception.
    private static func render(_ arguments: [String], stdin: () -> Data) -> Result {
        guard let path = arguments.first, arguments.count == 1 || (path == "-" && arguments.count == 2) else {
            return Result(status: 2, err: "error: --render takes one file\n" + usage)
        }
        let name = path == "-" ? (arguments.count == 2 ? arguments[1] : "stdin.md") : path
        let url = URL(fileURLWithPath: name)
        do {
            let text = path == "-" ? try DocumentReader.decode(stdin()) : try DocumentReader.disk.read(url).text
            return Result(status: 0, out: DocumentRenderer.render(text, url: url) + "\n")
        } catch {
            let why = (error as? DocumentError)?.message ?? error.localizedDescription
            var message = "error: cannot read \(name): \(why)\n"
            if path != "-", error as? DocumentError == .notPermitted {
                message += "       the app is sandboxed; use the installed command, or: --render - \(url.lastPathComponent) < file\n"
            }
            return Result(status: 1, err: message)
        }
    }
}
