import Foundation
import Observation

/// The signer's answer to a reviewed draft: scan it, verify it against the draft, send it.
/// Nothing is sent unless every signature verified and carries the opt-in bit (0x21), and
/// Try again sends the very transaction that verified, never a new one.
@MainActor
@Observable
public final class SignedSend {
    public enum Phase {
        case scanning
        case ready(SignedPSBT.Ready)
        case refused(SignedPSBT.Problem)
        case broadcasting
        case sent(txid: String)
        case failed(BroadcastProblem, SignedPSBT.Ready)
    }

    public typealias Broadcast = @MainActor (SignedPSBT.Ready, ServerConfig) async throws(BroadcastProblem) -> String

    public let draft: PSBTDraft
    public private(set) var phase = Phase.scanning
    /// How much of an animated code has been read, once a part of it has.
    public private(set) var progress: Double?
    /// The last code that could not be used; scanning goes on.
    public private(set) var scanProblem: PSBTScanner.Problem?
    private var scanner = PSBTScanner()

    public init(draft: PSBTDraft) {
        self.draft = draft
    }

    #if DEBUG
    /// Debug builds only: a send already at `phase`, as if scanned and sent that far, for the
    /// app's previews and debug screens (DebugScreens.swift).
    public init(draft: PSBTDraft, showing phase: Phase) {
        self.draft = draft
        self.phase = phase
    }
    #endif

    /// Once sending has started there is no way back: only Done, after it is sent.
    public var isFinal: Bool {
        switch phase {
        case .broadcasting, .sent: true
        default: false
        }
    }

    /// One camera frame. Ignored unless scanning.
    public func receive(_ frame: String) {
        guard case .scanning = phase else { return }
        let state = scanner.receive(frame)
        scanProblem = scanner.problem
        switch state {
        case .scanning(let p):
            progress = p
        case .done(let answer):
            do throws(SignedPSBT.Problem) {
                phase = .ready(try SignedPSBT.verify(answer: answer, draft: draft.psbt))
            } catch {
                phase = .refused(error)
            }
        }
    }

    /// Sends what verified: from Ready, or again after a failure. Does nothing otherwise, so
    /// a second tap while sending, or after it was sent, cannot send twice. `broadcast` is the
    /// wallet's, which keeps a send whose outcome is unknown (db-34).
    public func send(to server: ServerConfig, via broadcast: Broadcast) async {
        let ready: SignedPSBT.Ready
        switch phase {
        case .ready(let r), .failed(_, let r): ready = r
        default: return
        }
        phase = .broadcasting
        do throws(BroadcastProblem) {
            phase = .sent(txid: try await broadcast(ready, server))
        } catch {
            phase = .failed(error, ready)
        }
    }

    /// After a refused answer: scan a new one.
    public func scanAgain() {
        guard case .refused = phase else { return }
        scanner = PSBTScanner()
        progress = nil
        scanProblem = nil
        phase = .scanning
    }
}
