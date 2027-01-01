import AppIntents
import Foundation
import Testing
import AnglesiteTestSupport
@testable import AnglesiteIntents

/// Holds the operation registry to the intents themselves (#2755). `OperationDescriptorTests` pins
/// the declared values; this suite finds an intent that has no descriptor, and a descriptor that
/// says something its intent doesn't do.
extension AppIntentsTests {
    @Suite("OperationInventory")
    struct OperationInventoryTests {
        /// Every intent that builds on the Mac. `EditSiteIntent` is for iPhone and iPad only.
        private static var intents: [any AppIntent.Type] {
            [
                DeploySiteIntent.self, BackupSiteIntent.self, AuditSiteIntent.self, OpenSiteIntent.self,
                OpenPageIntent.self, OpenPostIntent.self,
                SearchContentIntent.self, FindContentByTypeIntent.self, SiteStatusIntent.self,
                PreviewSiteIntent.self, AddPageIntent.self, AddPostIntent.self, AddLinkPostIntent.self,
                EditContentIntent.self, AddTextBlockIntent.self, AddEffectIntent.self, ApplyThemeIntent.self,
                StartDesignInterviewIntent.self, ReviewCopyIntent.self, PlanSocialMediaIntent.self,
                RepurposePostIntent.self, SiteHelpIntent.self, NewSiteIntent.self, MakeQRCodeIntent.self,
                AnalyzeExperimentIntent.self,
                AddBookingIntent.self, AddDonationsIntent.self, AddGiscusIntent.self, AddStoreIntent.self,
                ListDNSRecordsIntent.self, AddDNSRecordIntent.self, DeleteDNSRecordIntent.self,
            ]
        }

        private static func name(_ intent: any AppIntent.Type) -> String { String(describing: intent) }

        @Test("every intent in the source has a descriptor, and every descriptor has an intent")
        func registryCoversTheSource() throws {
            let folder = try packageRepoRoot().appendingPathComponent("Sources/AnglesiteIntents")
            var declared: Set<String> = []
            for file in try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            where file.pathExtension == "swift" {
                let source = try String(contentsOf: file, encoding: .utf8)
                for match in source.matches(of: #/struct (\w+)\s*:\s*(?:AppIntent|OpenIntent)\b/#) {
                    declared.insert(String(match.1))
                }
            }
            #expect(declared == Set(AnglesiteOperations.all.map(\.intentTypeName)))
            #expect(declared.subtracting(["EditSiteIntent"]) == Set(Self.intents.map(Self.name)))
        }

        @Test("a descriptor gives its intent's title and says whether it can be canceled")
        func descriptorsMatchTheIntents() throws {
            for intent in Self.intents {
                let name = Self.name(intent)
                let descriptor = try #require(AnglesiteOperations.descriptor(forIntentTypeName: name), "\(name)")
                #expect(descriptor.displayName == intent.title.key, "\(name) title")
                #expect(descriptor.isCancellable == (intent is any CancellableIntent.Type), "\(name) cancel")
            }
        }

        @Test("an intent that asks also needs an unlocked device, and no other intent does")
        func askingNeedsAnUnlockedDevice() throws {
            for intent in Self.intents {
                let name = Self.name(intent)
                let descriptor = try #require(AnglesiteOperations.descriptor(forIntentTypeName: name), "\(name)")
                #expect(
                    (intent.authenticationPolicy == .requiresAuthentication) == descriptor.requiresConfirmation,
                    "\(name) authenticationPolicy")
            }
        }

        @Test("an operation that changes what visitors see never runs without a question")
        func visibleChangesAsk() {
            // The one that adds something and doesn't ask: a backup goes to the owner's own repository.
            let quiet = AnglesiteOperations.all.filter { $0.sideEffect != .readOnly && !$0.requiresConfirmation }
            #expect(Set(quiet.map(\.operationID)) == ["backup-site"])
        }
    }
}
