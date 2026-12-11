import AppKit

/// What an action produced, for the result toast.
enum ActionOutcome {
    /// Files were written; `mode` says how they relate to the originals.
    /// `sources` lists which input each output came from when some inputs
    /// failed (`failures` says why); nil means one output per input, in order.
    case files([URL], mode: OutputMode, sources: [URL]? = nil, failures: [String] = [])
    /// Something was put on the clipboard.
    case copied(String)
    /// The action handled its own UI (opened a window, a share sheet…).
    case handled
}

/// How an action's output relates to the file it was run on.
enum OutputMode: Sendable {
    /// The same file, changed (strip, shrink, resize, rotate, edit metadata):
    /// with "Edit files in place" on it goes back into the original.
    case edit
    /// The file in another format (PNG → JPEG): saved next to the original,
    /// which stays unless "Remove originals after converting" is on.
    case convert
    /// Something new (pages, a cut-out, an extracted archive): always added.
    case new
}

/// One slice of the wheel. A slice either runs something or opens a sub-ring.
struct WheelAction: Identifiable {
    typealias Runner = @Sendable ([URL]) async throws -> ActionOutcome

    let id: String
    let title: String
    let symbol: String
    /// Shown in the wheel's centre when the slice is highlighted.
    var detail: String = ""
    var children: [WheelAction] = []
    /// Toast title while running, e.g. "Converting to PNG".
    var progressTitle: String = ""
    var run: Runner?
    /// Runs on the main actor instead of a background task (opens windows etc.).
    var runsOnMain: Bool = false

    var hasChildren: Bool { !children.isEmpty }

    static func group(_ id: String, _ title: String, _ symbol: String, detail: String = "", _ children: [WheelAction]) -> WheelAction {
        WheelAction(id: id, title: title, symbol: symbol, detail: detail, children: children)
    }

    static func leaf(_ id: String, _ title: String, _ symbol: String, detail: String = "", progress: String = "",
                     main: Bool = false, _ run: @escaping Runner) -> WheelAction {
        WheelAction(id: id, title: title, symbol: symbol, detail: detail,
                    progressTitle: progress.isEmpty ? title : progress, run: run, runsOnMain: main)
    }
}

/// Lets a long action report "3 of 10" to the toast.
enum ActionProgress {
    @TaskLocal static var report: (@Sendable (_ done: Int, _ total: Int, _ current: String) -> Void)?
}

/// Errors any action can raise, worded for the toast.
enum ActionError: LocalizedError {
    case unsupported(String)
    case failed(String)
    case needsFFmpeg

    var errorDescription: String? {
        switch self {
        case let .unsupported(what): return what
        case let .failed(why): return why
        #if APP_STORE
        case .needsFFmpeg: return "This format isn't supported in the Mac App Store version."
        #else
        case .needsFFmpeg: return "This needs ffmpeg. Install it with Homebrew: brew install ffmpeg"
        #endif
        }
    }
}
