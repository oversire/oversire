import Foundation
import OverSireCore

// The domain types live in OverSireCore. This file keeps the Plane and UI parts.

extension ProjectRef {
    init(workspace: String, id: String, key: String? = nil) {
        self.init(account: AccountID(provider: .plane, id: workspace), id: id, key: key)
    }

    var workspace: String { account.id }
}

