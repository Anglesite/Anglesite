import Foundation

/// The types and properties of [schema.org](https://schema.org) that an owner of a small site uses most. Search
/// engines read this vocabulary.
///
/// The list is a part of the app, so that the inspector works with no connection. It isn't all of schema.org:
/// a name that isn't here can be right, so nothing calls it wrong.
public enum SchemaVocabulary {
    /// The start of each schema.org address.
    public static let base = "https://schema.org/"

    /// What a property takes as its value.
    public enum Value: Sendable, Equatable {
        /// Words or a number.
        case text
        /// A date, a time or a length of time.
        case date
        /// An address, as a link or an image gives it.
        case address
        /// An item of its own, or more than one of these.
        case any
    }

    public struct Property: Sendable, Equatable {
        public let name: String
        public let value: Value
    }

    /// A type that the inspector shows in its menu.
    struct Entry {
        let name: String
        let parents: [String]
        /// Its own properties, the most useful one first. Those of its parents come after them.
        let properties: [String]

        init(_ name: String, _ parents: String, _ properties: String) {
            self.name = name
            self.parents = parents.split(separator: " ").map(String.init)
            self.properties = properties.split(whereSeparator: \.isWhitespace).map(String.init)
        }
    }

    static let entries: [Entry] = [
        Entry("LocalBusiness", "Organization Place", """
            telephone address email url image openingHours openingHoursSpecification priceRange geo paymentAccepted
            """),
        Entry("Restaurant", "LocalBusiness", "servesCuisine hasMenu acceptsReservations"),
        Entry("Store", "LocalBusiness", ""),
        Entry("Organization", "Thing", """
            telephone email address logo founder foundingDate legalName areaServed contactPoint member aggregateRating
            review
            """),
        Entry("Person", "Thing", """
            givenName familyName jobTitle worksFor telephone email address birthDate knowsAbout
            """),
        Entry("Place", "Thing", """
            address geo telephone openingHoursSpecification hasMap photo maximumAttendeeCapacity isAccessibleForFree
            """),
        Entry("PostalAddress", "Thing", "streetAddress addressLocality addressRegion postalCode addressCountry"),
        Entry("GeoCoordinates", "Thing", "latitude longitude"),
        Entry("OpeningHoursSpecification", "Thing", "dayOfWeek opens closes validFrom validThrough"),
        Entry("Event", "Thing", """
            startDate endDate doorTime duration location organizer performer offers eventStatus eventAttendanceMode
            """),
        Entry("Product", "Thing", """
            offers brand sku gtin mpn color material size weight category aggregateRating review
            """),
        Entry("Service", "Thing", "serviceType provider areaServed offers category aggregateRating review"),
        Entry("Offer", "Thing", """
            price priceCurrency availability priceValidUntil itemCondition seller validFrom itemOffered
            """),
        Entry("Review", "CreativeWork", "itemReviewed reviewRating reviewBody"),
        Entry("Rating", "Thing", "ratingValue bestRating worstRating author"),
        Entry("AggregateRating", "Rating", "ratingCount reviewCount itemReviewed"),
        Entry("CreativeWork", "Thing", """
            headline author datePublished dateModified publisher about keywords text inLanguage license aggregateRating
            review
            """),
        Entry("Article", "CreativeWork", "articleBody articleSection wordCount"),
        Entry("BlogPosting", "Article", ""),
        Entry("Book", "CreativeWork", "isbn numberOfPages bookFormat illustrator"),
        Entry("Recipe", "CreativeWork", """
            recipeIngredient recipeInstructions recipeYield prepTime cookTime totalTime recipeCategory recipeCuisine
            nutrition
            """),
        Entry("ImageObject", "CreativeWork", "contentUrl caption thumbnailUrl width height uploadDate"),
        Entry("VideoObject", "CreativeWork", "contentUrl embedUrl thumbnailUrl duration uploadDate caption"),
        Entry("Course", "CreativeWork", "provider hasCourseInstance"),
        Entry("JobPosting", "Thing", """
            title datePosted validThrough hiringOrganization jobLocation employmentType baseSalary
            """),
        Entry("FAQPage", "CreativeWork", "mainEntity"),
        Entry("Question", "CreativeWork", "acceptedAnswer suggestedAnswer"),
        Entry("Answer", "CreativeWork", ""),
        Entry("BreadcrumbList", "Thing", "itemListElement numberOfItems"),
        Entry("ListItem", "Thing", "item position"),
        Entry("Thing", "", "name description url image sameAs alternateName identifier"),
    ]

    /// More specific types, by the type above whose properties they have.
    static let kinds: [String: String] = [
        "CreativeWork": """
            AboutPage Blog Comment ContactPage HowTo HowToStep Menu MobileApplication Movie MusicRecording Painting
            Photograph PodcastEpisode PodcastSeries Sculpture SoftwareApplication WebApplication WebPage WebSite
            """,
        "LocalBusiness": """
            AccountingService AmusementPark AnimalShelter ArchiveOrganization ArtGallery Attorney AutoBodyShop
            AutoDealer AutoRental AutoRepair AutoWash AutomatedTeller AutomotiveBusiness BankOrCreditUnion BeautySalon
            BedAndBreakfast BowlingAlley Campground ChildCare ComedyClub DaySpa Dentist DryCleaningOrLaundry Electrician
            EmergencyService EmploymentAgency EntertainmentBusiness ExerciseGym FinancialService FireStation GasStation
            GeneralContractor GolfCourse GovernmentOffice HVACBusiness HairSalon HealthAndBeautyBusiness HealthClub
            HomeAndConstructionBusiness Hospital Hostel Hotel HousePainter IndividualPhysician InsuranceAgency
            InternetCafe LegalService Library Locksmith LodgingBusiness MedicalBusiness MedicalClinic Motel
            MotorcycleDealer MotorcycleRepair MovieTheater MovingCompany NailSalon NightClub Notary Optician Pharmacy
            Physician PhysiciansOffice Plumber PoliceStation PostOffice ProfessionalService PublicSwimmingPool
            RadioStation RealEstateAgent RecyclingCenter Resort RoofingContractor SelfStorage ShoppingCenter SkiResort
            SportsActivityLocation SportsClub StadiumOrArena TattooParlor TelevisionStation TennisComplex
            TouristInformationCenter TravelAgency VacationRental
            """,
        "Organization": """
            Airline CollegeOrUniversity Corporation DanceGroup EducationalOrganization ElementarySchool
            GovernmentOrganization HighSchool LibrarySystem MiddleSchool MusicGroup NGO NewsMediaOrganization
            OnlineBusiness OnlineStore PerformingGroup Preschool School SportsOrganization SportsTeam TheaterGroup
            """,
        "Store": """
            AutoPartsStore BikeStore BookStore ClothingStore ComputerStore ConvenienceStore DepartmentStore
            ElectronicsStore Florist FurnitureStore GardenStore GroceryStore HardwareStore HobbyShop HomeGoodsStore
            JewelryStore LiquorStore MensClothingStore MobilePhoneStore MovieRentalStore MusicStore OfficeEquipmentStore
            OutletStore PawnShop PetStore ShoeStore SportingGoodsStore TireShop ToyStore WholesaleStore
            """,
        "Restaurant": """
            Bakery BarOrPub Brewery CafeOrCoffeeShop Distillery FastFoodRestaurant FoodEstablishment IceCreamShop Winery
            """,
        "Place": """
            Beach City LandmarksOrHistoricalBuildings Museum MusicVenue Park PerformingArtsTheater TouristAttraction
            """,
        "Event": """
            BroadcastEvent BusinessEvent ChildrensEvent ComedyEvent CourseInstance DanceEvent DeliveryEvent
            EducationEvent EventSeries ExhibitionEvent Festival FoodEvent Hackathon LiteraryEvent MusicEvent
            OnDemandEvent PublicationEvent SaleEvent ScreeningEvent SocialEvent SportsEvent TheaterEvent VisualArtsEvent
            """,
        "Product": """
            Car ProductGroup Vehicle
            """,
        "Service": """
            FoodService
            """,
        "Article": """
            NewsArticle Report SocialMediaPosting TechArticle
            """,
    ]

    private static let textValues = words("""
        addressLocality addressRegion alternateName articleBody articleSection bestRating color email employmentType
        familyName givenName headline isAccessibleForFree isbn latitude legalName longitude maximumAttendeeCapacity
        mpn name numberOfItems numberOfPages openingHours paymentAccepted position postalCode price priceCurrency
        priceRange ratingCount ratingValue recipeCategory recipeCuisine reviewBody reviewCount servesCuisine sku
        streetAddress telephone text title wordCount worstRating
        """)
    private static let dateValues = words("""
        birthDate closes cookTime dateModified datePosted datePublished doorTime endDate foundingDate opens prepTime
        priceValidUntil startDate totalTime uploadDate validFrom validThrough
        """)
    private static let addressValues = words("""
        contentUrl embedUrl hasMap image license logo sameAs thumbnailUrl url
        """)

    private static func words(_ text: String) -> Set<String> {
        Set(text.split(whereSeparator: \.isWhitespace).map(String.init))
    }

    private static let entriesByName = Dictionary(uniqueKeysWithValues: entries.map { ($0.name, $0) })
    private static let parentOfKind: [String: String] = Dictionary(
        uniqueKeysWithValues: kinds.flatMap { parent, names in words(names).map { ($0, parent) } })

    // MARK: - Types

    /// The name of the type at `address`, such as `LocalBusiness`, or `nil` when it isn't one of schema.org.
    public static func typeName(of address: String) -> String? {
        for start in ["https://schema.org/", "http://schema.org/", "https://www.schema.org/", "http://www.schema.org/"]
        where address.lowercased().hasPrefix(start) {
            let name = address.dropFirst(start.count)
            return name.isEmpty || name.contains("/") ? nil : String(name)
        }
        return nil
    }

    /// The address of the type that an owner typed: `LocalBusiness` and `local business` are the one of
    /// schema.org, and a whole address stays as it is. `nil` for a text that can't be a type.
    public static func typeAddress(from text: String) -> String? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if BlockModel.isWholeAddress(text) { return text }
        let name = text.split(whereSeparator: \.isWhitespace).map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined()
        guard name.first?.isLetter == true, name.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else { return nil }
        let known = (entries.map(\.name) + parentOfKind.keys).first { $0.lowercased() == name.lowercased() }
        return base + (known ?? name)
    }

    /// The type `name` and each more general type that it is a kind of, but not Thing, which each type is.
    static func generalTypes(of name: String) -> Set<String> {
        var types: Set<String> = []
        func add(_ name: String) {
            guard name != "Thing", types.insert(name).inserted else { return }
            if let entry = entriesByName[name] { entry.parents.forEach(add) } else if let parent = parentOfKind[name] { add(parent) }
        }
        add(name)
        return types
    }

    /// The types of the menu, by name.
    public static var menuTypes: [String] { entries.map(\.name).filter { !["Thing", "CreativeWork"].contains($0) } }

    // MARK: - Properties

    /// The properties that an item of `types` can have, the most useful ones first. For a type that isn't in
    /// the list they are those that each thing has, and for another vocabulary there are none.
    public static func properties(of types: [String]) -> [Property] {
        var names: [String] = []
        func add(_ name: String) {
            guard let entry = entriesByName[name] ?? parentOfKind[name].flatMap({ entriesByName[$0] }) else { return }
            names += entry.properties
            entry.parents.forEach(add)
        }
        for name in types.compactMap(typeName) {
            add("Thing")
            add(name)
        }
        var seen: Set<String> = []
        // The name is what each thing needs first. The other general ones come last.
        let general = entriesByName["Thing"]?.properties ?? []
        let own = names.filter { !general.contains($0) }
        let all = names.isEmpty ? [] : general.prefix(1) + own + general.dropFirst()
        return all.filter { seen.insert($0).inserted }.map { Property(name: $0, value: value(of: $0)) }
    }

    /// The property `name` of an item of `types`, when the list has it.
    public static func property(_ name: String, of types: [String]) -> Property? {
        properties(of: types).first { $0.name == name }
    }

    private static func value(of name: String) -> Value {
        if textValues.contains(name) { return .text }
        if dateValues.contains(name) { return .date }
        return addressValues.contains(name) ? .address : .any
    }

    /// A name of schema.org as words: `BarOrPub` is "Bar Or Pub".
    public static func words(of name: String) -> String {
        var words = ""
        for (index, character) in zip(name.indices, name) {
            let next = name.index(after: index)
            let startsWord = character.isUppercase && index != name.startIndex
                && (name[name.index(before: index)].isLowercase || (next < name.endIndex && name[next].isLowercase))
            if startsWord { words.append(" ") }
            words.append(words.isEmpty ? Character(character.uppercased()) : character)
        }
        return words
    }
}
