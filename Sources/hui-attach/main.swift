import Foundation
import HuiCore
import HuiServer

// libghostty は argv0 を "-hui-attach" にすることがあるので argv は見ない
var environment = ProcessInfo.processInfo.environment
guard let attach = AttachEnvironment.parse(&environment) else {
    FileHandle.standardError.write(Data("hui-attach: missing or invalid HUI_ATTACH_* environment\n".utf8))
    exit(2)
}

let request = AttachRequest(
    pane: attach.pane, cwd: attach.cwd, env: environment, command: attach.command,
    shellIntegration: attach.integration,
    // tty につながっていれば、中継が最初に端末の大きさで置き換える
    cols: 80, rows: 24
)
exit(AttachRelay(socketPath: attach.socketPath, request: request).run())
