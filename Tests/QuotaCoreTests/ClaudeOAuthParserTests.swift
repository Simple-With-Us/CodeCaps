import Foundation
import XCTest
@testable import QuotaCore

/// The OAuth record is what tells the Claude reader the saved login is still
/// good.  These tests pin the four shapes the parser accepts — flat,
/// nested, with expiry, without expiry — and the two it rejects: no token,
/// expired.
final class ClaudeOAuthParserTests: XCTestCase {
    func testReturnsNilWhenRootHasNoOAuthRecord() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        XCTAssertNil(ClaudeOAuthParser.validOAuth(in: [:], now: now))
        XCTAssertNil(ClaudeOAuthParser.validOAuth(in: ["other": "thing"], now: now))
    }

    func testReturnsNilWhenOAuthRecordHasNoToken() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        XCTAssertNil(ClaudeOAuthParser.validOAuth(in: ["claudeAiOauth": ["expiresAt": 1_900_000_000.0]], now: now))
    }

    func testAcceptsOAuthRecordUnderClaudeAiOauthKey() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let valid: [String: Any] = ["claudeAiOauth": ["accessToken": "sk", "expiresAt": 1_900_000_000.0]]
        XCTAssertNotNil(ClaudeOAuthParser.validOAuth(in: valid, now: now))
    }

    func testAcceptsFlatOAuthRecordAtRoot() {
        // CC-262: a stored record can carry the OAuth fields at the root,
        // with no `claudeAiOauth` wrapper — the renewer has always accepted
        // that shape, and the read path must decide it the same way.
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let flat: [String: Any] = ["accessToken": "sk", "expiresAt": 1_900_000_000.0]
        XCTAssertNotNil(ClaudeOAuthParser.validOAuth(in: flat, now: now))
        // The same eligibility rules apply to the flat shape: expired and
        // tokenless flat records still reject.
        let flatExpired: [String: Any] = ["accessToken": "sk", "expiresAt": 1_600_000_000.0]
        XCTAssertNil(ClaudeOAuthParser.validOAuth(in: flatExpired, now: now))
        let flatTokenless: [String: Any] = ["expiresAt": 1_900_000_000.0]
        XCTAssertNil(ClaudeOAuthParser.validOAuth(in: flatTokenless, now: now))
    }

    func testFlatRecordRenewalEligibilityMatchesNested() {
        // CC-262 acceptance: usable, renewable and rejected-token eligibility
        // are decided the same way whatever the record shape.
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let flatExpired: [String: Any] = ["accessToken": "a", "refreshToken": "r", "expiresAt": 1_699_000_000_000.0]
        XCTAssertTrue(ClaudeOAuthParser.isRenewable(in: flatExpired, now: now))
        let flatLive: [String: Any] = ["accessToken": "a", "refreshToken": "r", "expiresAt": 1_900_000_000_000.0]
        XCTAssertFalse(ClaudeOAuthParser.isRenewable(in: flatLive, now: now))
        XCTAssertTrue(ClaudeOAuthParser.canRenewAfterUsageRejection(in: flatLive, now: now))
        let flatNoRefresh: [String: Any] = ["accessToken": "a", "expiresAt": 1_900_000_000_000.0]
        XCTAssertFalse(ClaudeOAuthParser.canRenewAfterUsageRejection(in: flatNoRefresh, now: now))
    }

    func testAcceptsBothSnakeAndCamelCaseTokenNames() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let camel: [String: Any] = ["claudeAiOauth": ["accessToken": "sk-camel"]]
        let snake: [String: Any] = ["claudeAiOauth": ["access_token": "sk-snake"]]
        XCTAssertNotNil(ClaudeOAuthParser.validOAuth(in: camel, now: now))
        XCTAssertNotNil(ClaudeOAuthParser.validOAuth(in: snake, now: now))
    }

    func testRejectsExpiredRecord() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let expired: [String: Any] = ["claudeAiOauth": ["accessToken": "sk", "expiresAt": 1_600_000_000.0]]
        XCTAssertNil(ClaudeOAuthParser.validOAuth(in: expired, now: now))
    }

    func testAcceptsExpiryAtSameInstant() {
        // Expiry exactly equal to `now` is "already expired" — the parser
        // uses `<=`.  This pins that boundary so a half-second skew does not
        // silently include a stale token.
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let atBoundary: [String: Any] = ["claudeAiOauth": ["accessToken": "sk", "expiresAt": now.timeIntervalSince1970]]
        XCTAssertNil(ClaudeOAuthParser.validOAuth(in: atBoundary, now: now))
    }

    func testRecordShapeNamesTheStoredShape() {
        // CC-262: the read path logs which shape was found, value-free, so
        // a shape mismatch is never mistaken for a signed-out user.
        XCTAssertEqual(ClaudeOAuthParser.recordShape(in: ["claudeAiOauth": ["accessToken": "sk"]]), .nested)
        XCTAssertEqual(ClaudeOAuthParser.recordShape(in: ["accessToken": "sk"]), .flat)
        XCTAssertEqual(ClaudeOAuthParser.recordShape(in: ["access_token": "sk"]), .flat)
        XCTAssertEqual(ClaudeOAuthParser.recordShape(in: [:]), .absent)
        XCTAssertEqual(ClaudeOAuthParser.recordShape(in: ["other": "thing"]), .absent)
    }

    func testParseReturnsNilForNonJSON() {
        XCTAssertNil(ClaudeOAuthParser.parse(Data("not json".utf8)))
        XCTAssertNil(ClaudeOAuthParser.parse(Data([0xFF, 0xFE, 0xFD])))
    }

    func testParseCapsInputSize() {
        // The parser refuses anything over a megabyte so a hostile file
        // cannot make it allocate without bound.
        let oversized = Data(repeating: 0x20, count: 1_048_577)
        XCTAssertNil(ClaudeOAuthParser.parse(oversized))
    }

    func testParseReturnsDictForValidJSON() {
        let json = #"{"claudeAiOauth":{"accessToken":"sk-test"}}"#
        let parsed = ClaudeOAuthParser.parse(Data(json.utf8))
        XCTAssertNotNil(parsed)
        XCTAssertNotNil(parsed?["claudeAiOauth"] as? [String: Any])
    }

    // MARK: - Renewable detection

    private func oauthRoot(_ fields: [String: Any]) -> [String: Any] {
        ["claudeAiOauth": fields]
    }

    func testExpiredLoginWithRefreshTokenIsRenewable() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let root = oauthRoot(["accessToken": "a", "refreshToken": "r", "expiresAt": 1_699_000_000_000.0])
        XCTAssertTrue(ClaudeOAuthParser.isRenewable(in: root, now: now))
        let withFutureRefreshExpiry = oauthRoot(["accessToken": "a", "refreshToken": "r",
                                                 "expiresAt": 1_699_000_000_000.0,
                                                 "refreshTokenExpiresAt": 1_900_000_000_000.0])
        XCTAssertTrue(ClaudeOAuthParser.isRenewable(in: withFutureRefreshExpiry, now: now))
    }

    func testUnexpiredLoginIsNotRenewable() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let root = oauthRoot(["accessToken": "a", "refreshToken": "r", "expiresAt": 1_900_000_000_000.0])
        XCTAssertFalse(ClaudeOAuthParser.isRenewable(in: root, now: now))
        // No recorded expiry counts as valid, so there is nothing to renew.
        XCTAssertFalse(ClaudeOAuthParser.isRenewable(in: oauthRoot(["accessToken": "a", "refreshToken": "r"]), now: now))
    }

    func testExpiredLoginWithoutRefreshTokenIsNotRenewable() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        XCTAssertFalse(ClaudeOAuthParser.isRenewable(
            in: oauthRoot(["accessToken": "a", "expiresAt": 1_699_000_000_000.0]), now: now))
        XCTAssertFalse(ClaudeOAuthParser.isRenewable(
            in: oauthRoot(["accessToken": "a", "refreshToken": "   ", "expiresAt": 1_699_000_000_000.0]), now: now))
    }

    func testExpiredRefreshTokenIsNotRenewable() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let root = oauthRoot(["accessToken": "a", "refreshToken": "r",
                              "expiresAt": 1_699_000_000_000.0,
                              "refreshTokenExpiresAt": 1_699_500_000_000.0])
        XCTAssertFalse(ClaudeOAuthParser.isRenewable(in: root, now: now))
    }

    // MARK: - Proactive renewal gate

    func testLoginExpiringInsideTheMarginIsDueForRenewal() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        // Thirty minutes of access life left, margin one hour.
        let root = oauthRoot(["accessToken": "a", "refreshToken": "r", "expiresAt": 1_700_001_800_000.0])
        XCTAssertTrue(ClaudeOAuthParser.renewalDue(in: root, now: now, within: 3600))
        // An already-expired login is due as well.
        let expired = oauthRoot(["accessToken": "a", "refreshToken": "r", "expiresAt": 1_699_000_000_000.0])
        XCTAssertTrue(ClaudeOAuthParser.renewalDue(in: expired, now: now, within: 3600))
    }

    func testLoginWithHoursLeftIsNotDueForRenewal() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let root = oauthRoot(["accessToken": "a", "refreshToken": "r", "expiresAt": 1_700_010_800_000.0])
        XCTAssertFalse(ClaudeOAuthParser.renewalDue(in: root, now: now, within: 3600))
        // No recorded expiry cannot be scheduled against.
        XCTAssertFalse(ClaudeOAuthParser.renewalDue(in: oauthRoot(["accessToken": "a", "refreshToken": "r"]), now: now, within: 3600))
    }

    func testLoginWithoutARefreshTokenIsNotDueForRenewal() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let root = oauthRoot(["accessToken": "a", "expiresAt": 1_700_001_800_000.0])
        XCTAssertFalse(ClaudeOAuthParser.renewalDue(in: root, now: now, within: 3600))
    }

    func testLoginWithAnExpiredRefreshTokenIsNotDueForRenewal() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let root = oauthRoot(["accessToken": "a", "refreshToken": "r",
                              "expiresAt": 1_700_001_800_000.0,
                              "refreshTokenExpiresAt": 1_699_500_000_000.0])
        XCTAssertFalse(ClaudeOAuthParser.renewalDue(in: root, now: now, within: 3600))
    }

    func testMissingRecordOrAccessTokenIsNotRenewable() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        XCTAssertFalse(ClaudeOAuthParser.isRenewable(in: [:], now: now))
        XCTAssertFalse(ClaudeOAuthParser.isRenewable(
            in: oauthRoot(["refreshToken": "r", "expiresAt": 1_699_000_000_000.0]), now: now))
    }

    func testUnexpiredLoginWithRefreshTokenMayRenewAfterUsageRejection() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let root = oauthRoot(["accessToken": "a", "refreshToken": "r", "expiresAt": 1_900_000_000_000.0])
        XCTAssertFalse(ClaudeOAuthParser.isRenewable(in: root, now: now))
        XCTAssertTrue(ClaudeOAuthParser.canRenewAfterUsageRejection(in: root, now: now))
    }

    func testUsageRejectionRenewalRequiresRefreshToken() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let root = oauthRoot(["accessToken": "a", "expiresAt": 1_900_000_000_000.0])
        XCTAssertFalse(ClaudeOAuthParser.canRenewAfterUsageRejection(in: root, now: now))
    }

    // MARK: - Mixed records (one store carrying both shapes at once)

    func testValidFlatRecordSurvivesAnEmptyWrapper() {
        // CC-262 mixed-record policy: a wrapper carrying no access token
        // never shadows a valid flat record.  The pre-policy resolver
        // preferred any nested dictionary, so this root resolved to the
        // empty wrapper and the login read as missing.
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let root: [String: Any] = ["claudeAiOauth": [String: Any](),
                                   "accessToken": "sk-flat", "expiresAt": 1_900_000_000.0]
        XCTAssertNotNil(ClaudeOAuthParser.validOAuth(in: root, now: now))
        XCTAssertEqual(ClaudeOAuthParser.recordShape(in: root), .flat)
    }

    func testValidFlatRecordSurvivesATokenlessWrapper() {
        // A wrapper carrying fields but no access token is not a record
        // either: its stale expiry must not shadow the flat record.
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let root: [String: Any] = ["claudeAiOauth": ["expiresAt": 1_600_000_000.0],
                                   "accessToken": "sk-flat", "expiresAt": 1_900_000_000.0]
        XCTAssertNotNil(ClaudeOAuthParser.validOAuth(in: root, now: now))
        XCTAssertEqual(ClaudeOAuthParser.recordShape(in: root), .flat)
    }

    func testAgreeingMixedRecordsResolveAsOneRecord() {
        // Both shapes carry the same access token: one logical record.
        // Fields are read from the nested record first and the flat
        // record fills the gaps — the fallback order the Usage-Monitor
        // collector applies (UM-1705).
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let root: [String: Any] = ["claudeAiOauth": ["accessToken": "sk", "expiresAt": 1_900_000_000.0],
                                   "accessToken": "sk", "subscriptionType": "max"]
        let record = ClaudeOAuthParser.validOAuth(in: root, now: now)
        XCTAssertNotNil(record)
        XCTAssertEqual(record?["subscriptionType"] as? String, "max")
        // The shape's raw value is the logged diagnostic string, and it is
        // what these fixtures pin.
        XCTAssertEqual(ClaudeOAuthParser.recordShape(in: root).rawValue, "mixed")
    }

    func testConflictingMixedRecordsAreRejectedEverywhere() {
        // Two complete records naming different access tokens: no silent
        // choice, anywhere.  The pre-policy resolver silently used the
        // nested record for every one of these decisions.
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let bothLive: [String: Any] = ["claudeAiOauth": ["accessToken": "sk-nested", "expiresAt": 1_900_000_000.0],
                                       "accessToken": "sk-flat", "expiresAt": 1_900_000_000.0]
        XCTAssertNil(ClaudeOAuthParser.validOAuth(in: bothLive, now: now))
        XCTAssertEqual(ClaudeOAuthParser.recordShape(in: bothLive).rawValue, "conflicting")
        // The conflict also closes the renewal paths: neither record's
        // refresh token may be used while the store disagrees with itself.
        let bothExpired: [String: Any] = ["claudeAiOauth": ["accessToken": "sk-nested", "refreshToken": "r-nested", "expiresAt": 1_600_000_000.0],
                                          "accessToken": "sk-flat", "refreshToken": "r-flat", "expiresAt": 1_600_000_000.0]
        XCTAssertFalse(ClaudeOAuthParser.isRenewable(in: bothExpired, now: now))
        XCTAssertFalse(ClaudeOAuthParser.canRenewAfterUsageRejection(in: bothExpired, now: now))
        XCTAssertEqual(ClaudeOAuthParser.recordShape(in: bothExpired).rawValue, "conflicting")
    }

    func testMalformedWrapperDoesNotShadowAFlatRecord() {
        // A `claudeAiOauth` value that is not a dictionary is not a
        // wrapper at all; the flat record decides alone.
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let root: [String: Any] = ["claudeAiOauth": "not-a-record",
                                   "accessToken": "sk-flat", "expiresAt": 1_900_000_000.0]
        XCTAssertNotNil(ClaudeOAuthParser.validOAuth(in: root, now: now))
        XCTAssertEqual(ClaudeOAuthParser.recordShape(in: root), .flat)
        let wrapperOnly: [String: Any] = ["claudeAiOauth": "not-a-record"]
        XCTAssertNil(ClaudeOAuthParser.validOAuth(in: wrapperOnly, now: now))
        XCTAssertEqual(ClaudeOAuthParser.recordShape(in: wrapperOnly), .absent)
    }

    // MARK: - Alias precedence inside a mixed record

    func testValidFlatRecordIsNotShadowedByAStaleCamelCaseExpiryInTheWrapper() {
        // Seq 606 (Jet): the flat record spells its expiry snake_case
        // and the tokenless wrapper carries a stale camelCase one.
        // Reading the merged record's raw keys checks `expiresAt`
        // first, so the wrapper's stale spelling shadowed the flat
        // record's live one.  The Usage-Monitor collector reads both of
        // the primary record's spellings before any fallback field and
        // accepts this record (UM-1705).
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let root: [String: Any] = ["claudeAiOauth": ["expiresAt": 1_600_000_000.0],
                                   "accessToken": "sk-flat", "expires_at": 1_900_000_000_000.0]
        XCTAssertNotNil(ClaudeOAuthParser.validOAuth(in: root, now: now))
        XCTAssertEqual(ClaudeOAuthParser.recordShape(in: root), .flat)
    }

    func testValidFlatRecordWithCamelCaseExpiryBesideAStaleSnakeCaseWrapperExpiry() {
        // The inverse spelling control: precedence follows the record
        // that carries the token, never a fixed spelling.  This root
        // resolved correctly before the logical-field merge and must
        // keep resolving correctly after it.
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let root: [String: Any] = ["claudeAiOauth": ["expires_at": 1_600_000_000_000.0],
                                   "accessToken": "sk-flat", "expiresAt": 1_900_000_000.0]
        XCTAssertNotNil(ClaudeOAuthParser.validOAuth(in: root, now: now))
        XCTAssertEqual(ClaudeOAuthParser.recordShape(in: root), .flat)
    }

    func testValidNestedRecordIsNotShadowedByAStaleCamelCaseExpiryAtTheRoot() {
        // The same shadowing in the other direction: the nested record
        // is the token record, its snake_case expiry is live, and the
        // tokenless flat side carries only a stale camelCase spelling.
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let root: [String: Any] = ["claudeAiOauth": ["accessToken": "sk", "expires_at": 1_900_000_000_000.0],
                                   "expiresAt": 1_600_000_000.0]
        XCTAssertNotNil(ClaudeOAuthParser.validOAuth(in: root, now: now))
        XCTAssertEqual(ClaudeOAuthParser.recordShape(in: root), .nested)
    }

    func testRefreshExpirySpellingFollowsTheTokenRecord() {
        // The refresh-expiry field resolves the same way: the flat
        // record's snake_case refresh expiry is still ahead, and the
        // tokenless wrapper's stale camelCase spelling must not close
        // the renewal path.
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let root: [String: Any] = ["claudeAiOauth": ["refreshTokenExpiresAt": 1_699_500_000_000.0],
                                   "accessToken": "a", "refreshToken": "r",
                                   "expiresAt": 1_699_000_000_000.0,
                                   "refresh_token_expires_at": 1_900_000_000_000.0]
        XCTAssertTrue(ClaudeOAuthParser.isRenewable(in: root, now: now))
    }
}
