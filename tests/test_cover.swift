import Foundation
import ImageIO
@main
struct Check {
    static func main() throws {
        let args = CommandLine.arguments
        let file = URL(fileURLWithPath:args[1])
        let source = args[2]
        var calls = 0
        var message = ""
        try Cover.update(file,ext:file.pathExtension,id:"0000000000000001",load:{
            calls += 1
            return source == "-" ? nil : FileManager.default.contents(atPath:source)
        },log:{ message = $0 })
        print(message)
        guard message.contains("[artwork.\(args[3])]"), String(calls) == args[4] else { exit(1) }
        if args.count == 6 {
            let pic = try Cover.jpeg(Data(contentsOf:URL(fileURLWithPath:source)))
            guard pic.width == 80, pic.height == 64, pic.bytes.starts(with:[255,216]) else { exit(1) }
            try pic.bytes.write(to:URL(fileURLWithPath:args[5]),options:.withoutOverwriting)
        }
    }
}
