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
/// The same program under a second name, see Phantom.swift.
let isPhantom = (CommandLine.arguments[0] as NSString).lastPathComponent == "phantomjs"

if isPhantom, arguments.contains("-v") || arguments.contains("--version") {
    print("2.1.1")
    exit(0)
}

if arguments.isEmpty || arguments.contains("--help") || arguments.contains("-h") {
    // yt-dlp parses `^QuickJS version (\S+)`; this names the QuickJS release whose
    // command line is being implemented, not the engine underneath.
    print("QuickJS version 2025-09-13")
    print("(xdm-js: JavaScriptCore with a QuickJS-compatible command line)")
    exit(0)
}

guard let path = arguments.last(where: { !$0.hasPrefix("-") }) else { fail("xdm-js: no script given") }
guard let source = try? String(contentsOfFile: path, encoding: .utf8) else { fail("xdm-js: cannot read \(path)") }

/// Returns the function that runs the timers.
func pretendPhantom(in context: JSContext, script: URL) -> JSValue? {
    // Some of what runs here comes from a website. The only files it can get at are the ones yt-dlp has just made for this.
    let folder = script.resolvingSymlinksInPath().deletingLastPathComponent().path
    func allowed(_ path: String) -> URL? {
        let file = URL(fileURLWithPath: path).resolvingSymlinksInPath()
        return file.deletingLastPathComponent().path == folder && file.lastPathComponent.hasPrefix("tmp") && FileManager.default.fileExists(atPath: file.path) ? file : nil
    }
    func refuse(_ message: String) { JSContext.current()?.exception = JSValue(newErrorFromMessage: message, in: JSContext.current()) }

    var page: JSContext?
    let read: @convention(block) (String) -> String? = { path in
        guard let file = allowed(path), let text = try? String(contentsOf: file, encoding: .utf8) else { refuse("cannot read \(path)"); return nil }
        return text
    }
    let write: @convention(block) (String, String) -> Void = { path, text in
        guard let file = allowed(path), (try? Data(text.utf8).write(to: file)) != nil else { return refuse("cannot write \(path)") }
    }
    let end: @convention(block) (Int32) -> Void = { exit($0) }
    let sleep: @convention(block) (Double) -> Void = { Thread.sleep(forTimeInterval: $0 / 1000) }
    let run: @convention(block) (String, Bool) -> String? = { source, isNew in
        if isNew { page = JSContext() }
        guard let page else { refuse("no page is open"); return nil }
        page.exception = nil
        page.exceptionHandler = { context, exception in context?.exception = exception }
        let result = page.evaluateScript(isNew ? Phantom.inside + source : source)
        if let error = page.exception { refuse("in the page: \(error)"); return nil }
        return result?.toString()
    }
    let host = JSValue(newObjectIn: context)
    for (name, function) in ["read": read, "write": write, "exit": end, "sleep": sleep, "page": run] as [String: Any] { host?.setObject(function, forKeyedSubscript: name as NSString) }
    return context.evaluateScript(Phantom.outside)?.call(withArguments: [host as Any])
}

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
    let runTimers = isPhantom ? pretendPhantom(in: context, script: URL(fileURLWithPath: path)) : nil
    context.evaluateScript(source, withSourceURL: URL(fileURLWithPath: path))
    runTimers?.call(withArguments: [])
    exit(0)
}
worker.stackSize = 256 << 20
worker.start()
while true { sleep(1000) }
