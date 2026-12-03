import Foundation
import SwiftData
import Testing
@testable import OpenSeason

@MainActor
struct DefaultDataSeederTests {
    let container: ModelContainer
    var context: ModelContext { container.mainContext }

    init() throws {
        container = try AppStore.makeContainer(inMemory: true)
    }

    @Test func seedsDefaultHousehold() throws {
        let inserted = try DefaultDataSeeder.seedIfNeeded(in: context)
        #expect(inserted)

        let households = try context.fetch(FetchDescriptor<Household>())
        #expect(households.count == 1)
        let household = try #require(households.first)
        #expect(household.zipCode == "22102")
        #expect(household.enrollmentType == .selfAndFamily)
        #expect(household.currentPlanName == "BCBS FEP Blue Basic")
        #expect(household.seedVersion == DefaultDataSeeder.currentVersion)
    }

    @Test func seedsMedicationsLinkedToFamily() throws {
        try DefaultDataSeeder.seedIfNeeded(in: context)

        let medications = try context.fetch(FetchDescriptor<Medication>(sortBy: [SortDescriptor(\.name)]))
        let takenBy = Dictionary(uniqueKeysWithValues: medications.map { ($0.name, $0.patients.map(\.name)) })
        #expect(takenBy == [
            "Climara Pro": ["Dana"],
            "Methylphenidate": ["Quinn"],
            "Skyrizi": ["Pat"],
            "Wegovy": ["Pat"],
        ])
        let pat = try #require(try context.fetch(FetchDescriptor<FamilyMember>()).first { $0.name == "Pat" })
        #expect(Set(pat.medications.map(\.name)) == ["Skyrizi", "Wegovy"])
    }

    @Test func upgradesVersionOneStore() throws {
        // A store seeded by version 1: household + family, old plan name, no medications.
        let household = Household(zipCode: "22102", enrollmentType: .selfAndFamily, currentPlanName: "BCBS FEP Blue")
        context.insert(household)
        context.insert(FamilyMember(name: "Pat", relationship: .spouse, birthYear: 1975, sortOrder: 0))
        try context.save()

        #expect(try DefaultDataSeeder.seedIfNeeded(in: context))

        #expect(household.currentPlanName == "BCBS FEP Blue Basic")
        #expect(household.seedVersion == DefaultDataSeeder.currentVersion)
        #expect(try context.fetchCount(FetchDescriptor<Household>()) == 1)
        #expect(try context.fetchCount(FetchDescriptor<FamilyMember>()) == 1)
        let skyrizi = try #require(try context.fetch(FetchDescriptor<Medication>()).first { $0.name == "Skyrizi" })
        #expect(skyrizi.patients.map(\.name) == ["Pat"])
    }

    @Test func upgradeKeepsCustomPlanAndExistingMedication() throws {
        let household = Household(zipCode: "22102", enrollmentType: .selfAndFamily, currentPlanName: "GEHA Standard")
        context.insert(household)
        context.insert(Medication(name: "skyrizi", dosage: "my dose"))
        try context.save()

        try DefaultDataSeeder.seedIfNeeded(in: context)

        #expect(household.currentPlanName == "GEHA Standard")
        let skyrizis = try context.fetch(FetchDescriptor<Medication>()).filter { $0.name.lowercased() == "skyrizi" }
        #expect(skyrizis.map(\.dosage) == ["my dose"])
        #expect(try context.fetchCount(FetchDescriptor<Medication>()) == 4)
    }

    @Test func deletedDefaultsStayDeleted() throws {
        try DefaultDataSeeder.seedIfNeeded(in: context)
        let wegovy = try #require(try context.fetch(FetchDescriptor<Medication>()).first { $0.name == "Wegovy" })
        context.delete(wegovy)
        try context.save()

        #expect(try DefaultDataSeeder.seedIfNeeded(in: context) == false)
        #expect(try context.fetch(FetchDescriptor<Medication>()).contains { $0.name == "Wegovy" } == false)
    }

    @Test func seedsFamilyInOrderWithAges() throws {
        try DefaultDataSeeder.seedIfNeeded(in: context)

        let members = try context.fetch(FetchDescriptor<FamilyMember>(sortBy: [SortDescriptor(\.sortOrder)]))
        #expect(members.map(\.name) == ["Dana", "Pat", "Riley", "Quinn"])
        #expect(members.map(\.relationship) == [.planHolder, .spouse, .child, .child])
        #expect(members.map { $0.age(in: 2026) } == [52, 49, 17, 11])
        #expect(members.map { $0.age(in: 2027) } == [53, 50, 18, 12])
    }

    @Test func seedingIsIdempotent() throws {
        #expect(try DefaultDataSeeder.seedIfNeeded(in: context))
        #expect(try DefaultDataSeeder.seedIfNeeded(in: context) == false)
        #expect(try context.fetchCount(FetchDescriptor<Household>()) == 1)
        #expect(try context.fetchCount(FetchDescriptor<FamilyMember>()) == 4)
        #expect(try context.fetchCount(FetchDescriptor<Medication>()) == 4)
    }

    @Test func doesNotReseedAfterUserEdits() throws {
        try DefaultDataSeeder.seedIfNeeded(in: context)
        let household = try #require(try context.fetch(FetchDescriptor<Household>()).first)
        household.zipCode = "20001"
        try context.save()

        try DefaultDataSeeder.seedIfNeeded(in: context)
        let reloaded = try context.fetch(FetchDescriptor<Household>())
        #expect(reloaded.map(\.zipCode) == ["20001"])
    }
}

@MainActor
struct RelationshipTests {
    let container: ModelContainer
    var context: ModelContext { container.mainContext }

    init() throws {
        container = try AppStore.makeContainer(inMemory: true)
    }

    @Test func doctorPatientsUpdateInverse() throws {
        let dana = FamilyMember(name: "Dana", relationship: .planHolder, birthYear: 1972, sortOrder: 0)
        let quinn = FamilyMember(name: "Quinn", relationship: .child, birthYear: 2013, sortOrder: 1)
        let doctor = Doctor(name: "Dr. Test", specialty: "Primary care")
        context.insert(dana)
        context.insert(quinn)
        context.insert(doctor)
        doctor.patients = [dana, quinn]
        try context.save()

        #expect(dana.doctors.map(\.name) == ["Dr. Test"])
        #expect(quinn.doctors.map(\.name) == ["Dr. Test"])
    }

    @Test func deletingMemberRemovesThemFromMedication() throws {
        let riley = FamilyMember(name: "Riley", relationship: .child, birthYear: 2007, sortOrder: 0)
        let medication = Medication(name: "Methylphenidate")
        context.insert(riley)
        context.insert(medication)
        medication.patients = [riley]
        try context.save()

        context.delete(riley)
        try context.save()

        #expect(medication.patients.isEmpty)
        #expect(try context.fetchCount(FetchDescriptor<Medication>()) == 1)
    }

    @Test func deletingDoctorKeepsMember() throws {
        let pat = FamilyMember(name: "Pat", relationship: .spouse, birthYear: 1975, sortOrder: 0)
        let doctor = Doctor(name: "Dr. Gone", specialty: "Dermatology")
        context.insert(pat)
        context.insert(doctor)
        doctor.patients = [pat]
        try context.save()

        context.delete(doctor)
        try context.save()

        #expect(pat.doctors.isEmpty)
        #expect(try context.fetchCount(FetchDescriptor<FamilyMember>()) == 1)
    }
}

struct ValueTests {
    @Test(arguments: ["22102", "00501", "99950"])
    func validZIPCodes(_ zip: String) {
        #expect(ZIPCode.isValid(zip))
    }

    @Test(arguments: ["", "2200", "220031", "22OO3", "22102-1234", " 22102", "２２００３"])
    func invalidZIPCodes(_ zip: String) {
        #expect(!ZIPCode.isValid(zip))
    }

    @Test func ageNeverNegative() {
        let member = FamilyMember(name: "Future", relationship: .child, birthYear: 2030, sortOrder: 0)
        #expect(member.age(in: 2026) == 0)
    }

    @Test func unknownRawValuesFallBack() {
        let household = Household(zipCode: "22102", enrollmentType: .selfOnly, currentPlanName: "")
        household.enrollmentTypeRaw = "bogus"
        #expect(household.enrollmentType == .selfAndFamily)

        let member = FamilyMember(name: "X", relationship: .child, birthYear: 2000, sortOrder: 0)
        member.relationshipRaw = "bogus"
        #expect(member.relationship == .other)
    }

    @Test func enrollmentTypeRoundTrips() {
        let household = Household(zipCode: "22102", enrollmentType: .selfOnly, currentPlanName: "")
        household.enrollmentType = .selfPlusOne
        #expect(household.enrollmentTypeRaw == "selfPlusOne")
        #expect(household.enrollmentType == .selfPlusOne)
    }
}
