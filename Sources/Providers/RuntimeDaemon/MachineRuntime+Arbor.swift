import Foundation
import OverSireCore

/// The Arbor hub of the machine, from the whoami of its daemon (OVERSIRE-1063).
extension MachineRuntime: ArborHosting {
    public func arbor() async -> (base: ArborBase?, refusal: String?) {
        let local = self is LocalMachineRuntime
        do {
            let info = try await cachedWhoami(maxAge: 60).arbor
            return (ArborBase.pick(info, machine: machine, local: local), ArborBase.refusal(info, machine: machine, local: local))
        } catch {
            if let last = lastWhoami()?.arbor {
                return (ArborBase.pick(last, machine: machine, local: local), ArborBase.refusal(last, machine: machine, local: local))
            }
            return (nil, "The daemon on \(machine) does not answer.")
        }
    }
}
