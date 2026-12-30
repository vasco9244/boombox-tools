import Foundation

// Run the GUI's production process and event checks, without presenting a window.
@main struct ToolProbe {
    static func main() {
        let args = Array(CommandLine.arguments.dropFirst())
        let companion = Companion()
        companion.run(args,onEvent:{ _ in }) { result, _, rc in
            guard let result, let bytes = try? JSONSerialization.data(withJSONObject:result) else { exit(99) }
            FileHandle.standardOutput.write(bytes)
            exit(rc)
        }
        dispatchMain()
    }
}
