@IsTest
private class RfxCatalogParserTest {

    private static RfxCatalogParser.Catalog load() {
        String body = [SELECT Body FROM StaticResource WHERE Name = 'RFx_Mock_Catalog' LIMIT 1].Body.toString();
        return RfxCatalogParser.parse(body);
    }

    private static RfxCatalogParser.Offering find(RfxCatalogParser.Catalog c, String id) {
        for (RfxCatalogParser.Offering o : c.offerings) {
            if (o.id == id) {
                return o;
            }
        }
        return null;
    }

    private static void assertNoPrice(String label, String value) {
        System.assert(!RfxCatalogParser.wouldScrub(value), label + ' still matches a price pattern: ' + value);
    }

    @IsTest
    static void returnsAllOffersAndKeepsRetired() {
        RfxCatalogParser.Catalog c = load();
        System.assertEquals('4.0', c.schemaVersion);
        System.assertEquals(6, c.offerings.size());
        Set<String> ids = new Set<String>();
        for (RfxCatalogParser.Offering o : c.offerings) {
            ids.add(o.id);
        }
        System.assertEquals(new Set<String>{ 'off_a', 'off_b', 'off_c', 'off_d', 'off_e', 'off_g' }, ids);
        System.assertEquals('retired', find(c, 'off_c').lifecycleStatus);
        System.assertEquals('active', find(c, 'off_a').lifecycleStatus);
        System.assertEquals('Alpha Service', find(c, 'off_a').fields.get('Name'));
        System.assertEquals(Date.newInstance(2026, 11, 1), find(c, 'off_a').updated);
        System.assertEquals('2', find(c, 'off_a').version);
    }

    @IsTest
    static void neverCopiesPricingFields() {
        RfxCatalogParser.Catalog c = load();
        Set<String> allowed = new Set<String>(RfxCatalogParser.OFFERING_FIELDS.values());
        for (RfxCatalogParser.Offering o : c.offerings) {
            System.assert(allowed.containsAll(o.fields.keySet()), o.id + ' has non-whitelisted keys: ' + o.fields.keySet());
        }
        RfxCatalogParser.Offering b = find(c, 'off_b');
        System.assertEquals('Bravo description.', b.fields.get('Description__c'));
        String all = JSON.serialize(c);
        for (String banned : new List<String>{ 'sku_3d_6m_global', 'sku_3d_12m_global', 'PRICINGNOTE-ALPHA', 'PXFACTOR-ALPHA',
                'UPSELL-ALPHA', 'COMMERCIAL-ALPHA', 'ICP-ALPHA', 'NEWPRICE-7777', '12000', '22000' }) {
            System.assert(!all.contains(banned), 'The parsed catalog contains ' + banned);
        }
    }

    @IsTest
    static void scrubsAllPriceFormats() {
        RfxCatalogParser.Catalog c = load();
        System.assertEquals('Ran 240 days per year.', find(c, 'off_d').fields.get('Proof_Points__c'));
        String scope = find(c, 'off_e').fields.get('Scope__c');
        System.assert(!scope.contains('20% off'), scope);
        System.assert(!scope.contains('USD 100'), scope);
        System.assert(!scope.contains('per seat'), scope);
        System.assertEquals('Covers 10 hosts. Delivered per month.', scope);
        for (RfxCatalogParser.Offering o : c.offerings) {
            for (String k : o.fields.keySet()) {
                assertNoPrice(o.id + '.' + k, o.fields.get(k));
            }
        }
        System.assertEquals(true, find(c, 'off_d').priceTextRemoved);
        System.assertEquals(true, find(c, 'off_e').priceTextRemoved);
        System.assertEquals(false, find(c, 'off_a').priceTextRemoved);
        System.assert(c.priceRemoved >= 4, 'priceRemoved ' + c.priceRemoved);
    }

    @IsTest
    static void keepsPricingWordWithoutAmount() {
        RfxCatalogParser.Catalog c = load();
        System.assertEquals('Escalate pricing questions to the deal desk.', find(c, 'off_d').fields.get('Escalate_When__c'));
        System.assertEquals('Escalate to the practice lead for novel scope.', find(c, 'off_a').fields.get('Escalate_When__c'));
    }

    @IsTest
    static void oddShapesDoNotCrash() {
        RfxCatalogParser.Offering d = find(load(), 'off_d');
        System.assertEquals('NIST 800-53\nISO 27001', d.fields.get('Frameworks__c'));
        System.assertEquals(null, d.fields.get('Description__c'));
        System.assert(!d.fields.containsKey('Description__c'));
        System.assertEquals(null, d.owner);
        // an array holding an object is not a list of scalars
        String json = '{"schema_version":"4.0","offerings":{"x":{"nm":"X","desc":[{"a":1}],"scope":[1,"two",null],"dur":{"a":[1,2]},"sla":"ok"}}}';
        RfxCatalogParser.Offering x = RfxCatalogParser.parse(json).offerings[0];
        System.assertEquals(null, x.fields.get('Description__c'));
        System.assertEquals('1\ntwo', x.fields.get('Scope__c'));
        System.assertEquals(null, x.fields.get('Duration__c'));
        System.assertEquals('ok', x.fields.get('SLA__c'));
    }

    @IsTest
    static void sentinelsBecomeNull() {
        System.assertEquals(null, RfxCatalogParser.clean('~BLANK~'));
        System.assertEquals(null, RfxCatalogParser.clean('~NOT_APPLICABLE~'));
        System.assertEquals(null, RfxCatalogParser.clean('~NONE_DOC~'));
        System.assertEquals(null, RfxCatalogParser.clean(null));
        System.assertEquals(null, RfxCatalogParser.clean('   '));
        System.assertEquals('text', RfxCatalogParser.clean('  text '));
        System.assertEquals('a\nb', RfxCatalogParser.clean(new List<Object>{ 'a', '~BLANK~', 'b' }));
        System.assertEquals(null, RfxCatalogParser.clean(new Map<String, Object>{ 'a' => 1 }));
        System.assertEquals(null, RfxCatalogParser.clean(new List<Object>{ new Map<String, Object>() }));
        RfxCatalogParser.Offering b = find(load(), 'off_b');
        System.assert(!b.fields.containsKey('Certifications__c'));
        System.assert(!b.fields.containsKey('Limitations__c'));
        System.assert(!find(load(), 'off_d').fields.containsKey('Limitations__c'));
    }

    @IsTest
    static void companyTexts() {
        RfxCatalogParser.Catalog c = load();
        for (String k : new List<String>{ 'proposal_disclaimer', 'marketing.mission', 'marketing.company_description' }) {
            System.assert(c.companyTexts.containsKey(k), 'missing ' + k);
        }
        for (String k : new List<String>{ 'invoicing_terms', 'oss_pricing_guidance', 'sales_currency', 'marketing.value_prop', 'marketing' }) {
            System.assert(!c.companyTexts.containsKey(k), 'must not contain ' + k);
        }
        System.assertEquals(14, c.companyTexts.size());
        for (String k : c.companyTexts.keySet()) {
            System.assert(RfxCatalogParser.COMPANY_KEYS.contains(k), k);
            assertNoPrice('company ' + k, c.companyTexts.get(k));
        }
        System.assertEquals('This proposal is for discussion only. Terms remain subject to agreement.', c.companyTexts.get('proposal_disclaimer'));
    }

    @IsTest
    static void collectsRetiredEvents() {
        RfxCatalogParser.Catalog c = load();
        System.assertEquals(new Set<String>{ 'off_old' }, c.retiredEventIds);
    }

    @IsTest
    static void rejectsBadShape() {
        for (String bad : new List<String>{ '{"schema_version":"3","offerings":{}}', 'not json', '', '[1,2]',
                '{"schema_version":"4.0"}', '{"schema_version":"4.0","offerings":[]}' }) {
            try {
                RfxCatalogParser.parse(bad);
                System.assert(false, 'Expected CatalogException for: ' + bad);
            } catch (RfxCatalogParser.CatalogException e) {
                System.assertNotEquals(null, e.getMessage());
            }
        }
    }

    @IsTest
    static void scrubKeepsOtherSentences() {
        System.assertEquals('Do X. Do Y.', RfxCatalogParser.scrub('Do X. Costs $12,000 per year. Do Y.'));
        System.assertEquals('Plain text stays.\nSecond line.', RfxCatalogParser.scrub('  Plain text stays.\nSecond line.  '));
        System.assertEquals('Keep.\nAlso keep.', RfxCatalogParser.scrub('Keep.\nBilled per seat.\nAlso keep.'));
        System.assertEquals(null, RfxCatalogParser.scrub('Costs $5.'));
        System.assertEquals(null, RfxCatalogParser.scrub('   '));
        System.assertEquals(null, RfxCatalogParser.scrub(null));
    }

    @IsTest
    static void scrubAdversarialFormats() {
        List<String> prices = new List<String>{
            'Fee is US$  100.', 'Pay 100 dollars.', 'Costs €100.', 'Costs $  100.', 'Costs USD 1,000.',
            'Use sku_3d_6m_global.', 'Tier 2 applies.', 'Get 20% off.', 'Discount of 15 percent: 15% discount.',
            'Billed per seat.', 'Costs £50.', 'About 5 euros.', 'usd 100 total.', 'PER USER pricing applies.', 'TIER2 applies.',
            'Costs 100 \u20AC.', 'Costs 5,000$.', 'Costs 100 $.', 'Costs 20\u00A3.', 'Costs 1,500   \u00A5 total.'
        };
        for (String s : prices) {
            System.assertEquals(null, RfxCatalogParser.scrub(s), 'Not removed: ' + s);
            System.assertEquals('Keep this.', RfxCatalogParser.scrub('Keep this. ' + s), 'Neighbour lost for: ' + s);
        }
        for (String s : new List<String>{ 'Delivered per month.', 'Ask about pricing.', 'Ask about discounts.', 'Runs 3 times per year.', 'Per day coverage.' }) {
            System.assertEquals(s, RfxCatalogParser.scrub(s), 'Wrongly removed: ' + s);
        }
    }

    @IsTest
    static void identityStringsWithPricesAreRejected() {
        RfxCatalogParser.Catalog c = load();
        System.assertEquals(null, find(c, 'off_f'));
        System.assertEquals(new List<String>{ 'off_f' }, c.rejected);
        RfxCatalogParser.Offering g = find(c, 'off_g');
        System.assertNotEquals(null, g);
        System.assertEquals(null, g.owner);
        System.assertEquals(null, g.fields.get('Aliases__c'));
        System.assertEquals('Golf Service', g.fields.get('Name'));
        String all = JSON.serialize(c);
        System.assert(!all.contains('Service $500'));
        System.assert(!all.contains('Ada $5'));
        for (RfxCatalogParser.Offering o : c.offerings) {
            for (String v : new List<String>{ o.id, o.owner, o.version, o.recordStatus, o.lifecycleStatus }) {
                assertNoPrice('identity of ' + o.id, v);
            }
        }
        // price in the key: offering skipped
        RfxCatalogParser.Catalog k = RfxCatalogParser.parse('{"schema_version":"4.0","offerings":{"sku_x1":{"nm":"N"},"ok":{"nm":"Ok","version":"US$ 5","status":"USD 1"}}}');
        System.assertEquals(new List<String>{ 'sku_x1' }, k.rejected);
        System.assertEquals(1, k.offerings.size());
        System.assertEquals(null, k.offerings[0].version);
        System.assertEquals(null, k.offerings[0].recordStatus);
        System.assert(!k.offerings[0].fields.containsKey('Record_Status__c'));
    }

    @IsTest
    static void statusIsStored() {
        System.assertEquals('approved', find(load(), 'off_a').recordStatus);
        System.assertEquals('approved', find(load(), 'off_a').fields.get('Record_Status__c'));
        System.assertEquals('Record_Status__c', RfxCatalogParser.OFFERING_FIELDS.get('status'));
    }
}