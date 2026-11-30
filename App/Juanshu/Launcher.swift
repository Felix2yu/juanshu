import Foundation

@main
struct JuanshuLauncher {
    static func main() async {
        if CommandLine.arguments.count > 1 {
            await JuanshuCLI.main()
        } else {
            JuanshuApp.main()
        }
    }
}
