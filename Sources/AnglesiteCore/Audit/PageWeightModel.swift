import Foundation
import Observation

/// Which page's weight the site window's toolbar chip shows (#2170): the last measurement of the
/// built site, and the page the preview is on.
///
/// Nothing is built for the chip. The site is measured right after a build that happens anyway, a
/// publish or an audit, so the chip is empty until the first one and says when it was measured.
@MainActor
@Observable
public final class PageWeightModel {
    /// The build a measurement came from.
    public enum Origin: Sendable, Equatable {
        /// Measured after the site was published.
        case publish
        /// Measured after the site was audited.
        case audit
    }

    /// One measurement of the whole site.
    public struct Measurement: Sendable, Equatable {
        /// Every page's weight.
        public let weights: PageWeights
        /// The build it came from.
        public let origin: Origin
        /// When it was made.
        public let date: Date
    }

    /// The latest measurement, or `nil` before the first one for the open site.
    public private(set) var measurement: Measurement?
    /// The path of the page the preview shows.
    public private(set) var path = "/"
    private var siteID: String?

    /// Creates an empty model, with no site and nothing measured.
    public init() {}

    /// The weight of the page the preview shows, or `nil` when it hasn't been measured.
    public var page: PageWeights.Page? { measurement?.weights.page(at: path) }

    /// Forgets the previous site's numbers when the window shows another site.
    ///
    /// - Parameter siteID: The open site's id, or `nil` when the window has none.
    public func open(siteID: String?) {
        guard siteID != self.siteID else { return }
        self.siteID = siteID
        measurement = nil
        path = "/"
    }

    /// Follows the preview to another page.
    ///
    /// - Parameter path: The path of the address the preview landed on.
    public func showPage(at path: String) {
        self.path = path
    }

    /// Takes a new measurement.
    ///
    /// - Parameters:
    ///   - weights: Every page's weight.
    ///   - origin: The build it came from.
    ///   - siteID: The site that was measured. A measurement of a site that is no longer open is
    ///     dropped: a publish can outlive its place in the window.
    ///   - date: When it was made.
    public func record(_ weights: PageWeights, from origin: Origin, siteID: String, at date: Date = Date()) {
        guard siteID == self.siteID else { return }
        measurement = Measurement(weights: weights, origin: origin, date: date)
    }
}
