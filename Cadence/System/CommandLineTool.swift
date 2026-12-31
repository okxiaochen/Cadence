import Foundation

/// Getting `cadence` onto the user's PATH.
///
/// The binary ships inside the app at `Contents/Helpers/cadence`, and what
/// goes into `/usr/local/bin` is a **symlink** to it rather than a copy. That
/// is the whole design: an update replaces the app, and a symlink keeps
/// pointing at whatever is inside the new one. A copy would leave somebody
/// running last month's tool against this month's database, and the mismatch
/// would show up as a schema error in a terminal rather than as "there is an
/// update".
///
/// Like `LaunchAtLogin`, this keeps no mirrored flag in `Preferences`: the
/// file system is the record. A symlink can be removed by Homebrew, by a
/// `rm`, or by somebody tidying up, and a remembered "installed: true" would
/// go on claiming it was there for somebody whose shell says
/// `command not found`.
enum CommandLineTool {

    /// Where the symlink goes.
    ///
    /// `/usr/local/bin` rather than `~/.local/bin`: it is on the default PATH
    /// in every shell macOS ships, which `~/.local/bin` is not. A tool an
    /// agent has to be told the path of is a tool it will not find.
    static let installPath = "/usr/local/bin/cadence"

    /// The copy inside this bundle.
    static var bundledURL: URL {
        Bundle.main.bundleURL
            .appendingPathComponent("Contents/Helpers/cadence")
    }

    enum Status: Equatable {
        case notInstalled
        /// A symlink pointing into this bundle. The intended state.
        case installed
        /// Something is at the path that we did not put there, or that points
        /// at a different copy of the app. Reported rather than overwritten:
        /// one of these is a Homebrew install and clobbering it is rude.
        case foreign(String)
        /// The app itself is incomplete — a build without the helper.
        case missingFromBundle
    }

    static var status: Status {
        guard FileManager.default.isExecutableFile(atPath: bundledURL.path) else {
            return .missingFromBundle
        }
        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: installPath)
                || (try? fileManager.destinationOfSymbolicLink(atPath: installPath)) != nil
        else { return .notInstalled }

        if let destination = try? fileManager.destinationOfSymbolicLink(atPath: installPath) {
            let resolved = URL(fileURLWithPath: destination).standardizedFileURL.path
            return resolved == bundledURL.standardizedFileURL.path
                ? .installed
                : .foreign(destination)
        }
        return .foreign(installPath)
    }

    enum InstallError: LocalizedError {
        case missingHelper
        case notPermitted
        case occupied(String)
        case failed(String)

        var errorDescription: String? {
            switch self {
            case .missingHelper:
                return "This build of Cadence does not contain the command line tool."
            case .notPermitted:
                return "Cadence is not allowed to write to /usr/local/bin."
            case .occupied(let destination):
                return "Something else is already at \(CommandLineTool.installPath) "
                    + "(it points at \(destination))."
            case .failed(let reason):
                return reason
            }
        }

        var recoverySuggestion: String? {
            switch self {
            case .notPermitted, .failed:
                return "Run this in Terminal instead:\n\(CommandLineTool.manualCommand)"
            case .occupied:
                return "Remove it first if you want Cadence's copy there."
            case .missingHelper:
                return nil
            }
        }
    }

    /// What to paste into a terminal when we cannot do it ourselves.
    ///
    /// `install` asks macOS for an administrator first, so this is for whoever
    /// is not one, and for whoever would rather see what is run.
    static var manualCommand: String {
        "sudo mkdir -p /usr/local/bin && sudo ln -sf '\(bundledURL.path)' \(installPath)"
    }

    static func install() throws {
        let fileManager = FileManager.default
        guard fileManager.isExecutableFile(atPath: bundledURL.path) else {
            throw InstallError.missingHelper
        }

        switch status {
        case .installed: return
        case .foreign(let destination): throw InstallError.occupied(destination)
        case .missingFromBundle: throw InstallError.missingHelper
        case .notInstalled: break
        }

        // Homebrew on an Intel Mac hands this folder to the user. On every
        // other Mac it is root's, or not there at all.
        let directory = (installPath as NSString).deletingLastPathComponent
        guard fileManager.isWritableFile(atPath: directory) else {
            return try asAdministrator(
                linkScript(from: installPath, to: bundledURL.path),
                prompt: "Cadence wants to add the cadence command to /usr/local/bin."
            )
        }

        do {
            try fileManager.createSymbolicLink(atPath: installPath, withDestinationPath: bundledURL.path)
        } catch {
            throw InstallError.failed(error.localizedDescription)
        }
    }

    static func uninstall() throws {
        guard case .installed = status else { return }
        let directory = (installPath as NSString).deletingLastPathComponent
        guard FileManager.default.isWritableFile(atPath: directory) else {
            return try asAdministrator(
                unlinkScript(from: installPath, to: bundledURL.path),
                prompt: "Cadence wants to remove the cadence command from /usr/local/bin."
            )
        }
        do {
            try FileManager.default.removeItem(atPath: installPath)
        } catch {
            throw InstallError.failed(error.localizedDescription)
        }
    }

    // MARK: - Where only an administrator may write

    /// No `-f`: whatever has turned up at the path since it was looked at is
    /// somebody else's, and this runs as root.
    static func linkScript(from link: String, to target: String) -> String {
        let directory = (link as NSString).deletingLastPathComponent
        return "/bin/mkdir -p \(quoted(directory)) && /bin/ln -s \(quoted(target)) \(quoted(link))"
    }

    /// Only a link, and only while it is still ours.
    static func unlinkScript(from link: String, to target: String) -> String {
        "[ \"$(/usr/bin/readlink \(quoted(link)))\" = \(quoted(target)) ] && /bin/rm \(quoted(link))"
    }

    private static func quoted(_ path: String) -> String {
        "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    static func appleScript(running shell: String, prompt: String) -> String {
        func literal(_ text: String) -> String {
            "\"" + text.replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "\"", with: "\\\"") + "\""
        }
        return "do shell script \(literal(shell)) with prompt \(literal(prompt)) with administrator privileges"
    }

    /// The window macOS puts up is its own: the password goes to it and never
    /// through here, and nothing privileged stays behind afterwards.
    private static func asAdministrator(_ shell: String, prompt: String) throws {
        var problem: NSDictionary?
        NSAppleScript(source: appleScript(running: shell, prompt: prompt))?.executeAndReturnError(&problem)
        guard let problem else { return }
        // Cancelled. They know; it is not something to be told in red.
        if problem[NSAppleScript.errorNumber] as? Int == -128 { return }
        throw InstallError.failed(problem[NSAppleScript.errorMessage] as? String ?? "macOS would not allow it.")
    }
}
