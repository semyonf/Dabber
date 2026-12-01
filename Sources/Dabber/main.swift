import DabberCore
import Foundation

let args = Array(CommandLine.arguments.dropFirst())
if args.isEmpty {
    if SingleInstance.handOver() { exit(0) }
    MenuApp.main()
} else {
    exit(Headless.run(args))
}
