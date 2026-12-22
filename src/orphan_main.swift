import Foundation
import Darwin

@main struct OrphanMain {
    static func main() {
        func error(_ message: String) { FileHandle.standardError.write(Data(("ERROR " + orphanDisplay(message) + "\n").utf8)) }
        let args = Array(CommandLine.arguments.dropFirst())
        let trash = args.first == "--trash"
        let batch = trash && args.dropFirst().first == "--batch"
        guard args.count == (batch ? 3 : trash ? 2 : 1), let path = args.last, !path.isEmpty, !path.hasPrefix("-"),
              (try? URL(fileURLWithPath: path).resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else {
            error(ui("使い方: boombox-orphans [--trash [--batch]] <メディアフォルダ>"))
            exit(2)
        }
        if trash && (isatty(STDIN_FILENO) != 1 || isatty(STDOUT_FILENO) != 1) {
            error(ui("ゴミ箱移動には端末で一覧の確認と対話入力が必要です"))
            exit(2)
        }
        do {
            let home = FileManager.default.homeDirectoryForCurrentUser
            let logs = home.appendingPathComponent("Library/Logs/boombox-tools/orphans", isDirectory: true)
            func display(_ line: String) { print(line); fflush(stdout) }
            let metrics = OrphanMetrics()
            let diagnosis = try OrphanDiagnosis.read(path: path, logs: logs, metrics: metrics, progress: display)
            display(ui("INFO 診断結果を集計し、詳細ログを保存しています"))
            guard let plan = try diagnosis.present(logs: logs, trash: trash, batch: batch, metrics: metrics,
                read: { prompt in
                    print(prompt, terminator: " ")
                    fflush(stdout)
                    let answer = OrphanPlan.readTerminalLine(from: STDIN_FILENO)
                    if answer == nil { print() }
                    return answer
                }, output: display) else { return }
            let cancel = ImportCancellation()
            ImportProcesses.interrupted = cancel.requested
            let operation = OrphanExecution(
                support: MusicImport.support(in: home),
                logs: logs,
                cancelled: cancel.requested, output: display, batch: batch)
            exit(try operation.run(plan))
        } catch let failure {
            error(failure.localizedDescription)
            exit(1)
        }
    }
}
