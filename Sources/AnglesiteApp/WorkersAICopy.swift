import Foundation
import AnglesiteCore

/// Owner copy for a chat turn that Workers AI didn't take.
enum WorkersAICopy {
    static func failure(_ failure: WorkersAI.Failure) -> OwnerFacingCopy.Failure {
        switch failure {
        case .notSignedIn:
            return OwnerFacingCopy.plain(CloudflareTokenMessage.notFoundWithHint)
        case .notAllowed(let detail):
            return OwnerFacingCopy.Failure(summary: CloudflareFailureCopy.signInAgainStep, detail: detail)
        case .dailyLimit(let detail):
            return OwnerFacingCopy.Failure(
                summary: OwnerPhrasing.compose(
                    happened: String(localized: "You've used today's free Workers AI amount."),
                    next: String(localized: "It starts again at midnight UTC. Until then, you can choose another model in Settings.")),
                detail: detail)
        case .busy(let detail):
            return OwnerFacingCopy.Failure(
                summary: OwnerPhrasing.compose(
                    happened: String(localized: "Cloudflare's assistant is busy."),
                    next: String(localized: "Try again in a few minutes.")),
                detail: detail)
        case .refused(let detail):
            return OwnerFacingCopy.Failure(
                summary: OwnerPhrasing.compose(
                    happened: String(localized: "The assistant couldn't start."),
                    safe: String(localized: "Your site is unchanged."),
                    next: String(localized: "Cloudflare refused the request. Show Details has Cloudflare's reason.")),
                detail: detail)
        }
    }
}
