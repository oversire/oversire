import AppKit
import OverSireCore

/// The commands of the Map menu that act on many items (OVERSIRE-1086). The features that run them set their
/// handler at the start of the app: Plan N together (OVERSIRE-1088), Ship N in map order and Add N to the
/// queue (OVERSIRE-1089). The keys are in map order, in upper case, and belong to the project of the map.
enum MapMany {
    /// Plans the keys together in one interactive session. The closure shows the toast or the alert of the result.
    static var planTogether: (([String], ProjectSummary, ProjectSnapshot, NSWindow?) -> Void)?
    /// Puts the keys in the queue with the Ship runbook of the project, in map order.
    static var shipInOrder: (([String], ProjectSummary, NSWindow?) -> Void)?
    /// Puts the keys in the queue with the queue default, in map order.
    static var addToQueue: (([String], ProjectSummary, NSWindow?) -> Void)?
}
