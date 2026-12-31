import XCTest
@testable import Cadence

/// `cadence` is only useful if a shell can find it, so the two facts worth
/// pinning down are where the app looks for it and that it really is there.
final class CommandLineToolTests: XCTestCase {

    /// The whole update story rests on this: an update replaces the app, and
    /// a symlink into `Contents/Helpers` keeps pointing at the new copy. A
    /// copy would leave somebody running an old tool against a new database.
    func testTheInstalledPathIsASymlinkIntoTheBundle() throws {
        XCTAssertTrue(
            CommandLineTool.manualCommand.contains("ln -sf"),
            "a copy would go stale on the next update"
        )
        XCTAssertTrue(CommandLineTool.manualCommand.contains("Contents/Helpers/cadence"))
        XCTAssertTrue(CommandLineTool.manualCommand.contains(CommandLineTool.installPath))
    }

    /// `/usr/local/bin` is on the default PATH in every shell macOS ships.
    /// Somewhere an agent has to be told about is somewhere it will not look.
    func testItGoesSomewhereOnTheDefaultPath() {
        XCTAssertEqual(CommandLineTool.installPath, "/usr/local/bin/cadence")
    }

    /// Guards the build, not the code: `project.yml` copies the tool into the
    /// app, and nothing else would notice if that phase were dropped. The
    /// symptom would be a Settings panel saying "Unavailable" on a shipped
    /// release.
    func testTheToolIsActuallyInsideTheAppBeingTested() throws {
        let helper = Bundle(for: CommandLineToolTests.self).bundleURL
            .deletingLastPathComponent()   // PlugIns
            .deletingLastPathComponent()   // Contents
            .appendingPathComponent("Helpers/cadence")
        XCTAssertTrue(
            FileManager.default.isExecutableFile(atPath: helper.path),
            "no cadence at \(helper.path) — the copy phase in project.yml is gone"
        )
    }

    /// A symlink can be removed by anything, so the status is read from the
    /// file system rather than remembered — the same reason `LaunchAtLogin`
    /// keeps no copy of its own state.
    func testStatusIsReadFromDiskNotRemembered() {
        let first = CommandLineTool.status
        let second = CommandLineTool.status
        XCTAssertEqual(first, second)

        // In the test host the helper lives beside the test bundle rather than
        // in Contents/Helpers of a real app, so either answer is legitimate;
        // what must not happen is a crash or a claim of being installed when
        // nothing is at the path.
        if case .installed = first {
            XCTAssertNotNil(try? FileManager.default.destinationOfSymbolicLink(
                atPath: CommandLineTool.installPath
            ))
        }
    }

    /// What would run as root, run as nobody in particular in a folder of its
    /// own, on a path with everything in it that a shell could trip over.
    func testTheAdministratorsScriptsDoOnlyWhatTheySay() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("it's \"a\" $HOME \\ \(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let target = root.appendingPathComponent("cadence tool").path
        let link = root.appendingPathComponent("local/bin/cadence").path
        FileManager.default.createFile(atPath: target, contents: Data("tool".utf8))
        let points = { try? FileManager.default.destinationOfSymbolicLink(atPath: link) }

        XCTAssertEqual(try run(CommandLineTool.linkScript(from: link, to: target)), 0)
        XCTAssertEqual(points(), target)
        XCTAssertNotEqual(try run(CommandLineTool.linkScript(from: link, to: "/elsewhere")), 0, "it must not replace")
        XCTAssertEqual(points(), target)

        XCTAssertNotEqual(try run(CommandLineTool.unlinkScript(from: link, to: "/elsewhere")), 0)
        XCTAssertEqual(points(), target, "somebody else's link stays")
        XCTAssertEqual(try run(CommandLineTool.unlinkScript(from: link, to: target)), 0)
        XCTAssertNil(points())
        XCTAssertTrue(FileManager.default.fileExists(atPath: target), "the tool itself is not touched")

        // The same text has to survive being put inside AppleScript as well.
        var problem: NSDictionary?
        let source = CommandLineTool.appleScript(running: CommandLineTool.linkScript(from: link, to: target), prompt: "Say \"yes\"")
        XCTAssertEqual(NSAppleScript(source: source)?.compileAndReturnError(&problem), true, "\(problem ?? [:])")
    }

    private func run(_ shell: String) throws -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", shell]
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        return process.terminationStatus
    }
}
