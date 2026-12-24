// The OverSire block in an item body. The daemon writes it. The description editor and Groom keep it out of the text.
enum OverSireBlock {
    static let start = "OverSire block ▾ (OverSire updates this part)"
    static let end = "OverSire block ▴"
    // Items that Cat Eye wrote keep its markers. The next write replaces them.
    static let markers = [(start, end), ("Cat Eye block ▾ (Cat Eye updates this part)", "Cat Eye block ▴")]
}
