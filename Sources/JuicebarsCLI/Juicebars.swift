import Foundation

@main
enum Juicebars {
    static func main() async {
        let arguments = Array(CommandLine.arguments.dropFirst())
        if arguments.isEmpty || arguments.contains("--help") || arguments.contains("-h") {
            print(UsageCommand.help)
            return
        }
        do {
            let command = try UsageCommand(arguments)
            let report = try await command.run()
            print(try command.json ? report.json() : report.text())
            exit(report.exitCode)
        } catch {
            let problem = error as? UsageCommand.Problem ?? .storage
            FileHandle.standardError.write(Data(("juicebars: " + problem.rawValue + "\n").utf8))
            exit(problem == .arguments || problem == .conflicting ? 2 : 1)
        }
    }
}
