// GitHub-hosted Mac only. Open the extracted beta without documents or a device.
import AppKit
import Foundation

guard CommandLine.arguments.count == 2 else { exit(2) }
let executable = URL(fileURLWithPath: CommandLine.arguments[1])
let process = Process()
process.executableURL = executable
process.standardInput = FileHandle.nullDevice
try process.run()
let deadline = Date().addingTimeInterval(25)
var ready = false
while process.isRunning && Date() < deadline {
    RunLoop.current.run(until: Date().addingTimeInterval(0.25))
    if let app = NSRunningApplication(processIdentifier: process.processIdentifier),
       app.bundleIdentifier == "io.github.raastaa.ZABRestore", app.isFinishedLaunching {
        RunLoop.current.run(until: Date().addingTimeInterval(2))
        ready = process.isRunning
        break
    }
}
if process.isRunning { process.terminate() }
guard ready else {
    print("Launch check failed")
    exit(1)
}
print("OK • app launch from release archive")
