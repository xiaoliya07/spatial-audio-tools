import AppKit
import Foundation

@main struct ADMOptimizationInputSmoke {
    static func check(_ condition: Bool, _ message: String) throws {
        if !condition { throw NSError(domain: "ADMOptimizationInputSmoke", code: 1, userInfo: [NSLocalizedDescriptionKey: message]) }
    }

    @MainActor static func wait(_ session: RecoverySession) async throws {
        let deadline = Date().addingTimeInterval(180)
        while session.working {
            if Date() > deadline { session.cancel(); throw CocoaError(.userCancelled) }
            try await Task.sleep(for: .milliseconds(100))
        }
    }

    @MainActor static func run() async throws {
        let urls = CommandLine.arguments.dropFirst().map { URL(fileURLWithPath: $0) }
        try check(urls.count == 6, "Expected ADM, JOC, AC4 L3, AC4 L4, IMS, plain PCM")
        let session = RecoverySession()
        session.engineRoot = ""
        session.pythonPath = ""
        defer { session.cancel(); try? FileManager.default.removeItem(at: session.inputCache) }
        session.addInputs([urls[0], urls[0]])
        try check(session.inputs.count == 1 && !session.canVisit(.target), "Duplicate import or premature next step")
        session.prepareInputs()
        try await wait(session)
        try check(session.page == .target && session.source == urls[0] && session.inspection?.hasADM == true,
                  "Direct ADM bypass / inspection: \(session.error ?? "")")
        try check(session.selectedInput?.kind == .adm && session.selectedInput?.cacheDirectory == nil,
                  "Direct ADM unexpectedly decoded or copied")
        print("PASS direct ADM: no decode/cache; metadata checked before next step")

        session.page = .input
        session.addInputs(Array(urls.dropFirst()))
        try check(session.source == nil && session.inspection == nil && !session.canVisit(.target), "Stale input state")
        session.prepareInputs(all: true, advance: false)
        try await wait(session)
        let items = session.inputs
        try check(items.count == 6 && items[0...3].allSatisfy { $0.state == .ready },
                  "Mixed preparation failed: \(items.map { "\($0.url.lastPathComponent): \($0.message) \($0.diagnostics)" })")
        try check(items[1].kind == .joc && items[2].kind == .ac4 && items[3].kind == .ac4, "Codec routing")
        try check(items[1].preparedURL!.lastPathComponent.hasSuffix("_Dolby_ADM.wav")
                  && items[2].preparedURL!.lastPathComponent.hasSuffix("_AC4_AJOC_ADM.wav"), "Engine output routing")
        let controls = items[1].preparedURL!.deletingPathExtension().appendingPathExtension("oamd-controls.json")
        try check(FileManager.default.fileExists(atPath: controls.path), "JOC compatibility controls lost")
        for item in items[1...3] {
            let parsed = try ADMBWFInput(url: item.preparedURL!)
            try check(parsed != nil, "Decoded ADM invalid")
        }
        try check(items[4].state == .failed && items[4].message.contains("IMS")
                  && items[5].state == .failed && items[5].message.contains("未包含 ADM"), "Unsupported inputs were accepted")
        try check(session.inspection?.hasADM == true && session.source == items[1].preparedURL && session.page == .input,
                  "Preparation should inspect selected item and wait for next step")
        session.prepareInputs()
        try await wait(session)
        try check(session.page == .target && session.canOrganize, "JOC did not reach next workflow")
        session.selectInput(items[3].id)
        try await wait(session)
        try check(session.inspection?.hasADM == true && session.canOrganize, "AC4 ADM not inspectable")
        print("PASS mixed queue: Dolby JOC compatibility + sidecar, Dolby A-JOC L3/L4, next-step ADM inspection; IMS/PCM rejected")

        let exports = session.inputCache.appendingPathComponent("organizer-smoke", isDirectory: true)
        try FileManager.default.createDirectory(at: exports, withIntermediateDirectories: true)
        for (index, item) in items[0...3].enumerated() {
            let output = exports.appendingPathComponent("organized-\(index).wav")
            let result = exports.appendingPathComponent("result-\(index).json")
            let log = exports.appendingPathComponent("engine-\(index).log")
            FileManager.default.createFile(atPath: result.path, contents: nil)
            FileManager.default.createFile(atPath: log.path, contents: nil)
            let out = try FileHandle(forWritingTo: result), err = try FileHandle(forWritingTo: log)
            let child = Process()
            child.executableURL = ADMOptimizationRuntime.executable
            child.currentDirectoryURL = ADMOptimizationRuntime.root
            child.arguments = ["-u", "-m", "jotr.workbench", "organize", item.preparedURL!.path, "--output", output.path]
            child.standardOutput = out
            child.standardError = err
            try child.run()
            child.waitUntilExit()
            try out.close(); try err.close()
            try check(child.terminationStatus == 0, "Organizer failed for \(item.url.lastPathComponent): \((try? String(contentsOf: log, encoding: .utf8)) ?? "")")
            let report = try JSONSerialization.jsonObject(with: Data(contentsOf: result)) as! [String: Any]
            let validation = report["validation"] as! [String: Any]
            let organizedADM = try ADMBWFInput(url: output)
            try check(validation["valid"] as? Bool == true && organizedADM != nil,
                      "Organizer produced invalid ADM for \(item.url.lastPathComponent)")
        }
        print("PASS complete organizer exports: direct ADM, Dolby JOC compatibility, AC4 A-JOC L3/L4")

        session.removeInput(items[1].id)
        session.addInputs([urls[1]])
        session.prepareInputs()
        let deadline = Date().addingTimeInterval(30)
        while session.selectedInput?.state != .decoding && session.working {
            if Date() > deadline { throw CocoaError(.fileReadUnknown) }
            try await Task.sleep(for: .milliseconds(20))
        }
        try check(session.selectedInput?.state == .decoding, "Never reached decoder for cancellation")
        session.cancel()
        try await wait(session)
        try check(session.selectedInput?.state == .cancelled && session.selectedInput?.preparedURL == nil,
                  "Cancellation left a ready output")
        if let cache = session.selectedInput?.cacheDirectory {
            try check(!FileManager.default.fileExists(atPath: cache.path), "Cancelled cache leaked")
        }
        session.prepareInputs()
        try await wait(session)
        try check(session.selectedInput?.state == .ready && session.page == .target, "Retry after cancel: \(session.error ?? "")")
        let cache = session.selectedInput!.cacheDirectory!
        session.removeInput(session.selectedInput!.id)
        try await wait(session)
        try check(!FileManager.default.fileExists(atPath: cache.path) && FileManager.default.fileExists(atPath: urls[1].path),
                  "Removing cached item affected original or leaked cache")
        session.clearInputs()
        try check(session.inputs.isEmpty && session.source == nil && !session.canVisit(.target), "Clear retained stale state")
        print("PASS cancellation, retry, original-file protection, removal and queue reset")
    }

    static func main() async {
        do { try await run() }
        catch { print("FAIL \(error.localizedDescription)"); exit(1) }
    }
}
