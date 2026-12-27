import RenewCore
import SwiftUI

// Keep transitions local. A change to a worker status or timestamp shouldn't
// restart layout animations elsewhere in the window.
extension View {
    func reveal(after delay: Double = 0) -> some View {
        modifier(Reveal(delay: delay))
    }

    func rollingNumber(_ value: Double) -> some View {
        modifier(RollingNumber(value: value))
    }
}

private struct Reveal: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var visible = false
    let delay: Double

    func body(content: Content) -> some View {
        let shown = visible || reduced
        content
            .opacity(shown ? 1 : 0.45)
            .offset(y: shown ? 0 : 10)
            .animation(reduced ? nil : .smooth(duration: 0.32).delay(delay), value: visible)
            .onAppear { visible = true }
    }
}

private struct RollingNumber: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduced
    let value: Double
    func body(content: Content) -> some View {
        content
            .contentTransition(reduced ? .identity : .numericText(value: value))
            .animation(reduced ? nil : .snappy(duration: 0.34), value: value)
    }
}

struct JobStatus: View {
    @ObservedObject var model: Model
    @State private var completed: Job?
    @State private var started: Date?
    @Environment(\.accessibilityReduceMotion) private var reduced
    private var failed: Bool { model.job?.failure == true }

    var body: some View {
        HStack(spacing: 9) {
            if model.busy {
                ProgressView().controlSize(.small).accessibilityHidden(true)
                Text(model.job.flatMap { $0.busy ? $0.label : nil } ?? "准备中…")
                    .contentTransition(.opacity)
                    .animation(reduced ? nil : .smooth(duration: 0.18), value: model.job?.label)
            } else if failed {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                Text(model.job?.label ?? "上次任务未完成").help(model.job?.label ?? "")
            } else if let completed {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.tealInk)
                Text(completed.label).foregroundStyle(Color.tealInk).help(completed.label)
            } else {
                Image(systemName: "clock")
                Text(model.db.checked.map { "上次检查  " + formatted($0) } ?? "尚未检查")
            }
        }.lineLimit(1)
            .onAppear { if model.busy { started = model.job?.when ?? Date() } }
            .onChange(of: model.busy) { _, busy in
                if busy {
                    completed = nil
                    started = model.job.flatMap { $0.busy ? $0.when : nil } ?? Date()
                } else if let started, let job = model.job, !job.failure, !job.busy, job.when >= started {
                    completed = job
                }
            }
            .task(id: completed?.when) {
                guard completed != nil else { return }
                do { try await Task.sleep(for: .seconds(2.2)) } catch { return }
                completed = nil
            }
    }
}
