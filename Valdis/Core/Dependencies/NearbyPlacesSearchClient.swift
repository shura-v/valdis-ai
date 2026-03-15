import CoreLocation
import Dependencies
import Foundation
import Logging
@preconcurrency import MapKit
import XCTestDynamicOverlay

struct NearbyPlacesSearchRequest: Sendable, Equatable {
    let query: String
    let category: String?
    let minRadiusMeters: Double
    let maxRadiusMeters: Double
    let origin: CurrentLocationFix
}

struct NearbyPlacesSearchItem: Sendable, Equatable {
    let name: String
    let address: String?
    let distanceMeters: Double
    let category: String?
}

struct NearbyPlacesSearchClient: Sendable {
    var search: @Sendable (NearbyPlacesSearchRequest) async throws -> [NearbyPlacesSearchItem]
}

extension NearbyPlacesSearchClient {
    private static let logger = Logger(label: "NearbyPlacesSearchClient")
    private static let pointsOfInterestResultLimit = 6
    private static let naturalLanguageResultLimit = 4

    struct SearchAttempt: Sendable {
        let strategy: String
        let items: [NearbyPlacesSearchItem]?
        let error: AppError?
    }

    enum SearchStrategy: Equatable, Sendable {
        case pointsOfInterest(MKPointOfInterestCategory)
        case naturalLanguage(String)
    }

    static let unimplemented = Self(
        search: { _ in
            XCTFail("NearbyPlacesSearchClient.search is unimplemented")
            throw CancellationError()
        }
    )

    static let live = Self(
        search: { request in
            try await searchLive(request: request)
        }
    )

    @MainActor
    private static func searchLive(
        request: NearbyPlacesSearchRequest
    ) async throws -> [NearbyPlacesSearchItem] {
        let center = CLLocationCoordinate2D(
            latitude: request.origin.latitude,
            longitude: request.origin.longitude
        )
        let originLocation = CLLocation(
            latitude: request.origin.latitude,
            longitude: request.origin.longitude
        )

        do {
            var pointsOfInterestAttempt: SearchAttempt?
            if let pointOfInterestCategory = mappedPointOfInterestCategory(for: request.category) {
                pointsOfInterestAttempt = try await executeSearchAttempt(
                    strategy: "points_of_interest",
                    query: request.query,
                    category: request.category,
                    operation: {
                        try await performPointsOfInterestSearch(
                            request: request,
                            center: center,
                            originLocation: originLocation,
                            pointOfInterestCategory: pointOfInterestCategory
                        )
                    }
                )
            }

            var naturalLanguageAttempt: SearchAttempt?
            let query = request.query.trimmingCharacters(in: .whitespacesAndNewlines)
            if query.isEmpty == false {
                naturalLanguageAttempt = try await executeSearchAttempt(
                    strategy: "natural_language",
                    query: request.query,
                    category: request.category,
                    operation: {
                        try await performNaturalLanguageSearch(
                            request: request,
                            center: center,
                            originLocation: originLocation,
                            naturalLanguageQuery: query
                        )
                    }
                )
            }

            return try finalizeSearchResults(
                pointsOfInterestAttempt: pointsOfInterestAttempt,
                naturalLanguageAttempt: naturalLanguageAttempt
            )
        } catch is CancellationError {
            logger.warning(
                "MapKit nearby search cancelled",
                metadata: [
                    "query": .string(request.query),
                    "category": .string(request.category ?? "")
                ]
            )
            throw CancellationError()
        }
    }

    @MainActor
    private static func executeSearchAttempt(
        strategy: String,
        query: String,
        category: String?,
        operation: () async throws -> [NearbyPlacesSearchItem]
    ) async throws -> SearchAttempt {
        do {
            return SearchAttempt(
                strategy: strategy,
                items: try await operation(),
                error: nil
            )
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            let appError = searchError(from: error)
            logger.error(
                "MapKit nearby search path failed",
                metadata: [
                    "query": .string(query),
                    "category": .string(category ?? ""),
                    "strategy": .string(strategy),
                    "appErrorCode": .string(appError.code.stableCode),
                    "reason": .string(appError.details?.entries["reason"] ?? "")
                ]
            )
            return SearchAttempt(
                strategy: strategy,
                items: nil,
                error: appError
            )
        }
    }

    static func finalizeSearchResults(
        pointsOfInterestAttempt: SearchAttempt?,
        naturalLanguageAttempt: SearchAttempt?
    ) throws -> [NearbyPlacesSearchItem] {
        let pointsOfInterestItems = pointsOfInterestAttempt?.items ?? []
        let naturalLanguageItems = naturalLanguageAttempt?.items ?? []

        if pointsOfInterestItems.isEmpty == false || naturalLanguageItems.isEmpty == false {
            return concatenateSearchResults(
                pointsOfInterestItems: pointsOfInterestItems,
                naturalLanguageItems: naturalLanguageItems
            )
        }

        if let error = pointsOfInterestAttempt?.error ?? naturalLanguageAttempt?.error {
            throw error
        }

        return []
    }

    static func searchPlan(for request: NearbyPlacesSearchRequest) -> [SearchStrategy] {
        var strategies: [SearchStrategy] = []

        if let pointOfInterestCategory = mappedPointOfInterestCategory(for: request.category) {
            strategies.append(.pointsOfInterest(pointOfInterestCategory))
        }

        let query = request.query.trimmingCharacters(in: .whitespacesAndNewlines)
        if query.isEmpty == false {
            strategies.append(.naturalLanguage(query))
        }

        return strategies
    }

    @MainActor
    private static func performPointsOfInterestSearch(
        request: NearbyPlacesSearchRequest,
        center: CLLocationCoordinate2D,
        originLocation: CLLocation,
        pointOfInterestCategory: MKPointOfInterestCategory
    ) async throws -> [NearbyPlacesSearchItem] {
        logger.info(
            "Starting MapKit nearby points-of-interest search",
            metadata: searchStartMetadata(
                request: request,
                naturalLanguageQuery: nil,
                strategy: "points_of_interest",
                pointOfInterestCategory: normalizedCategory(pointOfInterestCategory)
            )
        )
        let pointsRequest = MKLocalPointsOfInterestRequest(
            center: center,
            radius: request.maxRadiusMeters
        )
        pointsRequest.pointOfInterestFilter = MKPointOfInterestFilter(
            including: [pointOfInterestCategory]
        )
        let response = try await MKLocalSearch(request: pointsRequest).start()
        return normalizeResponseItems(
            response.mapItems,
            request: request,
            originLocation: originLocation,
            strategy: "points_of_interest"
        )
    }

    @MainActor
    private static func performNaturalLanguageSearch(
        request: NearbyPlacesSearchRequest,
        center: CLLocationCoordinate2D,
        originLocation: CLLocation,
        naturalLanguageQuery: String
    ) async throws -> [NearbyPlacesSearchItem] {
        let searchRequest = MKLocalSearch.Request()
        searchRequest.naturalLanguageQuery = naturalLanguageQuery
        searchRequest.region = MKCoordinateRegion(
            center: center,
            latitudinalMeters: request.maxRadiusMeters,
            longitudinalMeters: request.maxRadiusMeters
        )
        searchRequest.resultTypes = .pointOfInterest

        logger.info(
            "Starting MapKit nearby search",
            metadata: searchStartMetadata(
                request: request,
                naturalLanguageQuery: naturalLanguageQuery,
                strategy: "natural_language",
                pointOfInterestCategory: nil
            )
        )
        let response = try await MKLocalSearch(request: searchRequest).start()
        return normalizeResponseItems(
            response.mapItems,
            request: request,
            originLocation: originLocation,
            strategy: "natural_language"
        )
    }

    @MainActor
    static func normalizeResponseItems(
        _ mapItems: [MKMapItem],
        request: NearbyPlacesSearchRequest,
        originLocation: CLLocation,
        strategy: String
    ) -> [NearbyPlacesSearchItem] {
        for (index, item) in mapItems.prefix(5).enumerated() {
            let distanceMeters = distanceMeters(
                from: item.placemark,
                origin: originLocation
            )
            logger.info(
                "MapKit nearby search raw candidate",
                metadata: [
                    "rank": .stringConvertible(index + 1),
                    "query": .string(request.query),
                    "category": .string(request.category ?? ""),
                    "strategy": .string(strategy),
                    "name": .string(item.name ?? ""),
                    "address": .string(formattedAddress(from: item.placemark) ?? ""),
                    "categoryNormalized": .string(normalizedCategory(item.pointOfInterestCategory) ?? ""),
                    "distanceMeters": .stringConvertible(distanceMeters)
                ]
            )
        }

        let items = filterItemsByRadius(
            sortByDistance(mapItems.compactMap { item in
                guard let name = normalizedName(from: item) else {
                    return nil
                }

                let distanceMeters = distanceMeters(
                    from: item.placemark,
                    origin: originLocation
                )

                return NearbyPlacesSearchItem(
                    name: name,
                    address: formattedAddress(from: item.placemark),
                    distanceMeters: distanceMeters,
                    category: normalizedCategory(item.pointOfInterestCategory)
                )
            }),
            minRadiusMeters: request.minRadiusMeters,
            maxRadiusMeters: request.maxRadiusMeters
        )
        logger.info(
            "MapKit nearby search finished",
            metadata: [
                "query": .string(request.query),
                "category": .string(request.category ?? ""),
                "strategy": .string(strategy),
                "mapItemCount": .stringConvertible(mapItems.count),
                "normalizedItemCount": .stringConvertible(items.count)
            ]
        )
        return items
    }

    private static func searchStartMetadata(
        request: NearbyPlacesSearchRequest,
        naturalLanguageQuery: String?,
        strategy: String,
        pointOfInterestCategory: String?
    ) -> Logger.Metadata {
        var metadata: Logger.Metadata = [
            "query": .string(request.query),
            "category": .string(request.category ?? ""),
            "strategy": .string(strategy),
            "minRadiusMeters": .stringConvertible(request.minRadiusMeters),
            "maxRadiusMeters": .stringConvertible(request.maxRadiusMeters),
            "originLatitude": .stringConvertible(request.origin.latitude),
            "originLongitude": .stringConvertible(request.origin.longitude),
            "originHorizontalAccuracy": .stringConvertible(request.origin.horizontalAccuracy)
        ]
        if let naturalLanguageQuery {
            metadata["naturalLanguageQuery"] = .string(naturalLanguageQuery)
        }
        if let pointOfInterestCategory {
            metadata["pointOfInterestCategory"] = .string(pointOfInterestCategory)
        }
        return metadata
    }

    static func mappedPointOfInterestCategory(
        for categoryLabel: String?
    ) -> MKPointOfInterestCategory? {
        guard let categoryLabel else {
            return nil
        }

        return switch categoryLabel
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: "-", with: "_")
            .replacingOccurrences(of: " ", with: "_")
        {
        case "animal_service":
            MKPointOfInterestCategory.animalService
        case "airport":
            MKPointOfInterestCategory.airport
        case "amusement_park":
            MKPointOfInterestCategory.amusementPark
        case "aquarium":
            MKPointOfInterestCategory.aquarium
        case "atm":
            MKPointOfInterestCategory.atm
        case "automotive_repair":
            MKPointOfInterestCategory.automotiveRepair
        case "bakery":
            MKPointOfInterestCategory.bakery
        case "bank":
            MKPointOfInterestCategory.bank
        case "baseball":
            MKPointOfInterestCategory.baseball
        case "basketball":
            MKPointOfInterestCategory.basketball
        case "beach":
            MKPointOfInterestCategory.beach
        case "beauty":
            MKPointOfInterestCategory.beauty
        case "bowling":
            MKPointOfInterestCategory.bowling
        case "brewery":
            MKPointOfInterestCategory.brewery
        case "cafe":
            MKPointOfInterestCategory.cafe
        case "campground":
            MKPointOfInterestCategory.campground
        case "car_rental":
            MKPointOfInterestCategory.carRental
        case "castle":
            MKPointOfInterestCategory.castle
        case "convention_center":
            MKPointOfInterestCategory.conventionCenter
        case "distillery":
            MKPointOfInterestCategory.distillery
        case "ev_charger":
            MKPointOfInterestCategory.evCharger
        case "fairground":
            MKPointOfInterestCategory.fairground
        case "fire_station":
            MKPointOfInterestCategory.fireStation
        case "fishing":
            MKPointOfInterestCategory.fishing
        case "fitness_center":
            MKPointOfInterestCategory.fitnessCenter
        case "food_market":
            MKPointOfInterestCategory.foodMarket
        case "fortress":
            MKPointOfInterestCategory.fortress
        case "gas_station":
            MKPointOfInterestCategory.gasStation
        case "go_kart":
            MKPointOfInterestCategory.goKart
        case "golf":
            MKPointOfInterestCategory.golf
        case "grocery":
            MKPointOfInterestCategory.foodMarket
        case "hiking":
            MKPointOfInterestCategory.hiking
        case "hospital":
            MKPointOfInterestCategory.hospital
        case "hotel":
            MKPointOfInterestCategory.hotel
        case "kayaking":
            MKPointOfInterestCategory.kayaking
        case "landmark":
            MKPointOfInterestCategory.landmark
        case "laundry":
            MKPointOfInterestCategory.laundry
        case "library":
            MKPointOfInterestCategory.library
        case "mailbox":
            MKPointOfInterestCategory.mailbox
        case "marina":
            MKPointOfInterestCategory.marina
        case "mini_golf":
            MKPointOfInterestCategory.miniGolf
        case "movie_theater":
            MKPointOfInterestCategory.movieTheater
        case "pharmacy":
            MKPointOfInterestCategory.pharmacy
        case "park":
            MKPointOfInterestCategory.park
        case "museum":
            MKPointOfInterestCategory.museum
        case "music_venue":
            MKPointOfInterestCategory.musicVenue
        case "national_monument":
            MKPointOfInterestCategory.nationalMonument
        case "national_park":
            MKPointOfInterestCategory.nationalPark
        case "nightlife":
            MKPointOfInterestCategory.nightlife
        case "parking":
            MKPointOfInterestCategory.parking
        case "planetarium":
            MKPointOfInterestCategory.planetarium
        case "police":
            MKPointOfInterestCategory.police
        case "post_office":
            MKPointOfInterestCategory.postOffice
        case "public_transport":
            MKPointOfInterestCategory.publicTransport
        case "restaurant":
            MKPointOfInterestCategory.restaurant
        case "restroom":
            MKPointOfInterestCategory.restroom
        case "rock_climbing":
            MKPointOfInterestCategory.rockClimbing
        case "rv_park":
            MKPointOfInterestCategory.rvPark
        case "school":
            MKPointOfInterestCategory.school
        case "skate_park":
            MKPointOfInterestCategory.skatePark
        case "skating":
            MKPointOfInterestCategory.skating
        case "skiing":
            MKPointOfInterestCategory.skiing
        case "soccer":
            MKPointOfInterestCategory.soccer
        case "spa":
            MKPointOfInterestCategory.spa
        case "stadium":
            MKPointOfInterestCategory.stadium
        case "store":
            MKPointOfInterestCategory.store
        case "surfing":
            MKPointOfInterestCategory.surfing
        case "swimming":
            MKPointOfInterestCategory.swimming
        case "tennis":
            MKPointOfInterestCategory.tennis
        case "theater":
            MKPointOfInterestCategory.theater
        case "university":
            MKPointOfInterestCategory.university
        case "volleyball":
            MKPointOfInterestCategory.volleyball
        case "winery":
            MKPointOfInterestCategory.winery
        case "zoo":
            MKPointOfInterestCategory.zoo
        default:
            nil
        }
    }

    @MainActor
    private static func normalizedName(from item: MKMapItem) -> String? {
        let rawName = item.name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if rawName.isEmpty == false {
            return rawName
        }

        let fallbackName = item.placemark.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return fallbackName.isEmpty ? nil : fallbackName
    }

    @MainActor
    private static func formattedAddress(from placemark: MKPlacemark) -> String? {
        let street = [placemark.subThoroughfare, placemark.thoroughfare]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { $0.isEmpty == false }
            .joined(separator: " ")

        let components = [
            street.isEmpty ? nil : street,
            placemark.locality,
            placemark.administrativeArea,
            placemark.country
        ]
        .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
        .filter { $0.isEmpty == false }

        if components.isEmpty == false {
            return components.joined(separator: ", ")
        }

        let fallback = placemark.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return fallback.isEmpty ? nil : fallback
    }

    @MainActor
    private static func distanceMeters(
        from placemark: MKPlacemark,
        origin: CLLocation
    ) -> Double {
        if let location = placemark.location {
            return location.distance(from: origin)
        }

        let location = CLLocation(
            latitude: placemark.coordinate.latitude,
            longitude: placemark.coordinate.longitude
        )
        return location.distance(from: origin)
    }

    static func normalizedCategory(_ category: MKPointOfInterestCategory?) -> String? {
        guard let rawValue = category?.rawValue else {
            return nil
        }

        let trimmed = rawValue.hasPrefix("MKPOICategory")
            ? String(rawValue.dropFirst("MKPOICategory".count))
            : rawValue
        guard trimmed.isEmpty == false else {
            return nil
        }

        let characters = Array(trimmed)
        var words: [String] = []
        var currentWord = ""

        for index in characters.indices {
            let character = characters[index]
            let scalar = character.unicodeScalars.first!
            let isUppercase = CharacterSet.uppercaseLetters.contains(scalar)

            if currentWord.isEmpty {
                currentWord.append(character)
                continue
            }

            let previous = characters[characters.index(before: index)]
            let previousScalar = previous.unicodeScalars.first!
            let previousIsUppercase = CharacterSet.uppercaseLetters.contains(previousScalar)
            let previousIsLowercase = CharacterSet.lowercaseLetters.contains(previousScalar)
            let nextIsLowercase = index < characters.index(before: characters.endIndex)
                && CharacterSet.lowercaseLetters.contains(
                    characters[characters.index(after: index)].unicodeScalars.first!
                )

            if isUppercase && (previousIsLowercase || (previousIsUppercase && nextIsLowercase)) {
                words.append(currentWord.lowercased())
                currentWord = String(character)
            } else {
                currentWord.append(character)
            }
        }

        if currentWord.isEmpty == false {
            words.append(currentWord.lowercased())
        }

        return words.joined(separator: "_")
    }

    static func sortByDistance(_ items: [NearbyPlacesSearchItem]) -> [NearbyPlacesSearchItem] {
        items.sorted { lhs, rhs in
            lhs.distanceMeters < rhs.distanceMeters
        }
    }

    static func filterItemsByRadius(
        _ items: [NearbyPlacesSearchItem],
        minRadiusMeters: Double,
        maxRadiusMeters: Double
    ) -> [NearbyPlacesSearchItem] {
        items.filter { item in
            item.distanceMeters >= minRadiusMeters && item.distanceMeters <= maxRadiusMeters
        }
    }

    static func concatenateSearchResults(
        pointsOfInterestItems: [NearbyPlacesSearchItem],
        naturalLanguageItems: [NearbyPlacesSearchItem]
    ) -> [NearbyPlacesSearchItem] {
        Array(pointsOfInterestItems.prefix(pointsOfInterestResultLimit))
            + Array(naturalLanguageItems.prefix(naturalLanguageResultLimit))
    }

    private static func searchError(from error: Error) -> AppError {
        let nsError = error as NSError
        let code: AppErrorCode
        let reason: String

        if nsError.domain == NSURLErrorDomain {
            switch nsError.code {
            case NSURLErrorNotConnectedToInternet,
                 NSURLErrorCannotConnectToHost,
                 NSURLErrorNetworkConnectionLost:
                code = .network(.unreachable)
                reason = "nearby_search_network_unavailable"
            case NSURLErrorTimedOut:
                code = .network(.timedOut)
                reason = "nearby_search_timed_out"
            default:
                code = .inference(.toolExecutionFailed)
                reason = "nearby_search_failed"
            }
        } else if nsError.domain == MKErrorDomain {
            code = .inference(.toolExecutionFailed)
            reason = "nearby_search_failed"
        } else {
            code = .inference(.toolExecutionFailed)
            reason = "nearby_search_failed"
        }

        return AppError(
            code: code,
            context: nil,
            details: AppErrorDetails([
                "reason": reason
            ]),
            underlying: AppErrorUnderlying(
                domain: nsError.domain,
                code: nsError.code,
                description: nsError.localizedDescription
            )
        )
    }
}

private enum NearbyPlacesSearchClientKey: DependencyKey, TestDependencyKey {
    static let liveValue = NearbyPlacesSearchClient.live
    static let testValue = NearbyPlacesSearchClient.unimplemented
    static let previewValue = NearbyPlacesSearchClient.unimplemented
}

extension DependencyValues {
    var nearbyPlacesSearch: NearbyPlacesSearchClient {
        get { self[NearbyPlacesSearchClientKey.self] }
        set { self[NearbyPlacesSearchClientKey.self] = newValue }
    }
}
