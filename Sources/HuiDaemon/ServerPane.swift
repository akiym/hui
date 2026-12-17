import Foundation
import HuiCore
import HuiServer

struct PaneRecord: Equatable {
    var statusChanged: Bool
    var finished: FinishedCommand?
}

/// huid が持つペイン 1 つ。PTY と、その出力を流し込んだ端末の状態と、繋がっている中継(0 か 1 本)をまとめる
@usableFromInline
final class ServerPane {
    /// 書けない間の入力をこれ以上は溜めない。詰まった PTY に貼り付けを続けられてもメモリを食わないように
    static let maxPendingInput = 1024 * 1024

    /// public な `Server.init` の既定値から参照するので @usableFromInline にしている
    @usableFromInline static let defaultScrollbackLines = 10_000

    /// 再生は 10,000 行で数 MB になり、1 フレームに入れると Frame.maxPayload を超えうるので、この大きさで区切って送る
    static let replayChunkBytes = 256 * 1024

    let host: PaneHost
    /// 繋ぎ直しの再生はここから作る。7501 の列も読み取りの区切りをまたぐので、ペインごとに 1 つ持ち続ける
    let terminal: VTTerminal
    private(set) var status: ProgramStatus?
    /// コマンドの完了待ちの指定中だけ持つ working の記録。本物の記録が無いペインを Agents に出すためのもので、
    /// 前景が替わっても消さない(本物の記録のような持ち主を持たない)
    private var watchStatus: ProgramStatus?
    /// 最後に報告を受けたときの前面プロセスグループ。古い記録を見分けるためだけに使い、hui へは運ばない。0 は分からなかった
    private var statusOwner: pid_t = 0
    private(set) var pendingInput = Data()
    var connection: Connection?
    private(set) var reachedEOF = false
    private(set) var eofAt: ContinuousClock.Instant?
    private(set) var exitStatus: ExitStatus?
    private(set) var reapedAt: ContinuousClock.Instant?

    /// 最後に名前を引いた前景プロセスグループ。0 はまだ引いていない
    private var processGroup: pid_t = 0
    private(set) var processName: String?
    /// 子は `--exec-in-tty` の helper として起きてからシェルを exec するので、pgid が変わらないまま名前だけが変わる
    private let helperName: String
    private let resolveName: (pid_t) -> String?
    private var commandWatch = CommandWatch()

    /// `terminal` は `host` の PTY と同じ大きさで作ったもの
    init(
        host: PaneHost, terminal: VTTerminal, helperName: String,
        resolveName: @escaping (pid_t) -> String? = ProcessName.of
    ) {
        self.host = host
        self.terminal = terminal
        self.helperName = helperName
        self.resolveName = resolveName
    }

    var id: UUID { host.id }
    var isAlive: Bool { exitStatus == nil }

    /// PTY から読んだ出力を端末の状態に流し、7501 の問い合わせには応答を入力へ書く。
    /// 1 回の出力に報告が重なっても、statusChanged は根の記録がこの出力の前と変わったかだけを見る
    @discardableResult
    func record(_ bytes: UnsafeRawBufferPointer) -> PaneRecord {
        let before = reportedStatus
        let result = terminal.write(bytes)
        for report in result.reports { apply(report) }
        var finished: FinishedCommand?
        for event in result.shellEvents {
            if let done = commandWatch.apply(event) {
                finished = done
                watchStatus = nil
            }
        }
        let replies = result.replies
        // 応答ごとに PTY へ書くと、問い合わせだらけの出力で huid の 1 回の起床が長引き、他のペインが待たされる
        if !replies.isEmpty, !queueWholeInput(replies) {
            log("pane \(id): input backlog over \(Self.maxPendingInput) bytes, dropping 7501 replies")
        }
        // この出力に次の agent の報告が入っていたとき、持ち主が移ったあとで比べるため、報告を適用してから見る
        dropStaleStatus()
        return PaneRecord(statusChanged: reportedStatus != before, finished: finished)
    }

    var isWatching: Bool { commandWatch.isWatching }

    /// 外(list と paneStatus)に見せる記録。本物があればそれ、無ければ指定中の合成の記録
    var reportedStatus: ProgramStatus? { status ?? watchStatus }

    func armWatch() -> CommandWatch.ArmResult {
        let result = commandWatch.arm(name: processName)
        // agent は自分で 7501 を出す。合成の working の後に agent 自身の idle が同じ app で来ると偽の done になる
        if result == .armed, processName.map({ AgentIdentity.kind(forApp: $0) == nil }) ?? true {
            watchStatus = ProgramStatus(state: "working", app: processName, since: Self.unixMilliseconds())
        }
        return result
    }

    func disarmWatch() -> Bool {
        watchStatus = nil
        return commandWatch.disarm()
    }

    /// agent が clear を出さずに落ちて、シェルが前面に戻ったあとも記録が残らないようにする
    private func dropStaleStatus() {
        // 持ち主が分からない記録は、前面が何であっても古いとは決められない
        guard status != nil, statusOwner > 0 else { return }
        let foreground = host.foregroundPID
        guard foreground > 0, foreground != statusOwner else { return }
        status = nil
        statusOwner = 0
    }

    private func apply(_ report: ProgramStatusReport) {
        // id 付きは子の記録なので根の記録には触れない。id 付きの clear で根の記録を消してはいけない
        guard report.id == nil else { return }
        status = ProgramStatus.applying(report, to: status, now: Self.unixMilliseconds())
        // 中身が同じ報告でも持ち主は報告した側に移す。agent を入れ替えた直後に、古い持ち主を理由に消さないため
        statusOwner = status == nil ? 0 : host.foregroundPID
    }

    /// 前景プロセスグループの名前を見直す。名前が変わって流すべきなら true
    func refreshProcess() -> Bool {
        let pgid = host.foregroundPID
        guard pgid > 0 else { return false }
        // 名前が無い間は、helper が exec を終えるのを pgid の変化では見分けられないので毎回引き直す
        if processName != nil, pgid == processGroup { return false }
        processGroup = pgid
        var name = resolveName(pgid)
        if name == "" || name == helperName { name = nil }
        guard name != processName else { return false }
        processName = name
        return true
    }

    private static func unixMilliseconds() -> Int64 {
        Int64(Date().timeIntervalSince1970 * 1000)
    }

    /// PTY と端末の状態を同じ大きさにそろえる。ずれると再生の折り返しが中継の先の端末と合わなくなる
    func resize(cols: UInt16, rows: UInt16) {
        // vt は 0 桁・0 行を受け付けないので、PTY だけが変わって端末の状態とずれる
        guard cols > 0, rows > 0 else { return }
        host.resize(cols: cols, rows: rows)
        terminal.resize(cols: cols, rows: rows)
    }

    /// 繋ぎ直した中継へ送る順。中継の先の端末と同じ大きさで書き出した状態が先、
    /// 最後に途中まで来ていたシーケンス(この後の出力がその続き)
    func replay(cols: UInt16, rows: UInt16) -> [Data] {
        terminal.resize(cols: cols, rows: rows)
        let state = terminal.replay()
        let pieces = stride(from: state.startIndex, to: state.endIndex, by: Self.replayChunkBytes).map {
            Data(state[$0..<min($0 + Self.replayChunkBytes, state.endIndex)])
        }
        return (pieces + [terminal.continuation()]).filter { !$0.isEmpty }
    }

    /// 溢れたぶんを捨てたら false
    func queueInput(_ data: Data) -> Bool {
        guard !reachedEOF else { return true }
        let room = Self.maxPendingInput - pendingInput.count
        pendingInput.append(data.prefix(max(0, room)))
        flushInput()
        return data.count <= room
    }

    /// 途中で切れた応答を読んだプログラムは、続く入力まで応答の続きとして読んでしまう。入りきらないときは 1 バイトも入れずに false
    private func queueWholeInput(_ data: Data) -> Bool {
        guard data.count <= Self.maxPendingInput - pendingInput.count else { return false }
        return queueInput(data)
    }

    func flushInput() {
        while !pendingInput.isEmpty {
            do {
                let n = try host.tryWrite(pendingInput)
                if n == 0 { return }
                pendingInput.removeFirst(n)
            } catch {
                pendingInput.removeAll()
                return
            }
        }
    }

    func markEOF(now: ContinuousClock.Instant) {
        reachedEOF = true
        eofAt = now
        pendingInput.removeAll()
    }

    @discardableResult
    func reap(now: ContinuousClock.Instant) -> ExitStatus? {
        if exitStatus == nil, let status = host.reap() {
            exitStatus = status
            reapedAt = now
        }
        return exitStatus
    }

    func sendHangup() {
        if isAlive { host.sendHangup() }
    }

    /// reap 済みの pid は他のプロセスに再利用されうるので送らない
    func sendKill() {
        if isAlive { host.sendKill() }
    }
}
