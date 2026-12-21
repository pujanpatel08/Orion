import Foundation
// Drives a running Debug build of Orion (see app/Orion/DebugProbe.swift).
// usage: swift scripts/orion-probe.swift "<command>" [waitSeconds]
// Commands: show, hide, ask <text>, stop, dump, wake on|off, wake feed [wavPath], actions pause|resume, confirm yes|no (click), voice say <text> (as a push-to-talk transcript), wake say <text> (as a wake command), act <tool> <json args> (one action through the executor, no model). Prints Orion's state after waiting.
let a = CommandLine.arguments
let dir = FileManager.default.homeDirectoryForCurrentUser
    .appending(path: "Library/Application Support/Orion-Debug/debug", directoryHint: .isDirectory)
let cmd = dir.appending(path: "command")
try? FileManager.default.removeItem(at: cmd)
guard FileManager.default.createFile(atPath: cmd.path, contents: Data(a[1].utf8), attributes: [.posixPermissions: 0o600]) else {
    print("can't write \(cmd.path); is the Debug app running?"); exit(1)
}
DistributedNotificationCenter.default().postNotificationName(.init("dev.pujanpatel08.orion.debug.command"), object: nil, userInfo: nil, deliverImmediately: true)
Thread.sleep(forTimeInterval: Double(a.count > 2 ? a[2] : "1") ?? 1)
print((try? String(contentsOf: dir.appending(path: "state.json"), encoding: .utf8)) ?? "no state")
