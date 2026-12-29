import Foundation
import XCTest
@testable import PortsKiller

final class SpendingCatalogTests: XCTestCase {
    private static func utcDate(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 0) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone.gmt
        let components = DateComponents(year: year, month: month, day: day, hour: hour)
        return calendar.date(from: components) ?? Date(timeIntervalSince1970: 0)
    }

    // MARK: - Provider Metadata & Request Safety

    func testAllTwentyProvidersHaveValidMetadataAndHTTPSPortals() {
        XCTAssertEqual(OperationsCostProvider.allCases.count, 20)
        for provider in OperationsCostProvider.allCases {
            XCTAssertFalse(provider.title.isEmpty, provider.rawValue)
            XCTAssertFalse(provider.symbolName.isEmpty, provider.rawValue)
            XCTAssertFalse(provider.dataModeLabel.isEmpty, provider.rawValue)
            XCTAssertFalse(provider.credentialHint.isEmpty, provider.rawValue)
            XCTAssertEqual(provider.tokenPortalURL.scheme, "https", provider.rawValue)
            XCTAssertNotNil(provider.tokenPortalURL.host, provider.rawValue)
            if provider.scopeRequired {
                XCTAssertNotNil(provider.scopeFieldLabel, provider.rawValue)
            }
        }
        // Non-USD credit/meter/plan providers must never contribute to USD spend totals
        for nonUSD in [OperationsCostProvider.deepSeek, .fal, .firecrawl, .tavily, .supabase, .neon, .resend] {
            XCTAssertFalse(nonUSD.supportsUSDTotal, nonUSD.rawValue)
        }
    }

    func testScopeValidationRejectsUnsafeCharactersAndPathTraversal() throws {
        XCTAssertEqual(try OperationsProviderCosts.validatedScopeID("  org:acme_1.2-beta@us  "), "org:acme_1.2-beta@us")
        XCTAssertNil(try OperationsProviderCosts.validatedScopeID("   "))
        XCTAssertNil(try OperationsProviderCosts.validatedScopeID(nil))

        for bad in ["../admin", "foo/bar", "team?x=1", "a#b", "id with spaces", "foo\nbar", "id%2F1", "a..b"] {
            XCTAssertThrowsError(try OperationsProviderCosts.validatedScopeID(bad), "Expected reject for \(bad)") { error in
                XCTAssertEqual(error as? OperationsProviderCosts.Failure, .invalidScope)
            }
        }
    }

    func testRequestHeadersAndRoutingPerProvider() throws {
        let start = Self.utcDate(2026, 4, 1)
        let now = Self.utcDate(2026, 4, 15, 12)

        // Anthropic headers
        let anthropicReq = try OperationsProviderCosts.buildRequest(
            for: .anthropic, credential: "sk-ant-admin-test", scopeID: nil, start: start, now: now
        )
        XCTAssertEqual(anthropicReq.value(forHTTPHeaderField: "x-api-key"), "sk-ant-admin-test")
        XCTAssertEqual(anthropicReq.value(forHTTPHeaderField: "anthropic-version"), "2023-06-01")
        XCTAssertNil(anthropicReq.value(forHTTPHeaderField: "Authorization"))

        // fal uses Authorization: Key <token>, NOT Bearer
        let falReq = try OperationsProviderCosts.buildRequest(
            for: .fal, credential: "fal-secret", scopeID: nil, start: start, now: now
        )
        XCTAssertEqual(falReq.value(forHTTPHeaderField: "Authorization"), "Key fal-secret")
        XCTAssertTrue(falReq.url?.absoluteString.contains("expand=credits") == true)

        // ElevenLabs uses xi-api-key
        let elReq = try OperationsProviderCosts.buildRequest(
            for: .elevenLabs, credential: "xi-secret", scopeID: nil, start: start, now: now
        )
        XCTAssertEqual(elReq.value(forHTTPHeaderField: "xi-api-key"), "xi-secret")
        XCTAssertNil(elReq.value(forHTTPHeaderField: "Authorization"))

        // Cursor uses POST + HTTP Basic Auth base64("<token>:")
        let cursorReq = try OperationsProviderCosts.buildRequest(
            for: .cursor, credential: "key_123", scopeID: nil, start: start, now: now
        )
        XCTAssertEqual(cursorReq.httpMethod, "POST")
        XCTAssertEqual(cursorReq.value(forHTTPHeaderField: "Authorization"), "Basic " + Data("key_123:".utf8).base64EncodedString())
        XCTAssertEqual(cursorReq.httpBody, Data("{}".utf8))

        // GitHub user vs org: prefix
        let ghUser = try OperationsProviderCosts.buildRequest(
            for: .github, credential: "test-github-token", scopeID: "octocat", start: start, now: now
        )
        XCTAssertEqual(ghUser.url?.path, "/users/octocat/settings/billing/usage")
        XCTAssertEqual(ghUser.value(forHTTPHeaderField: "X-GitHub-Api-Version"), "2022-11-28")

        let ghOrg = try OperationsProviderCosts.buildRequest(
            for: .github, credential: "test-github-token", scopeID: "org:acme-inc", start: start, now: now
        )
        XCTAssertEqual(ghOrg.url?.path, "/orgs/acme-inc/settings/billing/usage")

        // Vercel team_ vs slug
        let vercelTeam = try OperationsProviderCosts.buildRequest(
            for: .vercel, credential: "v_tok", scopeID: "team_abc123", start: start, now: now
        )
        XCTAssertTrue(vercelTeam.url?.query?.contains("teamId=team_abc123") == true)

        let vercelSlug = try OperationsProviderCosts.buildRequest(
            for: .vercel, credential: "v_tok", scopeID: "my-team", start: start, now: now
        )
        XCTAssertTrue(vercelSlug.url?.query?.contains("slug=my-team") == true)

        // PostHog US default, EU explicit, invalid region rejected
        let phUS = try OperationsProviderCosts.buildRequest(
            for: .postHog, credential: "phx_tok", scopeID: nil, start: start, now: now
        )
        XCTAssertEqual(phUS.url?.host, "us.posthog.com")

        let phEU = try OperationsProviderCosts.buildRequest(
            for: .postHog, credential: "phx_tok", scopeID: "EU", start: start, now: now
        )
        XCTAssertEqual(phEU.url?.host, "eu.posthog.com")

        XCTAssertThrowsError(try OperationsProviderCosts.buildRequest(
            for: .postHog, credential: "phx_tok", scopeID: "evil.com", start: start, now: now
        ))

        // Railway GraphQL uses variables JSON body
        let rwReq = try OperationsProviderCosts.buildRequest(
            for: .railway, credential: "rw_tok", scopeID: "ws-1234", start: start, now: now
        )
        XCTAssertEqual(rwReq.httpMethod, "POST")
        let rwBody = try JSONSerialization.jsonObject(with: try XCTUnwrap(rwReq.httpBody)) as? [String: Any]
        let vars = rwBody?["variables"] as? [String: String]
        XCTAssertEqual(vars?["id"], "ws-1234")
    }

    // MARK: - Provider Decoders (All 20)

    func testOpenAIDecodesDailyBucketsAndBreakdown() throws {
        let start = Self.utcDate(2026, 4, 1)
        let fetched = Self.utcDate(2026, 4, 10)
        let day1 = Int(Self.utcDate(2026, 4, 1).timeIntervalSince1970)
        let day2 = Int(Self.utcDate(2026, 4, 2).timeIntervalSince1970)
        let json = """
        {
          "has_more": false,
          "data": [
            {
              "start_time": \(day1),
              "results": [
                { "amount": { "value": 4.25, "currency": "usd" }, "line_item": "gpt-4o" },
                { "amount": { "value": 0.75, "currency": "usd" }, "line_item": "o3-mini" }
              ]
            },
            {
              "start_time": \(day2),
              "results": [
                { "amount": { "value": 2.00, "currency": "USD" }, "line_item": "gpt-4o" }
              ]
            }
          ]
        }
        """
        let snap = try OperationsProviderCosts.decodeOpenAI(Data(json.utf8), start: start, fetchedAt: fetched)
        XCTAssertEqual(snap.amount, Decimal(string: "7.00"))
        XCTAssertEqual(snap.dailyBuckets.count, 2)
        XCTAssertEqual(snap.dailyBuckets[0].amount, 5)
        XCTAssertEqual(snap.dailyBuckets[1].amount, 2)
        XCTAssertEqual(snap.breakdown.first?.label, "gpt-4o")
        XCTAssertEqual(snap.breakdown.first?.amount, Decimal(string: "6.25"))
    }

    func testAnthropicConvertsCentsToUSDAndBuildsDailyAndBreakdown() throws {
        let start = Self.utcDate(2026, 4, 1)
        let fetched = Self.utcDate(2026, 4, 10)
        let json = """
        {
          "has_more": false,
          "data": [
            {
              "starting_at": "2026-04-01T00:00:00Z",
              "ending_at": "2026-04-02T00:00:00Z",
              "results": [
                { "currency": "USD", "amount": "1234.5", "cost_type": "tokens", "description": "Claude Sonnet" },
                { "currency": "USD", "amount": "265.5", "cost_type": "web_search", "description": null }
              ]
            },
            {
              "starting_at": "2026-04-02T00:00:00Z",
              "ending_at": "2026-04-03T00:00:00Z",
              "results": [
                { "currency": "USD", "amount": "500", "cost_type": "tokens", "description": "Claude Sonnet" }
              ]
            }
          ]
        }
        """
        let snap = try OperationsProviderCosts.decodeAnthropic(Data(json.utf8), start: start, fetchedAt: fetched)
        XCTAssertEqual(snap.provider, .anthropic)
        XCTAssertEqual(snap.currency, "USD")
        XCTAssertEqual(snap.amount, 20)
        XCTAssertEqual(snap.kind, .reportedUsageCosts)
        XCTAssertEqual(snap.dailyBuckets.count, 2)
        XCTAssertEqual(snap.dailyBuckets[0].amount, 15)
        XCTAssertEqual(snap.dailyBuckets[1].amount, 5)
        XCTAssertEqual(snap.breakdown.count, 2)
        XCTAssertEqual(snap.breakdown[0].label, "Claude Sonnet")
        XCTAssertEqual(snap.breakdown[0].amount, Decimal(string: "17.345"))
        XCTAssertEqual(snap.breakdown[1].label, "web_search")
        XCTAssertEqual(snap.breakdown[1].amount, Decimal(string: "2.655"))

        // Reject has_more: true
        let partial = Data(#"{"has_more":true,"data":[]}"#.utf8)
        XCTAssertThrowsError(try OperationsProviderCosts.decodeAnthropic(partial, start: start, fetchedAt: fetched))
    }

    func testOpenRouterCreditsAndKeyFallback() throws {
        let start = Self.utcDate(2026, 4, 1)
        let fetched = Self.utcDate(2026, 4, 10)

        let creditsJSON = #"{"data":{"total_credits":100.50,"total_usage":37.25}}"#
        let creditsSnap = try OperationsProviderCosts.decodeOpenRouterCredits(Data(creditsJSON.utf8), fetchedAt: fetched)
        XCTAssertEqual(creditsSnap.provider, .openRouter)
        XCTAssertEqual(creditsSnap.amount, Decimal(string: "37.25"))
        XCTAssertEqual(creditsSnap.remainingBalance, Decimal(string: "63.25"))
        XCTAssertEqual(creditsSnap.kind, .currentPeriodUsage)

        let keyMonthlyJSON = #"{"data":{"usage_monthly":12.40,"usage":88.10,"limit":50.0,"limit_remaining":37.60}}"#
        let keySnap = try OperationsProviderCosts.decodeOpenRouterKey(Data(keyMonthlyJSON.utf8), start: start, fetchedAt: fetched)
        XCTAssertEqual(keySnap.amount, Decimal(string: "12.40"))
        XCTAssertEqual(keySnap.remainingBalance, Decimal(string: "37.60"))
        XCTAssertEqual(keySnap.periodStart, start)

        let keyTotalOnlyJSON = #"{"data":{"usage":8.50,"limit_remaining":11.50}}"#
        let keyFallbackSnap = try OperationsProviderCosts.decodeOpenRouterKey(Data(keyTotalOnlyJSON.utf8), start: start, fetchedAt: fetched)
        XCTAssertEqual(keyFallbackSnap.amount, Decimal(string: "8.50"))
        XCTAssertNil(keyFallbackSnap.periodStart)
    }

    func testDeepSeekBalancePrefersUSDAndMarksAsCreditBalance() throws {
        let fetched = Self.utcDate(2026, 4, 10)
        let json = """
        {
          "is_available": true,
          "balance_infos": [
            { "currency": "CNY", "total_balance": "100.00", "granted_balance": "0.00", "topped_up_balance": "100.00" },
            { "currency": "USD", "total_balance": "42.75", "granted_balance": "10.00", "topped_up_balance": "32.75" }
          ]
        }
        """
        let snap = try OperationsProviderCosts.decodeDeepSeek(Data(json.utf8), fetchedAt: fetched)
        XCTAssertEqual(snap.provider, .deepSeek)
        XCTAssertEqual(snap.kind, .creditBalance)
        XCTAssertEqual(snap.currency, "USD")
        XCTAssertEqual(snap.amount, 0)
        XCTAssertEqual(snap.remainingBalance, Decimal(string: "42.75"))
        XCTAssertEqual(snap.breakdown.count, 2)
    }

    func testXAIDecodesInvertedSignCentsAndCurrentMonthSpend() throws {
        let start = Self.utcDate(2026, 4, 1)
        let fetched = Self.utcDate(2026, 4, 15)
        let json = """
        {
          "total": { "val": "-15000" },
          "changes": [
            { "changeOrigin": "PURCHASE", "amount": { "val": "-20000" }, "createTime": "2026-04-01T08:00:00Z" },
            { "changeOrigin": "SPEND", "amount": { "val": "3250" }, "createTime": "2026-04-05T10:00:00Z" },
            { "changeOrigin": "SPEND", "amount": { "val": "1750" }, "createTime": "2026-04-08T14:00:00Z", "spendBpKeyYear": 2026, "spendBpKeyMonth": 4 },
            { "changeOrigin": "SPEND", "amount": { "val": "9900" }, "createTime": "2026-03-20T12:00:00Z", "spendBpKeyYear": 2026, "spendBpKeyMonth": 3 }
          ]
        }
        """
        let snap = try OperationsProviderCosts.decodeXAI(Data(json.utf8), start: start, fetchedAt: fetched)
        XCTAssertEqual(snap.provider, .xAI)
        XCTAssertEqual(snap.remainingBalance, 150)
        XCTAssertEqual(snap.amount, 50)
        XCTAssertEqual(snap.currency, "USD")
        XCTAssertEqual(snap.kind, .reportedUsageCosts)
        XCTAssertEqual(snap.dailyBuckets.count, 2)
        XCTAssertEqual(snap.dailyBuckets[0].amount, Decimal(string: "32.50"))
        XCTAssertEqual(snap.dailyBuckets[1].amount, Decimal(string: "17.50"))
    }

    func testFalCreditsDecode() throws {
        let fetched = Self.utcDate(2026, 4, 10)
        let json = #"{"credits":{"current_balance":24.80,"currency":"usd"}}"#
        let snap = try OperationsProviderCosts.decodeFal(Data(json.utf8), fetchedAt: fetched)
        XCTAssertEqual(snap.provider, .fal)
        XCTAssertEqual(snap.kind, .creditBalance)
        XCTAssertEqual(snap.amount, 0)
        XCTAssertEqual(snap.remainingBalance, Decimal(string: "24.80"))
        XCTAssertEqual(snap.currency, "USD")
    }

    func testElevenLabsCentsAndCharacterQuota() throws {
        let fetched = Self.utcDate(2026, 4, 10)
        let paidJSON = """
        {
          "tier": "creator",
          "character_count": 42100,
          "character_limit": 100000,
          "currency": "usd",
          "next_invoice": { "amount_due_cents": 2250 }
        }
        """
        let paid = try OperationsProviderCosts.decodeElevenLabs(Data(paidJSON.utf8), fetchedAt: fetched)
        XCTAssertEqual(paid.provider, .elevenLabs)
        XCTAssertEqual(paid.amount, Decimal(string: "22.50"))
        XCTAssertEqual(paid.currency, "USD")
        XCTAssertEqual(paid.kind, .currentPeriodUsage)
        XCTAssertEqual(paid.quotaUsed, 42100)
        XCTAssertEqual(paid.quotaLimit, 100000)
        XCTAssertEqual(paid.quotaUnit, "chars")
        XCTAssertEqual(paid.planName, "creator")

        let freeJSON = #"{"tier":"free","character_count":500,"character_limit":10000,"currency":null,"next_invoice":null}"#
        let free = try OperationsProviderCosts.decodeElevenLabs(Data(freeJSON.utf8), fetchedAt: fetched)
        XCTAssertEqual(free.amount, 0)
        XCTAssertEqual(free.kind, .usageQuota)
        XCTAssertEqual(free.quotaUsed, 500)
    }

    func testFirecrawlAndTavilyCreditQuotas() throws {
        let fetched = Self.utcDate(2026, 4, 10)

        let fcJSON = #"{"data":{"remainingCredits":4200,"planCredits":5000}}"#
        let fc = try OperationsProviderCosts.decodeFirecrawl(Data(fcJSON.utf8), fetchedAt: fetched)
        XCTAssertEqual(fc.provider, .firecrawl)
        XCTAssertEqual(fc.kind, .usageQuota)
        XCTAssertEqual(fc.quotaUsed, 800)
        XCTAssertEqual(fc.quotaLimit, 5000)
        XCTAssertEqual(fc.quotaUnit, "credits")
        XCTAssertEqual(fc.amount, 0)

        let tvJSON = #"{"account":{"current_plan":"Bootstrap","plan_usage":340,"plan_limit":15000}}"#
        let tv = try OperationsProviderCosts.decodeTavily(Data(tvJSON.utf8), fetchedAt: fetched)
        XCTAssertEqual(tv.provider, .tavily)
        XCTAssertEqual(tv.kind, .usageQuota)
        XCTAssertEqual(tv.quotaUsed, 340)
        XCTAssertEqual(tv.quotaLimit, 15000)
        XCTAssertEqual(tv.quotaUnit, "credits")
        XCTAssertEqual(tv.planName, "Bootstrap")
        XCTAssertEqual(tv.amount, 0)
    }

    func testVercelFocusJSONLWithDailyBucketsAndBreakdown() throws {
        let start = Self.utcDate(2026, 4, 1)
        let fetched = Self.utcDate(2026, 4, 10)
        let jsonl = """
        {"BilledCost":12.50,"EffectiveCost":10.00,"Currency":"USD","ServiceCategory":"Compute","ChargeDescription":"Fluid CPU","ChargePeriodStart":"2026-04-01T00:00:00Z"}
        {"BilledCost":4.25,"EffectiveCost":4.25,"Currency":"USD","ServiceCategory":"Networking","ChargeDescription":"Fast Data Transfer","ChargePeriodStart":"2026-04-01T12:00:00Z"}
        {"BilledCost":6.00,"Currency":"USD","ChargeDescription":"Edge Requests","ChargePeriodStart":"2026-04-02T00:00:00Z"}
        """
        let snap = try OperationsProviderCosts.decodeVercel(Data(jsonl.utf8), start: start, fetchedAt: fetched)
        XCTAssertEqual(snap.provider, .vercel)
        XCTAssertEqual(snap.amount, Decimal(string: "20.25"))
        XCTAssertEqual(snap.currency, "USD")
        XCTAssertEqual(snap.kind, .reportedUsageCosts)
        XCTAssertEqual(snap.dailyBuckets.count, 2)
        XCTAssertEqual(snap.dailyBuckets[0].amount, Decimal(string: "14.25"))
        XCTAssertEqual(snap.dailyBuckets[1].amount, 6)
        XCTAssertEqual(snap.breakdown.count, 3)
        XCTAssertEqual(snap.breakdown[0].label, "Compute")
        XCTAssertEqual(snap.breakdown[0].amount, 10)

        // Reject mixed currency
        let mixed = """
        {"EffectiveCost":1.00,"Currency":"USD"}
        {"EffectiveCost":2.00,"Currency":"EUR"}
        """
        XCTAssertThrowsError(try OperationsProviderCosts.decodeVercel(Data(mixed.utf8), start: start, fetchedAt: fetched))
    }

    func testCloudflareBillingHistoryCurrentMonthAndLatestFallback() throws {
        let start = Self.utcDate(2026, 4, 1)
        let fetched = Self.utcDate(2026, 4, 10)
        let json = """
        {
          "success": true,
          "result": [
            { "amount": 5.00, "currency": "USD", "description": "Workers Paid", "occurred_at": "2026-04-03T00:00:00Z", "type": "charge" },
            { "amount": 2.50, "currency": "USD", "description": "R2 Storage", "occurred_at": "2026-04-03T18:00:00Z", "type": "charge" },
            { "amount": 5.00, "currency": "USD", "description": "Workers Paid", "occurred_at": "2026-03-03T00:00:00Z", "type": "charge" }
          ]
        }
        """
        let snap = try OperationsProviderCosts.decodeCloudflare(Data(json.utf8), start: start, fetchedAt: fetched)
        XCTAssertEqual(snap.provider, .cloudflare)
        XCTAssertEqual(snap.amount, Decimal(string: "7.50"))
        XCTAssertEqual(snap.periodStart, start)
        XCTAssertEqual(snap.breakdown.count, 2)

        // Fallback to latest month when current month has no entries yet
        let mayStart = Self.utcDate(2026, 5, 1)
        let fallbackSnap = try OperationsProviderCosts.decodeCloudflare(Data(json.utf8), start: mayStart, fetchedAt: fetched)
        XCTAssertEqual(fallbackSnap.amount, Decimal(string: "7.50"))
        XCTAssertEqual(fallbackSnap.periodStart, Self.utcDate(2026, 4, 1))
    }

    func testRailwayGraphQLDecode() throws {
        let fetched = Self.utcDate(2026, 4, 10)
        let json = """
        {
          "data": {
            "workspace": {
              "name": "Production",
              "customer": {
                "currentUsage": 14.82,
                "creditBalance": 5.18,
                "billingPeriod": {
                  "start": "2026-04-01T00:00:00.000Z",
                  "end": "2026-05-01T00:00:00.000Z"
                }
              }
            }
          }
        }
        """
        let snap = try OperationsProviderCosts.decodeRailway(Data(json.utf8), fetchedAt: fetched)
        XCTAssertEqual(snap.provider, .railway)
        XCTAssertEqual(snap.amount, Decimal(string: "14.82"))
        XCTAssertEqual(snap.remainingBalance, Decimal(string: "5.18"))
        XCTAssertEqual(snap.currency, "USD")
        XCTAssertEqual(snap.kind, .currentPeriodUsage)
        XCTAssertEqual(snap.periodStart, Self.utcDate(2026, 4, 1))
    }

    func testSupabaseSubscriptionPlanDecode() throws {
        let fetched = Self.utcDate(2026, 4, 10)
        let json = """
        {
          "data": {
            "attributes": {
              "plan": { "id": "pro", "name": "Pro" },
              "billing_cycle": {
                "start": "2026-04-01T00:00:00Z",
                "end": "2026-05-01T00:00:00Z"
              }
            }
          }
        }
        """
        let snap = try OperationsProviderCosts.decodeSupabase(Data(json.utf8), fetchedAt: fetched)
        XCTAssertEqual(snap.provider, .supabase)
        XCTAssertEqual(snap.kind, .subscriptionPlan)
        XCTAssertEqual(snap.planName, "Pro")
        XCTAssertEqual(snap.amount, 0)
        XCTAssertEqual(snap.periodStart, Self.utcDate(2026, 4, 1))
    }

    func testNeonMetersAggregation() throws {
        let start = Self.utcDate(2026, 4, 1)
        let fetched = Self.utcDate(2026, 4, 10)
        let json = """
        {
          "projects": [
            {
              "periods": [
                {
                  "consumption": [
                    {
                      "metrics": [
                        { "metric_name": "compute_unit_seconds", "value": 7200 },
                        { "metric_name": "root_branch_bytes_month", "value": 2147483648 },
                        { "metric_name": "public_network_transfer_bytes", "value": 1073741824 }
                      ]
                    }
                  ]
                }
              ]
            },
            {
              "periods": [
                {
                  "consumption": [
                    {
                      "metrics": [
                        { "metric_name": "compute_unit_seconds", "value": 3600 }
                      ]
                    }
                  ]
                }
              ]
            }
          ]
        }
        """
        let snap = try OperationsProviderCosts.decodeNeon(Data(json.utf8), start: start, fetchedAt: fetched)
        XCTAssertEqual(snap.provider, .neon)
        XCTAssertEqual(snap.kind, .usageQuota)
        XCTAssertEqual(snap.amount, 0)
        XCTAssertEqual(snap.quotaUsed, 3)
        XCTAssertEqual(snap.quotaUnit, "CU-hrs")
        XCTAssertEqual(snap.breakdown.count, 3)
        XCTAssertEqual(snap.breakdown.first(where: { $0.label == "Compute" })?.amount, 3)
        XCTAssertEqual(snap.breakdown.first(where: { $0.label == "Storage" })?.amount, 2)
        XCTAssertEqual(snap.breakdown.first(where: { $0.label == "Network transfer" })?.amount, 1)
    }

    func testResendUsageQuotas() throws {
        let fetched = Self.utcDate(2026, 4, 10)
        let json = #"{"emails":{"monthly":{"used":1240,"limit":3000},"daily":{"used":45,"limit":100}}}"#
        let snap = try OperationsProviderCosts.decodeResend(Data(json.utf8), fetchedAt: fetched)
        XCTAssertEqual(snap.provider, .resend)
        XCTAssertEqual(snap.kind, .usageQuota)
        XCTAssertEqual(snap.quotaUsed, 1240)
        XCTAssertEqual(snap.quotaLimit, 3000)
        XCTAssertEqual(snap.quotaUnit, "emails")
        XCTAssertEqual(snap.amount, 0)
        XCTAssertEqual(snap.breakdown.first?.label, "Daily emails")
        XCTAssertEqual(snap.breakdown.first?.amount, 45)
    }

    func testGitHubBillingUsageGroupsByProductAndDay() throws {
        let start = Self.utcDate(2026, 4, 1)
        let fetched = Self.utcDate(2026, 4, 10)
        let json = """
        {
          "usageItems": [
            { "date": "2026-04-02T00:00:00Z", "product": "Actions", "sku": "Linux", "netAmount": 1.25, "grossAmount": 2.00 },
            { "date": "2026-04-02T12:00:00Z", "product": "Actions", "sku": "macOS", "netAmount": 3.75, "grossAmount": 3.75 },
            { "date": "2026-04-03T00:00:00Z", "product": "Packages", "sku": "Storage", "netAmount": 0.50, "grossAmount": 0.50 }
          ]
        }
        """
        let snap = try OperationsProviderCosts.decodeGitHub(Data(json.utf8), start: start, fetchedAt: fetched)
        XCTAssertEqual(snap.provider, .github)
        XCTAssertEqual(snap.amount, Decimal(string: "5.50"))
        XCTAssertEqual(snap.currency, "USD")
        XCTAssertEqual(snap.dailyBuckets.count, 2)
        XCTAssertEqual(snap.breakdown[0].label, "Actions")
        XCTAssertEqual(snap.breakdown[0].amount, 5)
        XCTAssertEqual(snap.breakdown[1].label, "Packages")
        XCTAssertEqual(snap.breakdown[1].amount, Decimal(string: "0.50"))
    }

    func testCursorTeamSpendConvertsCentsWithOverallFallback() throws {
        let fetched = Self.utcDate(2026, 4, 10)
        let json = """
        {
          "teamMemberSpend": [
            { "name": "Alice", "email": "alice@example.com", "spendCents": 2000, "overallSpendCents": 4500 },
            { "name": "", "email": "bob@example.com", "spendCents": 1550 }
          ]
        }
        """
        let snap = try OperationsProviderCosts.decodeCursor(Data(json.utf8), fetchedAt: fetched)
        XCTAssertEqual(snap.provider, .cursor)
        XCTAssertEqual(snap.amount, Decimal(string: "60.50"))
        XCTAssertEqual(snap.currency, "USD")
        XCTAssertEqual(snap.kind, .currentPeriodUsage)
        XCTAssertEqual(snap.breakdown.count, 2)
        XCTAssertEqual(snap.breakdown[0].label, "Alice")
        XCTAssertEqual(snap.breakdown[0].amount, 45)
        XCTAssertEqual(snap.breakdown[1].label, "bob@example.com")
        XCTAssertEqual(snap.breakdown[1].amount, Decimal(string: "15.50"))
    }

    func testPostHogDecodesDecimalStringsAndProjectedCosts() throws {
        let start = Self.utcDate(2026, 4, 1)
        let fetched = Self.utcDate(2026, 4, 10)
        let json = """
        {
          "currency": "usd",
          "products": [
            { "name": "Product analytics", "current_cost_usd": "12.40", "projected_cost_usd": "37.20" },
            { "name": "Session replay", "current_cost_usd": "5.10", "projected_cost_usd": "15.30" },
            { "name": "Feature flags", "current_cost_usd": null, "projected_cost_usd": null }
          ]
        }
        """
        let snap = try OperationsProviderCosts.decodePostHog(Data(json.utf8), start: start, fetchedAt: fetched)
        XCTAssertEqual(snap.provider, .postHog)
        XCTAssertEqual(snap.amount, Decimal(string: "17.50"))
        XCTAssertEqual(snap.projectedAmount, Decimal(string: "52.50"))
        XCTAssertEqual(snap.currency, "USD")
        XCTAssertEqual(snap.breakdown.count, 2)

        // Reject malformed decimal string
        let bad = #"{"currency":"usd","products":[{"name":"A","current_cost_usd":"12.4oops"}]}"#
        XCTAssertThrowsError(try OperationsProviderCosts.decodePostHog(Data(bad.utf8), start: start, fetchedAt: fetched))
    }

    func testStripeDecodesUSDCentsAndZeroDecimalJPY() throws {
        let start = Self.utcDate(2026, 4, 1)
        let fetched = Self.utcDate(2026, 4, 10)
        let ts = Int(Self.utcDate(2026, 4, 2, 10).timeIntervalSince1970)

        let usdJSON = """
        {
          "has_more": false,
          "data": [
            { "id": "txn_1", "currency": "usd", "fee": 59, "type": "charge", "reporting_category": "charge", "created": \(ts) },
            { "id": "txn_2", "currency": "usd", "fee": 141, "type": "charge", "reporting_category": "charge", "created": \(ts) },
            { "id": "txn_3", "currency": "usd", "fee": 25, "type": "payout", "reporting_category": "payout", "created": \(ts) }
          ]
        }
        """
        let usd = try OperationsProviderCosts.decodeStripe(Data(usdJSON.utf8), start: start, fetchedAt: fetched)
        XCTAssertEqual(usd.provider, .stripe)
        XCTAssertEqual(usd.currency, "USD")
        XCTAssertEqual(usd.amount, Decimal(string: "2.25"))
        XCTAssertEqual(usd.dailyBuckets.count, 1)
        XCTAssertEqual(usd.breakdown[0].label, "charge")
        XCTAssertEqual(usd.breakdown[0].amount, 2)

        let jpyJSON = """
        {
          "has_more": false,
          "data": [
            { "id": "txn_j1", "currency": "jpy", "fee": 350, "type": "charge", "reporting_category": "charge", "created": \(ts) },
            { "id": "txn_j2", "currency": "jpy", "fee": 150, "type": "charge", "reporting_category": "charge", "created": \(ts) }
          ]
        }
        """
        let jpy = try OperationsProviderCosts.decodeStripe(Data(jpyJSON.utf8), start: start, fetchedAt: fetched)
        XCTAssertEqual(jpy.currency, "JPY")
        XCTAssertEqual(jpy.amount, 500)
    }

    // MARK: - SpendingAggregator Isolation, Charts & Projections

    func testSpendingAggregatorIsolatesNonUSDAndCreditAndQuotaProviders() {
        let day1 = Self.utcDate(2026, 4, 1)
        let day2 = Self.utcDate(2026, 4, 2)
        let asOf = Self.utcDate(2026, 4, 10) // Day 10 of 30-day April -> 3x variable projection

        let reports: [OperationsCostProvider: OperationsProviderCostSnapshot] = [
            .openAI: OperationsProviderCostSnapshot(
                provider: .openAI, amount: 30, currency: "USD", asOf: asOf, periodStart: day1,
                kind: .reportedUsageCosts,
                dailyBuckets: [
                    SpendingDailyBucket(date: day1, amount: 12),
                    SpendingDailyBucket(date: day2, amount: 18),
                ]
            ),
            .anthropic: OperationsProviderCostSnapshot(
                provider: .anthropic, amount: 20, currency: "USD", asOf: asOf, periodStart: day1,
                kind: .reportedUsageCosts,
                dailyBuckets: [
                    SpendingDailyBucket(date: day1, amount: 8),
                    SpendingDailyBucket(date: day2, amount: 12),
                ]
            ),
            // Prepaid balance only — MUST NOT count in spend, MUST count in remainingPrepaidUSD
            .deepSeek: OperationsProviderCostSnapshot(
                provider: .deepSeek, amount: 999, currency: "USD", asOf: asOf, periodStart: nil,
                kind: .creditBalance, remainingBalance: 40
            ),
            // Non-USD credit balance (CNY) — MUST NOT count in remainingPrepaidUSD
            .fal: OperationsProviderCostSnapshot(
                provider: .fal, amount: 0, currency: "CNY", asOf: asOf, periodStart: nil,
                kind: .creditBalance, remainingBalance: 500
            ),
            // Quota/meter/plan providers — MUST NEVER enter USD spend
            .firecrawl: OperationsProviderCostSnapshot(
                provider: .firecrawl, amount: 500, currency: "CREDITS", asOf: asOf, periodStart: nil,
                kind: .usageQuota, quotaUsed: 500, quotaLimit: 5000, quotaUnit: "credits"
            ),
            .supabase: OperationsProviderCostSnapshot(
                provider: .supabase, amount: 25, currency: "PLAN", asOf: asOf, periodStart: nil,
                kind: .subscriptionPlan, planName: "Pro"
            ),
            // Non-USD monetary spend (Stripe JPY) — MUST NOT mix into USD spend!
            .stripe: OperationsProviderCostSnapshot(
                provider: .stripe, amount: 500, currency: "JPY", asOf: asOf, periodStart: day1,
                kind: .reportedUsageCosts,
                dailyBuckets: [SpendingDailyBucket(date: day1, amount: 500)]
            ),
            // OpenRouter USD spend + USD prepaid remaining
            .openRouter: OperationsProviderCostSnapshot(
                provider: .openRouter, amount: 10, currency: "USD", asOf: asOf, periodStart: nil,
                kind: .currentPeriodUsage, remainingBalance: 25
            ),
        ]

        let cloudUSD = OperationsBillingSnapshot(
            importedAt: asOf,
            currency: "USD",
            period: "Current month",
            rows: [
                OperationsBillingRow(id: 0, service: "Compute Engine", project: "p1", sku: "vm", usageCost: 50, savings: -10, net: 40),
            ]
        )

        let focusUSD = OperationsFocusCostSnapshot(
            billedCost: 15, effectiveCost: 10, currency: "USD",
            periodStart: day1, periodEnd: Self.utcDate(2026, 5, 1),
            importedAt: asOf, rowCount: 3, providers: ["AWS"]
        )

        let subs = [
            SpendingSubscription(name: "Cursor Pro", category: .devTools, monthlyAmount: 20, currency: "USD", isEnabled: true),
            SpendingSubscription(name: "Disabled Sub", category: .aiModels, monthlyAmount: 200, currency: "USD", isEnabled: false),
            SpendingSubscription(name: "EU VPS", category: .cloudHosting, monthlyAmount: 15, currency: "EUR", isEnabled: true),
        ]

        let summary = SpendingAggregator.summarize(
            providerReports: reports,
            cloudBilling: cloudUSD,
            focusBilling: focusUSD,
            subscriptions: subs,
            asOf: asOf
        )

        // Live APIs USD = OpenAI 30 + Anthropic 20 + OpenRouter 10 = 60 (DeepSeek/fal/Firecrawl/Supabase/Stripe-JPY excluded!)
        XCTAssertEqual(summary.liveAPIsUSD, 60)
        XCTAssertEqual(summary.googleCloudNetUSD, 40)
        XCTAssertEqual(summary.googleCloudGrossUSD, 50)
        XCTAssertEqual(summary.focusCSVUSD, 10)
        XCTAssertEqual(summary.subscriptionsUSD, 20)
        // Total = 60 + 40 + 10 + 20 = 130
        XCTAssertEqual(summary.totalMonthlyUSD, 130)
        // Remaining prepaid USD = DeepSeek 40 + OpenRouter 25 = 65 (fal CNY 500 excluded!)
        XCTAssertEqual(summary.remainingPrepaidUSD, 65)
        XCTAssertEqual(summary.nonUSDSpendByCurrency["JPY"], 500)
        XCTAssertEqual(summary.nonUSDSpendByCurrency["EUR"], 15)
        XCTAssertEqual(summary.nonUSDPrepaidByCurrency["CNY"], 500)

        // Day 10 of 30: variable = 110 -> projected variable = 110 * 3 = 330; fixed subs = 20 -> projected = 350!
        XCTAssertEqual(summary.projectedEndOfMonthUSD, 350)
        // Daily burn rate = 110 / 10 + 20 / 30 = 11 + 2/3
        XCTAssertEqual(NSDecimalNumber(decimal: summary.dailyBurnRateUSD).doubleValue, 11.6667, accuracy: 0.001)

        // Merged daily buckets exclude Stripe JPY 500 and merge OpenAI + Anthropic per UTC day
        let merged = SpendingAggregator.mergedDailyBuckets(providerReports: reports)
        XCTAssertEqual(merged.count, 2)
        XCTAssertEqual(merged[0].date, day1)
        XCTAssertEqual(merged[0].amount, 20) // 12 + 8
        XCTAssertEqual(merged[1].date, day2)
        XCTAssertEqual(merged[1].amount, 30) // 18 + 12

        // Category totals: AI & Models = 60, Cloud & Hosting = 50 (40 GCP + 10 AWS), Dev Tools = 20
        let categories = SpendingAggregator.categoryTotals(
            providerReports: reports, cloudBilling: cloudUSD, focusBilling: focusUSD, subscriptions: subs
        )
        XCTAssertEqual(categories.map(\.category), [.aiModels, .cloudHosting, .devTools])
        XCTAssertEqual(categories.map(\.amount), [60, 50, 20])
        XCTAssertEqual(categories.reduce(0.0) { $0 + $1.share }, 1.0, accuracy: 0.0001)

        // Top service breakdown
        let top = SpendingAggregator.topServiceBreakdown(
            providerReports: reports, cloudBilling: cloudUSD, focusBilling: focusUSD, subscriptions: subs
        )
        XCTAssertEqual(top.first?.label, "Google Cloud")
        XCTAssertEqual(top.first?.amount, 40)
        XCTAssertEqual(top.reduce(Decimal.zero) { $0 + $1.amount }, 130)
    }

    func testConfigurationAndCachePersistenceWithSecurePermissions() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("PortsKillerSpendingTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        var config = SpendingConfiguration(
            enabledProviders: [.openAI, .anthropic, .vercel],
            scopeIDs: [OperationsCostProvider.vercel.rawValue: "team_abc"],
            providerBudgets: [OperationsCostProvider.openAI.rawValue: 150],
            subscriptions: Array(SpendingSubscription.presets.prefix(2))
        )
        config.setScopeID("  org:acme  ", for: .github)
        try config.save(to: tempDir)

        let reloaded = SpendingConfiguration.load(from: tempDir)
        XCTAssertEqual(reloaded.enabledProviders, [.openAI, .anthropic, .vercel])
        XCTAssertEqual(reloaded.scopeID(for: .vercel), "team_abc")
        XCTAssertEqual(reloaded.scopeID(for: .github), "org:acme")
        XCTAssertEqual(reloaded.budget(for: .openAI), 150)
        XCTAssertEqual(reloaded.subscriptions.count, 2)
        XCTAssertEqual(SpendingSubscription.presets.count, 12)

        let snapshot = OperationsProviderCostSnapshot(
            provider: .anthropic,
            amount: Decimal(string: "12.34") ?? 0,
            currency: "USD",
            asOf: Self.utcDate(2026, 4, 10, 12),
            periodStart: Self.utcDate(2026, 4, 1),
            kind: .reportedUsageCosts,
            dailyBuckets: [SpendingDailyBucket(date: Self.utcDate(2026, 4, 1), amount: 12)],
            breakdown: [SpendingBreakdownItem(label: "Claude", amount: Decimal(string: "12.34") ?? 0)]
        )
        try SpendingConfiguration.saveCachedReports([.anthropic: snapshot], to: tempDir)
        let cached = SpendingConfiguration.loadCachedReports(from: tempDir)
        XCTAssertEqual(cached[.anthropic], snapshot)

        // Verify 0o700 directory and 0o600 files
        let dirAttrs = try FileManager.default.attributesOfItem(atPath: tempDir.path)
        XCTAssertEqual((dirAttrs[.posixPermissions] as? NSNumber)?.intValue, 0o700)
        let cfgAttrs = try FileManager.default.attributesOfItem(atPath: tempDir.appendingPathComponent("spending-config.json").path)
        XCTAssertEqual((cfgAttrs[.posixPermissions] as? NSNumber)?.intValue, 0o600)
        let cacheAttrs = try FileManager.default.attributesOfItem(atPath: tempDir.appendingPathComponent("spending-reports-cache.json").path)
        XCTAssertEqual((cacheAttrs[.posixPermissions] as? NSNumber)?.intValue, 0o600)
    }
}
