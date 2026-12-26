// xdm-js — runs a JavaScript file on the JavaScriptCore engine that ships with macOS.
//
// yt-dlp needs an external JavaScript runtime to solve YouTube's player challenges and
// normally wants Deno (~100 MB). It also accepts QuickJS, driven through a tiny CLI
// contract: `qjs --help` prints a version, `qjs --script FILE` runs FILE and `console.log`
// goes to stdout. This tool implements that contract on top of the system's own engine, so
// XDM needs no runtime download. A bare JSContext has no file, process or network access,
// which is exactly the isolation wanted for code fetched from a website.

import Foundation
import JavaScriptCore

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

let arguments = Array(CommandLine.arguments.dropFirst())

if arguments.isEmpty || arguments.contains("--help") || arguments.contains("-h") {
    // yt-dlp parses `^QuickJS version (\S+)`; this names the QuickJS release whose
    // command line is being implemented, not the engine underneath.
    print("QuickJS version 2025-09-13")
    print("(xdm-js: JavaScriptCore with a QuickJS-compatible command line)")
    exit(0)
}

guard let path = arguments.last(where: { !$0.hasPrefix("-") }) else { fail("xdm-js: no script given") }
guard let source = try? String(contentsOfFile: path, encoding: .utf8) else { fail("xdm-js: cannot read \(path)") }

// The solver parses a multi-megabyte player with a recursive-descent parser, which overflows
// the default secondary-thread stack, so run it on a thread with plenty of room.
let worker = Thread {
    guard let context = JSContext() else { fail("xdm-js: cannot create a JavaScript context") }
    context.exceptionHandler = { _, exception in
        let stack = exception?.objectForKeyedSubscript("stack")?.toString() ?? ""
        fail("\(exception?.toString() ?? "unknown JavaScript error")\n\(stack)")
    }
    let write: (FileHandle) -> @convention(block) () -> Void = { handle in
        {
            let values = (JSContext.currentArguments() ?? []).map { ($0 as? JSValue)?.toString() ?? "" }
            handle.write(Data((values.joined(separator: " ") + "\n").utf8))
        }
    }
    let console = JSValue(newObjectIn: context)
    for name in ["log", "info", "debug"] {
        console?.setObject(write(.standardOutput), forKeyedSubscript: name as NSString)
    }
    for name in ["error", "warn"] {
        console?.setObject(write(.standardError), forKeyedSubscript: name as NSString)
    }
    context.setObject(console, forKeyedSubscript: "console" as NSString)
    context.setObject(write(.standardOutput), forKeyedSubscript: "print" as NSString)
    context.evaluateScript(source, withSourceURL: URL(fileURLWithPath: path))
    exit(0)
}
worker.stackSize = 256 << 20
worker.start()
while true { sleep(1000) }
