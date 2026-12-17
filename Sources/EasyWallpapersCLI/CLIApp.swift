import EasyWallpapersCore
import Foundation

@main @MainActor
struct CLIApp {
    static let help = """
        easywallpapers [--json] [--socket PATH] [--support-dir PATH] COMMAND
          status | displays | list | pause | resume | enable | disable | motion when-empty|when-visible|always
          display-offset ID|main|all [--x PT] [--y PT] [--reset]
          set ID [--display ID|main|all] [--layout span|clone|per-display|perDisplay] [--fit MODE]
          add-image PATH --name NAME [--fit MODE] [--span] | add-video PATH --name NAME [--span]
          add-shader FILE|- --name NAME [--params key=value,...] | add-web FILE|DIRECTORY --name NAME
          All imports accept [--id ID] [--tags a,b] [--author NAME] [--apply]
          remove ID | params ID [--reset] [--set key=value ...]
          export-snapshot PNG [--wallpaper ID] [--width 3840] [--height 2160] [--time 0]
          install-cli [--dir ~/.local/bin] | mcp | --version | --help | -h
        Fit modes are fill, fit, stretch and center. --span implies --apply.
        """

    static func main() {
        let argv = Array(CommandLine.arguments.dropFirst()), compact = argv.contains("--json")
        do {
            if argv.isEmpty || argv.contains("--help") || argv.contains("-h") { print(help); return }
            if argv.contains("--version") { print(version); return }
            if let result = try run(argv) { print(try json(result, pretty: !compact)) }
        } catch {
            let msg = error.localizedDescription, out = compact ? (try? json(["ok": false, "error": msg])) ?? msg : msg
            FileHandle.standardError.write(Data((out + "\n").utf8)); exit(1)
        }
    }

    static func run(_ arguments: [String]) throws -> Object? {
        var tokens = arguments[...], pos: [String] = [], args: Object = [:]
        var socket: URL?, support: URL?, directory: URL?, reset = false, parameters: [String: Double] = [:]
        func parsePairs(_ pairs: String) throws {
            for pair in pairs.components(separatedBy: ",") {
                let p = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                guard p.count == 2, !p[0].isEmpty, let v = Double(p[1]), v.isFinite else { throw Failure("Expected key=number, got \(pair)") }
                parameters[String(p[0])] = v
            }
        }
        while let tok = tokens.popFirst() {
            func val() throws -> String {
                guard let n = tokens.popFirst(), !n.hasPrefix("--"), !n.isEmpty else { throw Failure("Missing value for \(tok)") }; return n
            }
            switch tok {
            case "--json": continue
            case "--socket": socket = fileURL(try val()); case "--support-dir": support = fileURL(try val()); case "--dir": directory = fileURL(try val())
            case "--name", "--author", "--id": args[String(tok.dropFirst(2))] = try val()
            case "--tags": args["tags"] = try val().split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            case "--apply", "--span": args[String(tok.dropFirst(2))] = true
            case "--display": args["display_id"] = try val(); case "--fit": args["fit_mode"] = try val(); case "--wallpaper": args["wallpaper_id"] = try val()
            case "--layout": let l = try val(); args["layout_mode"] = l == "per-display" ? "perDisplay" : l
            case "--width", "--height": guard let n = Int(try val()) else { throw Failure("Expected integer for \(tok)") }; args[String(tok.dropFirst(2))] = n
            case "--time": guard let t = Double(try val()), t.isFinite else { throw Failure("Expected numeric time") }; args["time"] = t
            case "--x", "--y":
                guard let n = tokens.popFirst(), !n.isEmpty, let v = Double(n), v.isFinite else { throw Failure("Expected numeric offset for \(tok)") }
                args[tok == "--x" ? "offset_x" : "offset_y"] = v
            case "--reset": reset = true
            case "--set", "--params":
                try parsePairs(val())
                while let n = tokens.first, !n.hasPrefix("--"), n.contains("=") { try parsePairs(n); tokens.removeFirst() }
            default: guard !tok.hasPrefix("-") || tok == "-" else { throw Failure("Unknown flag \(tok)") }; pos.append(tok)
            }
        }
        guard let cmd = pos.first else { throw Failure(help) }
        let dirs = support.map(AppDirectories.init(baseDirectory:)) ?? AppDirectories()
        let backend = CommandBackend(directories: dirs, socket: socket ?? dirs.socketFileURL)
        guard !reset || cmd == "params" || cmd == "display-offset", directory == nil || cmd == "install-cli" else { throw Failure("Unexpected option for \(cmd)") }
        if !parameters.isEmpty { args["parameters"] = parameters }
        let withOperand: Set<String> = ["set", "remove", "params", "motion", "display-offset", "add-image", "add-video", "add-shader", "add-web", "export-snapshot"]
        guard pos.count == (withOperand.contains(cmd) ? 2 : 1) else { throw Failure("Wrong number of arguments for \(cmd). See --help.") }
        let input = pos.last ?? "", action: IPCRequest.Action
        switch cmd {
        case "mcp", "install-cli":
            guard args.isEmpty else { throw Failure("Unexpected options") }
            if cmd == "mcp" { try MCPServer(backend: backend).run(); return nil }
            return try install(directory ?? fileURL("~/.local/bin"))
        case "status": action = .status; case "list": action = .list; case "displays": action = .displays
        case "set", "remove", "params":
            guard args["wallpaper_id"] == nil else { throw Failure("Unexpected --wallpaper") }
            args["wallpaper_id"] = input; action = cmd == "set" ? .set : cmd == "remove" ? .remove : .setParams
            if cmd == "params" {
                guard args.keys.allSatisfy({ $0 == "wallpaper_id" || $0 == "parameters" }), !input.isEmpty else { throw Failure("Invalid params arguments") }
                if reset || parameters.isEmpty {
                    let r = try backend.execute(.init(action: .setParams, wallpaperID: input, parameters: reset ? [:] : nil))
                    if parameters.isEmpty { return r }
                }
            }
        case "display-offset":
            action = .setDisplayOffset; args["display_id"] = input; if reset { args["offset_x"] = nil; args["offset_y"] = nil }
        case "motion":
            action = .setPlayback
            let map: [String: MotionPolicy] = ["when-empty": .whenEmpty, "whenEmpty": .whenEmpty, "empty": .whenEmpty,
                                               "when-visible": .whenVisible, "whenVisible": .whenVisible, "visible": .whenVisible, "always": .always]
            guard let p = map[input] else { throw Failure("Expected when-empty, when-visible or always, got \(input)") }
            args["motion_policy"] = p.rawValue
        case "pause", "resume": action = .setPlayback; args["is_paused"] = (cmd == "pause")
        case "enable", "disable": action = .setPlayback; args["enabled"] = (cmd == "enable")
        case "export-snapshot": action = .exportSnapshot; args["output_path"] = input
        case "add-image", "add-video", "add-shader", "add-web":
            let map: [String: IPCRequest.Action] = ["add-image": .addImage, "add-video": .addVideo, "add-shader": .addShader, "add-web": .addWeb]
            guard let mapped = map[cmd] else { throw Failure("Unsupported command") }
            action = mapped
            if action == .addShader && input == "-" { args["metal_source"] = try readStdin() } else { args["path"] = input }
        default: throw Failure("Unknown command \(cmd). See --help.")
        }
        guard let tool = Tool.all.first(where: { $0.action == action }) else { throw Failure("Unsupported command") }
        return try tool.call(args, backend: backend)
    }

    static func readStdin(limit: Int = IPCSocket.maxMessageBytes) throws -> String {
        var data = Data()
        while let chunk = try FileHandle.standardInput.read(upToCount: min(65_536, limit + 1 - data.count)), !chunk.isEmpty {
            data.append(chunk); guard data.count <= limit else { throw Failure("Shader source exceeds 8 MiB.") }
        }
        return String(decoding: data, as: UTF8.self)
    }

    static func install(_ directory: URL) throws -> Object {
        let fm = FileManager.default, installed = fileURL("/Applications/EasyWallpapers.app/Contents/Helpers/easywallpapers")
        guard let exe = Bundle.main.executableURL else { throw Failure("Cannot locate executable") }
        let target = fm.isExecutableFile(atPath: installed.path) ? installed : exe.resolvingSymlinksInPath()
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        let link = directory.appendingPathComponent("easywallpapers")
        guard target != link else { throw Failure("Executable already at destination") }
        if (try? fm.destinationOfSymbolicLink(atPath: link.path)) != nil { try fm.removeItem(at: link) }
        try fm.createSymbolicLink(at: link, withDestinationURL: target)
        return ["ok": true, "link": link.path, "target": target.path]
    }
}
