import Darwin
import Foundation

@main
struct JuanshuCLIMain {
    static func main() async {
        signal(SIGPIPE, SIG_IGN)
        let arguments = Array(CommandLine.arguments.dropFirst())
        if arguments.first == "mcp" {
            let status = await JuanshuCLI.runMCP(arguments: Array(arguments.dropFirst()))
            exit(status)
        }
        await JuanshuCLI.main()
    }
}
