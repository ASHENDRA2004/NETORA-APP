import Foundation

/// Splits a report into printed pages. Pure layout arithmetic, so it can be tested without rendering.
public enum PageLayout {
    /// One measured piece of a report. Rows of a list share a `section`; when a section continues on a new
    /// page its heading (height `headingHeight` of the section) is repeated there.
    public struct Block: Equatable, Sendable {
        public var height: Double
        /// nil for a stand-alone block (summary, chart, notes).
        public var section: String?
        public init(height: Double, section: String? = nil) {
            self.height = height
            self.section = section
        }
    }

    public struct Placement: Equatable, Sendable {
        /// Index into the blocks passed to `paginate`.
        public var block: Int
        /// True when a section heading (or "continued" heading) must be drawn before this block.
        public var headingBefore: Bool
    }

    /// Packs blocks in order onto pages of `pageHeight` points, with `spacing` between blocks.
    /// A section heading is never left alone at the bottom of a page: it moves with the section's first row.
    /// A block taller than a whole page gets a page of its own.
    public static func paginate(_ blocks: [Block], pageHeight: Double, spacing: Double,
                                headingHeight: (String) -> Double) -> [[Placement]] {
        var pages: [[Placement]] = []
        var current: [Placement] = []
        var used = 0.0
        var previousSection: String?
        for (i, block) in blocks.enumerated() {
            let startsSection = block.section != nil && block.section != previousSection
            func needed(onNewPage: Bool) -> Double {
                let heading = block.section != nil && (startsSection || onNewPage) ? headingHeight(block.section!) + spacing : 0
                let gap = (onNewPage || current.isEmpty) ? 0 : spacing
                return gap + heading + block.height
            }
            if !current.isEmpty && used + needed(onNewPage: false) > pageHeight {
                pages.append(current)
                current = []
                used = 0
            }
            let newPage = current.isEmpty
            used += needed(onNewPage: newPage)
            current.append(Placement(block: i, headingBefore: block.section != nil && (startsSection || newPage)))
            previousSection = block.section
        }
        if !current.isEmpty { pages.append(current) }
        return pages
    }
}
