import Foundation
// usage: probe "<command>" [waitSeconds]  — posts the command, waits, prints Orion's debug state
let a = CommandLine.arguments
DistributedNotificationCenter.default().postNotificationName(.init("dev.pujanpatel08.orion.debug.command"), object: a[1], userInfo: nil, deliverImmediately: true)
Thread.sleep(forTimeInterval: Double(a.count > 2 ? a[2] : "1") ?? 1)
print((try? String(contentsOfFile: "/tmp/orion-debug/state.json", encoding: .utf8)) ?? "no state")
