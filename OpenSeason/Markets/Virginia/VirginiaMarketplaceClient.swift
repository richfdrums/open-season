import Foundation

/// Talks to Virginia's Insurance Marketplace the way its own guest shopping pages do (no account).
/// `tools/vim-api.sh` makes the same calls from the command line.
///
/// A plan quote runs these steps on one cookie session:
/// 1. GET /hix/ui/environment: a CSRF token.
/// 2. POST /hix/calculateSavings: the household's savings and a lead ID.
/// 3. GET /hix/pre-screener/populateShoppingId: a shopping session for that lead.
/// 4. GET, then POST, the shopping preferences: the family's chosen doctors.
/// 5. POST /plandisplay-api/plandisplay/getIndividualPlans: every plan, priced for the household,
///    with each chosen doctor's network status.
struct VirginiaMarketplaceClient: Sendable {
    static let defaultBaseURL = URL(string: "https://enroll.marketplace.virginia.gov")!
    static let userAgent = "OpenSeason/1.0 (macOS)"

    var baseURL = VirginiaMarketplaceClient.defaultBaseURL
    /// A new session (with its own cookies) for each quote or search.
    var makeSession: @Sendable () -> URLSession = VirginiaMarketplaceClient.newSession
    var networkRetryDelays: [Double] = [2, 10, 30]

    struct Quote: Sendable {
        let plans: [CatalogPlan]
        let savings: MarketplaceSavings
    }

    static func newSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieAcceptPolicy = .always
        configuration.httpShouldSetCookies = true
        configuration.timeoutIntervalForRequest = 120
        return URLSession(configuration: configuration)
    }

    // MARK: - Public calls

    /// The Virginia counties a ZIP code is in.
    func counties(zip: String) async throws -> [MarketplaceCounty] {
        guard ZIPCode.isValid(zip) else { throw MarketplaceError.incomplete("Enter a 5-digit ZIP code.") }
        let connection = Connection(client: self)
        let boundary = "OpenSeason-\(UUID().uuidString)"
        let body = "--\(boundary)\r\nContent-Disposition: form-data; name=\"zip\"\r\n\r\n\(zip)\r\n--\(boundary)--\r\n"
        let json = try await connection.json(.post, "/hix/iex/validateZip", body: Data(body.utf8),
                                             contentType: "multipart/form-data; boundary=\(boundary)")
        let counties = MarketplaceParser.counties(from: json)
        guard !counties.isEmpty else {
            throw MarketplaceError.incomplete("ZIP code \(zip) isn't served by Virginia's Insurance Marketplace.")
        }
        return counties
    }

    /// Searches the marketplace's provider directory near a ZIP code.
    func searchDoctors(name: String, zip: String, miles: Int = 10,
                       coverageYear: Int = VirginiaMarketplace.coverageYear) async throws -> [MarketplaceProvider] {
        let query = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return [] }
        guard ZIPCode.isValid(zip) else { throw MarketplaceError.incomplete("Enter your ZIP code in Settings → Household first.") }
        let connection = Connection(client: self)
        _ = try await connection.csrfToken()
        let body: JSONValue = [
            "searchKey": .string(query), "userZip": .string(zip), "currentPage": 1, "pageSize": 25,
            "otherDistance": .number(Double(miles)), "searchType": "doctor", "coverageYear": .string("\(coverageYear)"),
            "bucket": "published", "services": [], "sortBy": "random", "sortOrder": "asc", "nextCursor": "",
        ]
        let json = try await connection.json(.post, "/plandisplay-api/plandisplay/doctors", json: body, planDisplay: true)
        guard json["success"]?.boolValue != false else {
            throw MarketplaceError.unexpected("the doctor search failed (\(MarketplaceParser.text(json["message"]) ?? "no reason given")).")
        }
        return MarketplaceParser.doctorSearch(from: json)
    }

    /// Every plan for the household, priced after savings, with the chosen doctors' network status.
    func quote(_ request: MarketplaceRequest, now: Date = .now,
               progress: @Sendable (String) async -> Void = { _ in }) async throws -> Quote {
        let connection = Connection(client: self)
        await progress("Starting a guest session…")
        _ = try? await connection.data(.get, "/prescreener/")
        let csrf = try await connection.csrfToken()

        await progress("Estimating savings for \(request.householdDescription)…")
        let saved = try await connection.json(.post, "/hix/calculateSavings", json: savingsBody(request),
                                              headers: ["csrftoken": csrf])
        guard MarketplaceParser.text(saved["status"])?.lowercased() == "success",
              let lead = MarketplaceParser.text(saved["encryptedLeadId"]) else {
            throw MarketplaceError.unexpected("couldn't estimate savings (\(MarketplaceParser.text(saved["message"]) ?? MarketplaceParser.text(saved["status"]) ?? "no reason given")).")
        }
        let savings = MarketplaceParser.savings(from: saved)

        let lead64 = lead.addingPercentEncoding(withAllowedCharacters: .urlQueryValueAllowed) ?? lead
        let shopping = try await connection.json(
            .get, "/hix/pre-screener/populateShoppingId?leadId=\(lead64)&coverageYear=\(request.coverageYear)&updateStage=true",
            headers: ["csrftoken": csrf]
        )
        guard shopping["success"]?.boolValue == true, let sid = MarketplaceParser.text(shopping["shoppingId"]) else {
            throw MarketplaceError.unexpected("couldn't start shopping (\(MarketplaceParser.text(shopping["errorMessage"]) ?? "no reason given")).")
        }

        // The plan pages load these before listing plans; doing the same keeps the session in the state they expect.
        _ = try? await connection.data(.get, "/plandisplay/preferences/\(sid)")
        _ = try? await connection.data(.get, "/plandisplay-api/plandisplay/environment", planDisplay: true)
        let preferences = try await connection.json(.get, "/plandisplay-api/plandisplay/preferences/\(sid)", planDisplay: true)
        guard let current = preferences["data"]?["pdPreferences"], let householdID = current["pdHouseholdId"] else {
            throw MarketplaceError.unexpected("the shopping session has no preferences.")
        }
        if !request.providers.isEmpty {
            await progress("Adding \(request.providers.count) doctor\(request.providers.count == 1 ? "" : "s")…")
        }
        _ = try await connection.data(.post, "/plandisplay-api/plandisplay/savePreferences",
                                      json: preferencesBody(current, householdID: householdID, providers: request.providers),
                                      planDisplay: true)
        _ = try? await connection.data(.get, "/plandisplay-api/plandisplay/planSelection/\(sid)?insuranceType=HEALTH", planDisplay: true)

        await progress("Getting plans…")
        let listing = try await connection.json(
            .post, "/plandisplay-api/plandisplay/getIndividualPlans",
            json: ["insuranceType": "HEALTH", "shoppingId": .string(sid), "language": "en"], planDisplay: true
        )
        let plans = MarketplaceParser.plans(from: listing["data"]?.arrayValue ?? [], request: request, quotedAt: now)
        guard !plans.isEmpty else {
            throw MarketplaceError.unexpected("no plans came back (\(MarketplaceParser.text(listing["message"]) ?? "no reason given")).")
        }
        return Quote(plans: plans, savings: savings)
    }

    // MARK: - Request bodies

    func savingsBody(_ request: MarketplaceRequest) -> JSONValue {
        let members: [JSONValue] = request.members.map { member in
            [
                "dateOfBirth": .string(member.dateOfBirth), "isTobaccoUser": false, "isSeekingCoverage": true,
                "isNativeAmerican": false, "relationshipToPrimary": .string(member.relationship.rawValue),
                "isPregnant": false, "citizenshipStatus": "US_CITIZEN",
            ]
        }
        return [
            "countyCode": .string(request.countyFIPS), "zipCode": .string(request.zipCode),
            "familySize": .number(Double(request.members.count)), "coverageYear": .string("\(request.coverageYear)"),
            "householdIncome": .string("\(request.householdIncome)"), "stateCode": "VA", "members": .array(members),
            "callToApiRequired": true, "showIncomeSection": true,
        ]
    }

    func preferencesBody(_ current: JSONValue, householdID: JSONValue, providers: [MarketplaceRequest.Provider]) -> JSONValue {
        let kept = ["medicalUse", "prescriptionUse", "benefits", "pdHouseholdId", "eligLeadId",
                    "medicalCondition", "medicalProcedure", "zipCode", "coverageYear"]
        var data: [String: JSONValue] = [:]
        for key in kept { data[key] = current[key] ?? .null }
        data["providers"] = .array(providers.map { provider in
            var record = provider.record.objectValue ?? [:]
            record["bucket"] = "published"
            return .object(record)
        })
        data["prescriptions"] = []
        data["providerSearchDisclaimer"] = "N"
        data["searchCriteria"] = ["services": []]
        return ["householdId": householdID, "preferencesData": .object(data)]
    }

    // MARK: - HTTP

    private enum Method: String { case get = "GET", post = "POST" }

    /// One cookie session against the marketplace.
    private struct Connection {
        let baseURL: URL
        let transport: HTTPTransport

        init(client: VirginiaMarketplaceClient) {
            baseURL = client.baseURL
            transport = HTTPTransport(session: client.makeSession(), networkRetryDelays: client.networkRetryDelays)
        }

        func csrfToken() async throws -> String {
            let environment = try await json(.get, "/hix/ui/environment?stateCode=VA")
            guard let token = MarketplaceParser.text(environment["csrfToken"]) else {
                throw MarketplaceError.unexpected("no session token. The site may be down for maintenance.")
            }
            return token
        }

        func json(_ method: Method, _ path: String, json body: JSONValue? = nil, body raw: Data? = nil,
                  contentType: String? = nil, headers: [String: String] = [:], planDisplay: Bool = false) async throws -> JSONValue {
            let data = try await data(method, path, json: body, body: raw, contentType: contentType,
                                      headers: headers, planDisplay: planDisplay)
            do {
                return try JSONValue.parse(data)
            } catch {
                throw MarketplaceError.unexpected("an unreadable reply to \(path.split(separator: "?").first ?? "").")
            }
        }

        func data(_ method: Method, _ path: String, json body: JSONValue? = nil, body raw: Data? = nil,
                  contentType: String? = nil, headers: [String: String] = [:], planDisplay: Bool = false) async throws -> Data {
            guard path.hasPrefix("/"), let url = URL(string: baseURL.absoluteString + path) else {
                throw MarketplaceError.unexpected("bad path \(path)")
            }
            var request = URLRequest(url: url)
            request.httpMethod = method.rawValue
            request.setValue(VirginiaMarketplaceClient.userAgent, forHTTPHeaderField: "User-Agent")
            request.setValue("application/json, text/plain, */*", forHTTPHeaderField: "Accept")
            request.setValue(baseURL.absoluteString, forHTTPHeaderField: "Origin")
            request.setValue(baseURL.absoluteString + "/prescreener/", forHTTPHeaderField: "Referer")
            if planDisplay { request.setValue("keycloak", forHTTPHeaderField: "x-auth-type") }
            for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
            if let body {
                request.httpBody = try body.jsonData()
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            } else if let raw {
                request.httpBody = raw
                request.setValue(contentType, forHTTPHeaderField: "Content-Type")
            }
            do {
                return try await transport.send(request)
            } catch let error as LLMError {
                throw MarketplaceError.unexpected("\(path.split(separator: "?").first ?? "") failed: \(error.localizedDescription)")
            }
        }
    }
}

private extension CharacterSet {
    static let urlQueryValueAllowed: CharacterSet = {
        var set = CharacterSet.urlQueryAllowed
        set.remove(charactersIn: "&=+?#")
        return set
    }()
}
