import Testing
@testable import AnglesiteCore

@Suite struct PackageJSONDependenciesTests {
    static let fixture = """
    {
      "name": "anglesite-site",
      "type": "module",
      "version": "0.0.1",
      "dependencies": {
        "@astrojs/rss": "^4.0.0",
        "astro": "^5.0.0"
      },
      "devDependencies": {
        "typescript": "^5.9.3"
      }
    }
    """

    @Test func extractsBothDependencySections() throws {
        let deps = try PackageJSONDependencies.extract(from: Self.fixture)
        #expect(deps == ["@astrojs/rss": "^4.0.0", "astro": "^5.0.0", "typescript": "^5.9.3"])
    }

    @Test func throwsOnInvalidJSON() {
        #expect(throws: PackageJSONDependencies.ExtractionError.self) {
            _ = try PackageJSONDependencies.extract(from: "not json")
        }
    }

    @Test func extractsEmptyMapWhenNoDependencySectionsPresent() throws {
        let deps = try PackageJSONDependencies.extract(from: "{\"name\": \"x\"}")
        #expect(deps.isEmpty)
    }

    @Test func applyRewritesOnlyTheAcceptedPackagesRangeString() {
        let offers = [DependencyUpdateOffer(name: "astro", currentRange: "^5.0.0", offeredRange: "^6.4.8")]
        let updated = PackageJSONDependencies.apply(offers, to: Self.fixture)
        #expect(updated.contains("\"astro\": \"^6.4.8\""))
        #expect(!updated.contains("\"astro\": \"^5.0.0\""))
        // Untouched: everything else, including formatting and the other dependency.
        #expect(updated.contains("\"@astrojs/rss\": \"^4.0.0\""))
        #expect(updated.contains("\"typescript\": \"^5.9.3\""))
        #expect(updated.contains("\"version\": \"0.0.1\""))
    }

    @Test func applyWithNoOffersReturnsTheTextUnchanged() {
        #expect(PackageJSONDependencies.apply([], to: Self.fixture) == Self.fixture)
    }

    @Test func applyIsSafeWhenThePackageNameIsNotPresent() {
        let offers = [DependencyUpdateOffer(name: "does-not-exist", currentRange: "^1.0.0", offeredRange: "^2.0.0")]
        #expect(PackageJSONDependencies.apply(offers, to: Self.fixture) == Self.fixture)
    }

    @Test func applyNeverTouchesAColldingTopLevelKeyOutsideTheDependencySections() {
        // "astro" collides with a script's *value* here, not just a key — apply
        // must only ever touch the quoted key `"astro":`, and only within the
        // dependencies/devDependencies spans, never inside "scripts".
        let textWithCollision = """
        {
          "name": "anglesite-site",
          "scripts": {
            "dev": "astro dev",
            "astro": "astro --help"
          },
          "dependencies": {
            "astro": "^5.0.0"
          }
        }
        """
        let offers = [DependencyUpdateOffer(name: "astro", currentRange: "^5.0.0", offeredRange: "^6.4.8")]
        let updated = PackageJSONDependencies.apply(offers, to: textWithCollision)
        #expect(updated.contains("\"dependencies\": {\n    \"astro\": \"^6.4.8\"\n  }"))
        // The scripts section's "astro" key/value is completely untouched.
        #expect(updated.contains("\"astro\": \"astro --help\""))
        #expect(updated.contains("\"dev\": \"astro dev\""))
    }

    @Test func applyUpdatesAPackageNamePresentInBothSections() {
        let textWithBoth = """
        {
          "dependencies": {
            "shared-pkg": "^1.0.0"
          },
          "devDependencies": {
            "shared-pkg": "^1.0.0"
          }
        }
        """
        let offers = [DependencyUpdateOffer(name: "shared-pkg", currentRange: "^1.0.0", offeredRange: "^2.0.0")]
        let updated = PackageJSONDependencies.apply(offers, to: textWithBoth)
        let occurrences = updated.components(separatedBy: "\"shared-pkg\": \"^2.0.0\"").count - 1
        #expect(occurrences == 2)
        #expect(!updated.contains("^1.0.0"))
    }

    @Test func extractSectionsKeepsDependenciesAndDevDependenciesSeparate() throws {
        let sections = try PackageJSONDependencies.extractSections(from: Self.fixture)
        #expect(sections.dependencies == ["@astrojs/rss": "^4.0.0", "astro": "^5.0.0"])
        #expect(sections.devDependencies == ["typescript": "^5.9.3"])
    }

    @Test func extractSectionsThrowsOnInvalidJSON() {
        #expect(throws: PackageJSONDependencies.ExtractionError.self) {
            _ = try PackageJSONDependencies.extractSections(from: "not json")
        }
    }

    @Test func applyAdditionsInsertsANewEntryMatchingExistingIndentation() {
        let offers = [DependencyAdditionOffer(name: "astro-embed", offeredRange: "^0.13.0", section: .dependencies)]
        let updated = PackageJSONDependencies.applyAdditions(offers, to: Self.fixture)
        #expect(updated.contains("\"dependencies\": {\n    \"astro-embed\": \"^0.13.0\",\n    \"@astrojs/rss\": \"^4.0.0\",\n    \"astro\": \"^5.0.0\"\n  }"))
    }

    @Test func applyAdditionsTargetsTheDevDependenciesSectionWhenSpecified() {
        let offers = [DependencyAdditionOffer(name: "html-validate", offeredRange: "^11.6.0", section: .devDependencies)]
        let updated = PackageJSONDependencies.applyAdditions(offers, to: Self.fixture)
        #expect(updated.contains("\"devDependencies\": {\n    \"html-validate\": \"^11.6.0\",\n    \"typescript\": \"^5.9.3\"\n  }"))
        // dependencies section untouched
        #expect(updated.contains("\"dependencies\": {\n    \"@astrojs/rss\": \"^4.0.0\",\n    \"astro\": \"^5.0.0\"\n  }"))
    }

    @Test func applyAdditionsUsesADefaultIndentForAnEmptySection() {
        let text = """
        {
          "dependencies": {}
        }
        """
        let offers = [DependencyAdditionOffer(name: "astro-embed", offeredRange: "^0.13.0", section: .dependencies)]
        let updated = PackageJSONDependencies.applyAdditions(offers, to: text)
        #expect(updated.contains("\"dependencies\": {\n  \"astro-embed\": \"^0.13.0\"\n}"))
    }

    /// #2773: a new Astro project has no `devDependencies`.
    @Test func applyAdditionsMakesASectionThatIsAbsent() {
        let text = """
        {
          "name": "blog",
          "dependencies": {
            "astro": "^7.0.0"
          }
        }
        """
        let offers = ["cf", "vitest"].map {
            DependencyAdditionOffer(name: $0, offeredRange: "1.2.0", section: .devDependencies)
        }
        #expect(PackageJSONDependencies.applyAdditions(offers, to: text) == """
        {
          "name": "blog",
          "dependencies": {
            "astro": "^7.0.0"
          },
          "devDependencies": {
            "vitest": "1.2.0",
            "cf": "1.2.0"
          }
        }
        """)
    }

    @Test(arguments: [#"{ "devDependencies": "none" }"#, "not JSON", "[]"])
    func applyAdditionsSkipsAFileWithNoPlaceForTheSection(text: String) {
        let offers = [DependencyAdditionOffer(name: "cf", offeredRange: "1.2.0", section: .devDependencies)]
        #expect(PackageJSONDependencies.applyAdditions(offers, to: text) == text)
    }

    @Test func applyAdditionsHandlesMultipleOffersToTheSameSection() {
        let text = """
        {
          "dependencies": {
            "astro": "^5.0.0"
          }
        }
        """
        let offers = [
            DependencyAdditionOffer(name: "astro-embed", offeredRange: "^0.13.0", section: .dependencies),
            DependencyAdditionOffer(name: "@tgwf/co2", offeredRange: "^0.19.0", section: .dependencies),
        ]
        let updated = PackageJSONDependencies.applyAdditions(offers, to: text)
        #expect(updated.contains("\"astro-embed\": \"^0.13.0\""))
        #expect(updated.contains("\"@tgwf/co2\": \"^0.19.0\""))
        #expect(updated.contains("\"astro\": \"^5.0.0\""))
    }

    @Test func applyAdditionsWithNoOffersReturnsTheTextUnchanged() {
        #expect(PackageJSONDependencies.applyAdditions([], to: Self.fixture) == Self.fixture)
    }

    @Test func applyOperatesOnlyOnTheTopLevelDependenciesSectionNotANestedOneWithTheSameKeyName() {
        // A nested object reusing "dependencies" as a key name (e.g. npm's
        // "overrides" field) appears *before* the real top-level section here,
        // so a naive first-match-anywhere search would find it instead of the
        // real one.
        let textWithNestedCollision = """
        {
          "name": "anglesite-site",
          "overrides": {
            "dependencies": {
              "astro": "^1.2.3"
            }
          },
          "dependencies": {
            "astro": "^5.0.0"
          },
          "devDependencies": {
            "typescript": "^5.9.3"
          }
        }
        """
        let offers = [DependencyUpdateOffer(name: "astro", currentRange: "^5.0.0", offeredRange: "^6.4.8")]
        let updated = PackageJSONDependencies.apply(offers, to: textWithNestedCollision)
        #expect(updated.contains("\"dependencies\": {\n    \"astro\": \"^6.4.8\"\n  }"))
        // The nested "overrides.dependencies" object is a different key entirely — untouched.
        #expect(updated.contains("\"overrides\": {\n    \"dependencies\": {\n      \"astro\": \"^1.2.3\"\n    }\n  }"))
    }

    @Test func applyAdditionsOperatesOnlyOnTheTopLevelDevDependenciesSectionNotANestedOneWithTheSameKeyName() {
        // Same collision risk as `apply`, but higher-impact: an insertion into
        // the wrong nested object succeeds silently — no error, no test
        // failure — and would keep landing there on every future offer.
        let textWithNestedCollision = """
        {
          "name": "anglesite-site",
          "overrides": {
            "devDependencies": {
              "typescript": "^4.0.0"
            }
          },
          "dependencies": {
            "astro": "^5.0.0"
          },
          "devDependencies": {
            "typescript": "^5.9.3"
          }
        }
        """
        let offers = [DependencyAdditionOffer(name: "html-validate", offeredRange: "^11.6.0", section: .devDependencies)]
        let updated = PackageJSONDependencies.applyAdditions(offers, to: textWithNestedCollision)
        #expect(updated.contains("\"devDependencies\": {\n    \"html-validate\": \"^11.6.0\",\n    \"typescript\": \"^5.9.3\"\n  }"))
        // The nested "overrides.devDependencies" object is untouched — no insertion there.
        #expect(updated.contains("\"overrides\": {\n    \"devDependencies\": {\n      \"typescript\": \"^4.0.0\"\n    }\n  }"))
    }

    @Test func applyAdditionsSkipsAnOfferWhoseNameAlreadyExistsInTheTargetSection() {
        // "astro" is already a key in `dependencies` in the fixture. Inserting it
        // again would produce two `"astro": ...` keys in the same JSON object —
        // parseable (last one wins) but semantically corrupted, and this function
        // is public so it must defend against a stale/duplicate offer regardless
        // of caller discipline (#1108 review).
        let offers = [DependencyAdditionOffer(name: "astro", offeredRange: "^99.0.0", section: .dependencies)]
        let updated = PackageJSONDependencies.applyAdditions(offers, to: Self.fixture)
        #expect(updated.components(separatedBy: "\"astro\"").count - 1 == 1)
        #expect(!updated.contains("^99.0.0"))
    }

    // MARK: - #2673: overrides

    private static let templateOverrides = [
        DependencyOverrideOffer(key: "@astroanimate/core", value: .nested(["astro": .range("$astro")])),
        DependencyOverrideOffer(key: "ws@8", value: .range("^8.23.1")),
    ]

    @Test func extractOverridesReadsRangesAndNestedOverrides() throws {
        let overrides = try PackageJSONDependencies.extractOverrides(from: """
        { "overrides": { "@astroanimate/core": { "astro": "$astro" }, "zod": "^4.6.6", "broken": 4 } }
        """)
        #expect(overrides == [
            "@astroanimate/core": .nested(["astro": .range("$astro")]),
            "zod": .range("^4.6.6"),
        ])
        #expect(try PackageJSONDependencies.extractOverrides(from: Self.fixture).isEmpty)
    }

    @Test func extractDeclaredRangesReadsEverySectionNpmInstallsFrom() throws {
        let ranges = try PackageJSONDependencies.extractDeclaredRanges(from: """
        {
          "dependencies": { "a": "1" }, "devDependencies": { "b": "2" },
          "optionalDependencies": { "c": "3" }, "peerDependencies": { "d": "4" }
        }
        """)
        #expect(ranges == ["a": "1", "b": "2", "c": "3", "d": "4"])
    }

    /// Golden: every existing line stays as it was, but for the comma after the last entry.
    @Test func applyOverridesAppendsToAnExistingSectionAndChangesNothingElse() {
        let text = """
        {
          "name": "site",
          "overrides": {
            "svgo": {
              "css-select": "^7.0.0"
            }
          },
          "dependencies": {
            "astro": "^7.5.1"
          }
        }

        """
        #expect(PackageJSONDependencies.applyOverrides(Self.templateOverrides, to: text) == """
        {
          "name": "site",
          "overrides": {
            "svgo": {
              "css-select": "^7.0.0"
            },
            "@astroanimate/core": {
              "astro": "$astro"
            },
            "ws@8": "^8.23.1"
          },
          "dependencies": {
            "astro": "^7.5.1"
          }
        }

        """)
    }

    @Test func applyOverridesMakesTheSectionAtTheEndWhenThereIsNone() {
        #expect(PackageJSONDependencies.applyOverrides(Self.templateOverrides, to: Self.fixture) == """
        {
          "name": "anglesite-site",
          "type": "module",
          "version": "0.0.1",
          "dependencies": {
            "@astrojs/rss": "^4.0.0",
            "astro": "^5.0.0"
          },
          "devDependencies": {
            "typescript": "^5.9.3"
          },
          "overrides": {
            "@astroanimate/core": {
              "astro": "$astro"
            },
            "ws@8": "^8.23.1"
          }
        }
        """)
    }

    @Test(arguments: [
        "{ \"overrides\": {} }", "{}", "{\n\t\"overrides\": {\n\t}\n}",
        "{\r\n  \"name\": \"x\"\r\n}\r\n", "{\"dependencies\":{\"overrides\":\"^1.0.0\"}}",
    ])
    func applyOverridesLeavesValidJSONWhateverTheLayout(text: String) throws {
        let updated = PackageJSONDependencies.applyOverrides(Self.templateOverrides, to: text)
        let landed = try PackageJSONDependencies.extractOverrides(from: updated)
        #expect(landed == Dictionary(uniqueKeysWithValues: Self.templateOverrides.map { ($0.key, $0.value) }))
        // A second pass finds both there.
        #expect(PackageJSONDependencies.applyOverrides(Self.templateOverrides, to: updated) == updated)
    }

    @Test func applyOverridesNeverReplacesAValueOrANonObjectSection() {
        let own = "{ \"overrides\": { \"ws@8\": \"8.0.0\" } }"
        #expect(PackageJSONDependencies.applyOverrides([Self.templateOverrides[1]], to: own) == own)
        let notAnObject = "{ \"overrides\": null }"
        #expect(PackageJSONDependencies.applyOverrides(Self.templateOverrides, to: notAnObject) == notAnObject)
    }
}
