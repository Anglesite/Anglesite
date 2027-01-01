import AnglesiteCore
import Foundation

/// What the inspector calls the types and the properties of schema.org. A name with no entry here shows as
/// the words in it: `servesCuisine` is "Serves Cuisine".
enum MicrodataWords {
    /// What an item is, from the address of its type.
    static func type(_ address: String) -> String {
        guard let name = SchemaVocabulary.typeName(of: address) else { return address }
        return switch name {
        case "LocalBusiness": String(localized: "Local Business")
        case "Restaurant": String(localized: "Restaurant")
        case "Store": String(localized: "Store", comment: "Microdata: a shop.")
        case "Organization": String(localized: "Organization")
        case "Person": String(localized: "Person")
        case "Place": String(localized: "Place or Venue")
        case "PostalAddress": String(localized: "Postal Address")
        case "GeoCoordinates": String(localized: "Map Position")
        case "OpeningHoursSpecification": String(localized: "Opening Hours")
        case "Event": String(localized: "Event")
        case "Product": String(localized: "Product")
        case "Service": String(localized: "Service")
        case "Offer": String(localized: "Offer", comment: "Microdata: a price and the terms of a sale.")
        case "Review": String(localized: "Review")
        case "Rating": String(localized: "Rating")
        case "AggregateRating": String(localized: "Average Rating")
        case "Article": String(localized: "Article")
        case "BlogPosting": String(localized: "Blog Post")
        case "Book": String(localized: "Book")
        case "Recipe": String(localized: "Recipe")
        case "ImageObject": String(localized: "Image")
        case "VideoObject": String(localized: "Video")
        case "Course": String(localized: "Course")
        case "JobPosting": String(localized: "Job Opening")
        case "FAQPage": String(localized: "Questions and Answers")
        case "Question": String(localized: "Question")
        case "Answer": String(localized: "Answer")
        case "BreadcrumbList": String(localized: "Path to This Page")
        case "ListItem": String(localized: "List Item")
        default: SchemaVocabulary.words(of: name)
        }
    }

    /// What an item of `types` is, and "Item" when it has none.
    static func item(_ types: [String]) -> String {
        types.isEmpty ? String(localized: "Item", comment: "Microdata: a thing that the page describes.")
            : types.map(type).formatted(.list(type: .and, width: .narrow))
    }

    /// What a property is, from its name.
    static func property(_ name: String) -> String {
        switch name {
        case "name": String(localized: "Name")
        case "description": String(localized: "Description")
        case "url": String(localized: "Web Address")
        case "image": String(localized: "Image")
        case "sameAs": String(localized: "Profile on Another Site")
        case "alternateName": String(localized: "Other Name")
        case "telephone": String(localized: "Phone Number")
        case "email": String(localized: "Email Address")
        case "address": String(localized: "Postal Address")
        case "streetAddress": String(localized: "Street and Number")
        case "addressLocality": String(localized: "City")
        case "addressRegion": String(localized: "State or Region")
        case "postalCode": String(localized: "ZIP or Postal Code")
        case "addressCountry": String(localized: "Country")
        case "geo": String(localized: "Map Position")
        case "openingHours": String(localized: "Opening Hours")
        case "openingHoursSpecification": String(localized: "Detailed Opening Hours")
        case "priceRange": String(localized: "Price Range")
        case "servesCuisine": String(localized: "Kind of Food")
        case "hasMenu": String(localized: "Food Menu")
        case "startDate": String(localized: "Start Date")
        case "endDate": String(localized: "End Date")
        case "location": String(localized: "Place or Venue")
        case "organizer": String(localized: "Organizer")
        case "performer": String(localized: "Performer")
        case "offers": String(localized: "Offer", comment: "Microdata: a price and the terms of a sale.")
        case "price": String(localized: "Price")
        case "priceCurrency": String(localized: "Currency")
        case "availability": String(localized: "Availability")
        case "brand": String(localized: "Brand")
        case "sku": String(localized: "Item Number")
        case "gtin": String(localized: "Barcode Number")
        case "headline": String(localized: "Headline")
        case "author": String(localized: "Author")
        case "datePublished": String(localized: "Published")
        case "dateModified": String(localized: "Last Changed")
        case "itemReviewed": String(localized: "What Is Reviewed")
        case "reviewRating": String(localized: "Rating")
        case "aggregateRating": String(localized: "Average Rating")
        case "ratingValue": String(localized: "Rating Value")
        case "recipeIngredient": String(localized: "Ingredient")
        case "recipeInstructions": String(localized: "Instructions")
        case "recipeYield": String(localized: "Servings")
        case "jobTitle": String(localized: "Job Title")
        case "givenName": String(localized: "First Name")
        case "familyName": String(localized: "Last Name")
        default: BlockModel.isWholeAddress(name) ? name : SchemaVocabulary.words(of: name)
        }
    }

    /// What is wrong, and how to correct it.
    static func text(for problem: MicrodataProblem) -> String {
        switch problem {
        case .needsItem(let attribute):
            String(localized: "This element has “\(attribute.rawValue)”, but it isn't an item. Choose what it is, or remove this.")
        case .idNeedsType:
            String(localized: "This item has an address of its own, but no type. Choose what it is.")
        case .typeIsNotAnAddress(let type):
            String(localized: "“\(type)” isn't a complete type. Choose what this element is again.")
        case .typesDoNotMatch:
            String(localized: "This item has types from two different vocabularies, and search engines read one. Choose what it is again.")
        case .missingReference(let id):
            String(localized: "No element on this page has the ID “\(id)”.")
        case .belongsToNoItem:
            String(localized: "This property belongs to no item, so search engines ignore it. Select the element around it, and choose what that is.")
        case .invalidProperty(let name):
            String(localized: "“\(name)” can't be the name of a property, because it contains a period or a colon.")
        case .needsAddress(let name):
            String(localized: "\(property(name)) must be an address. Use it on a link or an image.")
        case .givesAddress(let name):
            String(localized: "Search engines read the address of this element as the value of \(property(name)), not its words. Use this property on the element around it.")
        case .needsDate(let name):
            String(localized: "Search engines can't read \(property(name)) from these words. They need the exact date or time, such as 2027-01-31 or 19:30.")
        case .noValue(let attribute):
            String(localized: "This element has no “\(attribute)”, so the property has no value.")
        }
    }

    /// That the page says two different things, and what to do.
    static func text(for difference: PageFacts.Difference) -> String {
        String(localized: "Your site already tells search engines that \(property(difference.property)) is “\(difference.value)”. Make the two the same.")
    }
}
