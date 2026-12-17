import EasyWallpapersCore
import Foundation

@main @MainActor
struct CLIApp {
  static let help = """
    easywallpapers [--json] [--socket PATH] [--support-dir PATH] COMMAND
      status | displays | list | pause | resume | enable | disable
      motion when-empty|when-visible|always
      display-offset ID|main|all [--x PT] [--y PT] [--reset]
      set ID [--display ID|main|all] [--layout span|clone|per-display|perDisplay] [--fit MODE]
      add-image PATH --name NAME [--fit MODE] [--span]
      add-video PATH --name NAME [--span]
      add-shader FILE|- --name NAME [--params key=value,...]
      add-web FILE|DIRECTORY --name NAME
      All imports accept [--id ID] [--tags a,b] [--author NAME] [--apply]
      remove ID
      params ID [--reset] [--set key=value ...]
      export-snapshot PNG [--wallpaper ID] [--width 3840] [--height 2160] [--time 0]
      install-cli [--dir ~/.local/bin] | mcp | --version | --help | -h
    Fit modes are fill, fit, stretch and center. --span implies --apply.
    """
  static func main() {
    let arguments = Array(CommandLine.arguments.dropFirst())
    let compact = arguments.contains("--json")
    do {
      if arguments.isEmpty || arguments.contains("--help") || arguments.contains("-h") {
        print(help)
        return
      }
      if arguments.contains("--version") {
        print(version)
        return
      }
      if let result = try run(arguments) { print(try json(result, pretty: !compact)) }
    } catch {
      let message = error.localizedDescription
      let output = compact ? (try? json(["ok": false, "error": message])) ?? message : message
      FileHandle.standardError.write(Data((output + "\n").utf8))
      exit(1)
    }
  }

  static func run(_ arguments: [String]) throws -> Object? {
    var tokens = arguments[...]
    var positionals: [String] = []
    var args: Object = [:]
    var socket: URL?
    var support: URL?
    var directory: URL?
    var reset = false
    var parameters: [String: Double] = [:]
    func parse(_ pairs: String) throws {
      for pair in pairs.components(separatedBy: ",") {
        let parts = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 2, !parts[0].isEmpty, let value = Double(parts[1]), value.isFinite
        else { throw Failure("Expected key=number, got \(pair)") }
        parameters[String(parts[0])] = value
      }
    }
    while let token = tokens.popFirst() {
      func value() throws -> String {
        guard let next = tokens.popFirst(), !next.hasPrefix("--"), !next.isEmpty else {
          throw Failure("Missing value for \(token)")
        }
        return next
      }
      switch token {
      case "--json": continue
      case "--socket": socket = fileURL(try value())
      case "--support-dir": support = fileURL(try value())
      case "--dir": directory = fileURL(try value())
      case "--name", "--author", "--id": args[String(token.dropFirst(2))] = try value()
      case "--tags":
        args["tags"] = try value().split(separator: ",").map {
          $0.trimmingCharacters(in: .whitespaces)
        }
      case "--apply", "--span": args[String(token.dropFirst(2))] = true
      case "--display": args["display_id"] = try value()
      case "--layout":
        let layout = try value()
        args["layout_mode"] = layout == "per-display" ? "perDisplay" : layout
      case "--fit": args["fit_mode"] = try value()
      case "--wallpaper": args["wallpaper_id"] = try value()
      case "--width", "--height":
        guard let size = Int(try value()) else { throw Failure("Expected integer for \(token)") }
        args[String(token.dropFirst(2))] = size
      case "--time":
        guard let time = Double(try value()), time.isFinite else {
          throw Failure("Expected numeric time")
        }
        args["time"] = time
      case "--x", "--y":
        guard let next = tokens.popFirst(), !next.isEmpty, let offset = Double(next), offset.isFinite else {
          throw Failure("Expected numeric offset for \(token)")
        }
        args[token == "--x" ? "offset_x" : "offset_y"] = offset
      case "--reset": reset = true
      case "--set", "--params":
        try parse(value())
        while let next = tokens.first, !next.hasPrefix("--"), next.contains("=") {
          try parse(next)
          tokens.removeFirst()
        }
      default:
        guard !token.hasPrefix("-") || token == "-" else { throw Failure("Unknown flag \(token)") }
        positionals.append(token)
      }
    }
    guard let command = positionals.first else { throw Failure(help) }
    let dirs = support.map { AppDirectories(baseDirectory: $0) } ?? AppDirectories()
    let backend = CommandBackend(directories: dirs, socket: socket ?? dirs.socketFileURL)
    guard !reset || command == "params" || command == "display-offset",
      directory == nil || command == "install-cli" else {
      throw Failure("Unexpected option for \(command)")
    }
    if !parameters.isEmpty { args["parameters"] = parameters }
    let operand = [
      "set", "remove", "params", "motion", "display-offset", "add-image", "add-video", "add-shader",
      "add-web", "export-snapshot",
    ].contains(command)
    guard positionals.count == (operand ? 2 : 1) else {
      throw Failure("Wrong number of arguments for \(command). See --help.")
    }
    let input = positionals.last ?? ""
    let action: IPCRequest.Action
    switch command {
    case "mcp", "install-cli":
      guard args.isEmpty else { throw Failure("Unexpected options") }
      if command == "mcp" {
        try MCPServer(backend: backend).run()
        return nil
      }
      return try install(directory ?? fileURL("~/.local/bin"))
    case "status": action = .status
    case "list": action = .list
    case "displays": action = .displays
    case "set", "remove", "params":
      guard args["wallpaper_id"] == nil else { throw Failure("Unexpected --wallpaper") }
      args["wallpaper_id"] = input
      action = command == "set" ? .set : command == "remove" ? .remove : .setParams
      if command == "params" {
        guard args.keys.allSatisfy({ ["wallpaper_id", "parameters"].contains($0) }), !input.isEmpty
        else { throw Failure("Invalid params arguments") }
        if reset || parameters.isEmpty {
          let result = try backend.execute(
            .init(action: .setParams, wallpaperID: input, parameters: reset ? [:] : nil))
          if parameters.isEmpty { return result }
        }
      }
    case "display-offset":
      action = .setDisplayOffset
      args["display_id"] = input
      if reset {
        args["offset_x"] = nil
        args["offset_y"] = nil
      }
    case "motion":
      action = .setPlayback
      switch input {
      case "when-empty", "whenEmpty", "empty": args["motion_policy"] = MotionPolicy.whenEmpty.rawValue
      case "when-visible", "whenVisible", "visible": args["motion_policy"] = MotionPolicy.whenVisible.rawValue
      case "always": args["motion_policy"] = MotionPolicy.always.rawValue
      default: throw Failure("Expected when-empty, when-visible or always, got \(input)")
      }
    case "pause", "resume", "enable", "disable":
      action = .setPlayback
      if command == "pause" || command == "resume" {
        args["is_paused"] = command == "pause"
      } else {
        args["enabled"] = command == "enable"
      }
    case "export-snapshot":
      action = .exportSnapshot
      args["output_path"] = input
    case "add-image", "add-video", "add-shader", "add-web":
      action =
        command == "add-image"
        ? .addImage
        : command == "add-video" ? .addVideo : command == "add-shader" ? .addShader : .addWeb
      if action == .addShader && input == "-" {
        args["metal_source"] = String(
          decoding: FileHandle.standardInput.readDataToEndOfFile(), as: UTF8.self)
      } else {
        args["path"] = input
      }
    default: throw Failure("Unknown command \(command). See --help.")
    }
    guard let tool = Tool.all.first(where: { $0.action == action }) else {
      throw Failure("Unsupported command")
    }
    return try tool.call(args, backend: backend)
  }

  static func install(_ directory: URL) throws -> Object {
    let fm = FileManager.default
    let installed = fileURL("/Applications/EasyWallpapers.app/Contents/Helpers/easywallpapers")
    guard let executable = Bundle.main.executableURL else {
      throw Failure("Cannot locate executable")
    }
    let target =
      fm.isExecutableFile(atPath: installed.path) ? installed : executable.resolvingSymlinksInPath()
    try fm.createDirectory(at: directory, withIntermediateDirectories: true)
    let link = directory.appendingPathComponent("easywallpapers")
    guard target != link else { throw Failure("Executable already at destination") }
    if (try? fm.destinationOfSymbolicLink(atPath: link.path)) != nil { try fm.removeItem(at: link) }
    try fm.createSymbolicLink(at: link, withDestinationURL: target)
    return ["ok": true, "link": link.path, "target": target.path]
  }
}
