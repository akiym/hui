import HuiCore
import os

extension Logger {
    init(category: String) {
        self.init(subsystem: Hui.bundleIdentifier, category: category)
    }
}
