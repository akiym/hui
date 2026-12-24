import Foundation
import HuiServer

/// 取り次いでいる頼みと、起こしたワーカー。hui が終わっても数え続けられるよう huid が持つ
struct SpawnBook {
    struct Pending {
        var request: SpawnRequest
        var requester: Connection
        /// 答えてよいのは頼みを流した hui だけ
        var listener: Connection
    }

    /// 最後に名乗った hui
    weak var listener: Connection?
    var pending: [UUID: Pending] = [:]
    /// ワーカーのペインと、それを頼んだペイン
    var workers: [UUID: UUID] = [:]
}

/// ワーカーを起こす頼みの取り次ぎ。人に尋ねて起こすのは hui で、huid は上限を見て流すだけ
extension Server {
    static let maxWorkersPerPane = 3

    func handleSpawnListen(from connection: Connection) {
        spawns.listener = connection
    }

    func handleSpawn(_ request: SpawnRequest, from connection: Connection) {
        let refusal = spawnRefusal(for: request)
        // 流した先の hui が切れて listener が消えることもあるので、返事の前に控えておく
        let listener = spawns.listener
        if refusal == nil, let listener {
            spawns.pending[request.id] = SpawnBook.Pending(
                request: request, requester: connection, listener: listener)
        }
        send(try? Frame(.spawnReply, json: SpawnReply(error: refusal)), to: connection)
        // 返事を送れずに切れていれば、頼みはもう取り下げてある
        guard let listener, spawns.pending[request.id] != nil else { return }
        send(try? Frame(.spawnEvent, json: request), to: listener)
    }

    private func spawnRefusal(for request: SpawnRequest) -> String? {
        if let error = request.validationError() { return error }
        if spawns.listener == nil { return "hui is not running" }
        if panes[request.pane] == nil { return "the requesting pane is not a hui pane" }
        if spawns.workers[request.pane] != nil { return "a worker cannot start other workers" }
        if spawns.pending.values.contains(where: { $0.request.pane == request.pane || $0.request.id == request.id }) {
            return "another request from this pane is waiting for an answer"
        }
        if spawns.workers.values.count(where: { $0 == request.pane }) >= Self.maxWorkersPerPane {
            return "this pane already has \(Self.maxWorkersPerPane) workers running; close one first"
        }
        return nil
    }

    func handleSpawnAnswer(_ answer: SpawnAnswer, from connection: Connection) {
        // 答えと取り下げがすれ違うことがあるので、知らない頼みへの答えは捨てる
        guard let pending = spawns.pending[answer.id], pending.listener === connection else { return }
        spawns.pending[answer.id] = nil
        if case .launched(let pane) = answer.outcome { spawns.workers[pane] = pending.request.pane }
        send(try? Frame(.spawnAnswer, json: answer), to: pending.requester)
    }

    func spawnConnectionDidDrop(_ connection: Connection) {
        if spawns.listener === connection { spawns.listener = nil }
        for (id, pending) in spawns.pending {
            if pending.requester === connection {
                withdrawSpawn(id)
            } else if pending.listener === connection {
                failSpawn(id, reason: "hui quit before the request was answered")
            }
        }
    }

    func spawnPaneDidExit(_ pane: UUID) {
        spawns.workers[pane] = nil
        for (id, pending) in spawns.pending where pending.request.pane == pane {
            withdrawSpawn(id)
            send(
                try? Frame(.spawnAnswer, json: SpawnAnswer(id: id, outcome: .failed("the requesting pane was closed"))),
                to: pending.requester)
        }
    }

    private func withdrawSpawn(_ id: UUID) {
        guard let pending = spawns.pending.removeValue(forKey: id) else { return }
        send(try? Frame(.spawnWithdrawn, json: SpawnWithdrawnEvent(id: id)), to: pending.listener)
    }

    private func failSpawn(_ id: UUID, reason: String) {
        guard let pending = spawns.pending.removeValue(forKey: id) else { return }
        send(try? Frame(.spawnAnswer, json: SpawnAnswer(id: id, outcome: .failed(reason))), to: pending.requester)
    }
}
