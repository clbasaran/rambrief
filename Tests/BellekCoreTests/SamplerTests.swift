import Foundation
import Testing
@testable import BellekCore

@Test func processEnumerationRetriesAFullBuffer() {
    var reads = 0
    let listing = ProcessListEnumerator.read { pointer, bytes in
        guard let pointer else { return 20 }
        let filled = pointer.assumingMemoryBound(to: Int32.self)
        filled[0] = 101
        filled[1] = 102
        reads += 1
        return reads == 1 ? bytes / 4 : 2
    }
    #expect(reads == 2)
    #expect(listing.status == .complete)
    #expect(listing.pids == [101, 102])
}

@Test func processEnumerationDistinguishesPartialAndFailedResults() {
    let partial = ProcessListEnumerator.read(maximumCapacity: 2) { pointer, _ in
        guard let pointer else { return 2 }
        let filled = pointer.assumingMemoryBound(to: Int32.self)
        filled[0] = 101
        filled[1] = 102
        return 2
    }
    #expect(partial.status == .partial)
    #expect(partial.pids == [101, 102])

    let missing = ProcessListEnumerator.read { _, _ in -1 }
    #expect(missing.status == .unavailable)
    #expect(missing.pids.isEmpty)
}

@Test func scriptEvidenceRequiresTheExecutedFileOperand() {
    #expect(JavaScriptArguments.script(in: ["-r", "preload.js", "jobs/worker.ts"], executable: "node", cwd: "/project") == "/project/jobs/worker.ts")
    #expect(JavaScriptArguments.script(in: ["run", "--allow-net", "server.ts"], executable: "deno", cwd: "/project") == "/project/server.ts")
    #expect(JavaScriptArguments.script(in: ["/project/node_modules/.bin/next", "start"], executable: "node", cwd: nil) == "/project/node_modules/.bin/next")
    #expect(JavaScriptArguments.script(in: ["-e", "script.js"], executable: "node", cwd: "/project") == nil)
    #expect(JavaScriptArguments.script(in: ["run", "dev"], executable: "bun", cwd: "/project") == nil)
}

@Test func frontendEvidenceKeepsTheActualSubcommand() {
    let cli = "/project/node_modules/vite/bin/vite.js"
    let preview = [cli, "preview", "--host", "build"]
    let previewScript = JavaScriptArguments.launchedScript(in: preview, executable: "node", cwd: nil)
    #expect(JavaScriptArguments.frontendArguments(executable: "node", arguments: preview, script: previewScript) == [cli, "preview"])

    let preload = ["-r", cli, "/project/script.js", "build"]
    let preloadedScript = JavaScriptArguments.launchedScript(in: preload, executable: "node", cwd: nil)
    #expect(JavaScriptArguments.frontendArguments(executable: "node", arguments: preload, script: preloadedScript) == [])
}

@Test func xcodeActionParsingSkipsOptionValues() {
    #expect(XcodeArguments.actions(in: ["-scheme", "Test", "build"]) == ["build"])
    #expect(XcodeArguments.actions(in: ["-testPlan", "test", "analyze"]) == ["analyze"])
    #expect(XcodeArguments.actions(in: ["-scheme=Test", "test-without-building"]) == ["test-without-building"])
    #expect(XcodeArguments.actions(in: ["test", "-enumerate-tests"]).isEmpty)
    #expect(XcodeArguments.isInspection(in: ["test", "-enumerate-tests"]))
    #expect(!XcodeArguments.isInspection(in: ["-scheme", "-showTestPlans", "test"]))
}

@Test func simulatorStateRequiresTheExactDeviceSetAndIdentifier() throws {
    let id = try #require(UUID(uuidString: "2BA0683E-2EF9-463F-8E3C-90385E063DF8"))
    let other = try #require(UUID(uuidString: "7B07B0CB-78B7-4D97-8C76-2FE3058F2720"))
    let path = "/sample/Devices"
    let payload = Data("""
    {"devices":{"iOS-99":[{"udid":"\(id.uuidString)","name":"iPhone","state":"Booted","dataPath":"\(path)/\(id.uuidString)/data"}]}}
    """.utf8)

    #expect(SystemSampler.simulatorState(in: payload, id: id, deviceSetPath: path) == "Booted")
    #expect(SystemSampler.simulatorState(in: payload, id: id, deviceSetPath: "/other/Devices") == nil)
    #expect(SystemSampler.simulatorState(in: payload, id: other, deviceSetPath: path) == nil)
}

@Test func pythonMCPRequiresTheExecutedModuleOrScript() {
    #expect(PythonMCPArguments.matches(["-u", "-m", "mcp.server"]))
    #expect(PythonMCPArguments.matches(["/example/davinci-resolve-mcp/bridge/server.py"]))
    #expect(PythonMCPArguments.evidence(["/example/davinci-resolve-mcp/bridge/server.py"])?.serviceName == "DaVinci Resolve MCP")
    #expect(PythonMCPArguments.evidence(["/example/other-mcp/bridge/server.py"])?.serviceName == nil)
    #expect(PythonMCPArguments.matches(["--", "/example/mcp_server.py"]))
    #expect(!PythonMCPArguments.matches(["-m", "http.server", "mcp"]))
    #expect(!PythonMCPArguments.matches(["/example/server.py", "/example/mcp/server.py"]))
    #expect(!PythonMCPArguments.matches(["-c", "import mcp"]))
}

@Test func pythonCloseRequiresAnIndividualProcessAndInterpreter() {
    let now = Date()
    #expect(SystemSampler.pythonCloseIdentity(pid: 0, startedAt: now, executable: "/usr/bin/python3") == .unavailable)
    #expect(SystemSampler.pythonCloseIdentity(pid: -4, startedAt: now, executable: "/usr/bin/python3") == .unavailable)
    #expect(SystemSampler.pythonCloseIdentity(pid: ProcessInfo.processInfo.processIdentifier,
                                              startedAt: now, executable: "/usr/bin/python3") == .unavailable)
    #expect(SystemSampler.pythonCloseIdentity(pid: 2, startedAt: now, executable: "/usr/bin/bash") == .unavailable)
}
