/**
 * Tests for RfxKnowledge. The Data 360 search itself cannot run in Apex tests, so a stub Retriever is used;
 * the SQL text and the passage filtering are tested directly.
 */
@IsTest
private class RfxKnowledgeTest {
    private class StubRetriever implements RfxKnowledge.Retriever {
        private final List<RfxKnowledge.Passage> passages;
        private final Boolean fail;
        public String lastQuery;
        public Integer lastCandidates;

        StubRetriever(List<RfxKnowledge.Passage> passages, Boolean fail) {
            this.passages = passages;
            this.fail = fail;
        }

        public List<RfxKnowledge.Passage> search(String queryText, Integer candidates) {
            lastQuery = queryText;
            lastCandidates = candidates;
            if (fail) {
                throw new CalloutException('Data 360 is not reachable');
            }
            return passages;
        }
    }

    private static RfxKnowledge.Passage passage(String file, String text, Decimal score) {
        return new RfxKnowledge.Passage(file, 'https://example.test/' + file, text, score);
    }

    private static RFx_Question__c question(String text) {
        return new RFx_Question__c(Question_Text__c = text);
    }

    @IsTest
    static void shouldReturnNoKnowledge_WhenQuestionIsNull() {
        Assert.areEqual(RfxDraftJob.NO_KNOWLEDGE, RfxKnowledge.forQuestion(null), 'A null question has nothing to search for');
    }

    @IsTest
    static void shouldReturnNoKnowledge_WhenQuestionTextIsBlank() {
        RfxKnowledge.stub = new StubRetriever(new List<RfxKnowledge.Passage>{ passage('a.pdf', 'text', 0.9) }, false);
        Assert.areEqual(RfxDraftJob.NO_KNOWLEDGE, RfxKnowledge.forQuestion(question('  ')), 'A blank question has nothing to search for');
    }

    @IsTest
    static void shouldReturnNoKnowledge_WhenNoStubInTests() {
        Assert.areEqual(RfxDraftJob.NO_KNOWLEDGE, RfxKnowledge.forQuestion(question('Describe your SOC')), 'Tests must not call Data 360');
    }

    @IsTest
    static void shouldReturnNoKnowledge_WhenSearchFails() {
        RfxKnowledge.stub = new StubRetriever(null, true);
        Assert.areEqual(RfxDraftJob.NO_KNOWLEDGE, RfxKnowledge.forQuestion(question('Describe your SOC')), 'A failed search must fall back, not throw');
    }

    @IsTest
    static void shouldFlagSearchFailed_OnlyWhenSearchThrows() {
        RfxKnowledge.stub = new StubRetriever(null, true);
        Assert.isTrue(RfxKnowledge.build(question('Describe your SOC')).searchFailed, 'A thrown search is flagged');
        RfxKnowledge.stub = new StubRetriever(new List<RfxKnowledge.Passage>(), false);
        Assert.isFalse(RfxKnowledge.build(question('Describe your SOC')).searchFailed, 'An empty result is not a failure');
    }

    @IsTest
    static void shouldReturnNoKnowledge_WhenSearchFindsNothing() {
        RfxKnowledge.stub = new StubRetriever(new List<RfxKnowledge.Passage>(), false);
        Assert.areEqual(RfxDraftJob.NO_KNOWLEDGE, RfxKnowledge.forQuestion(question('Describe your SOC')), 'No passages means no knowledge');
    }

    @IsTest
    static void shouldReturnPassagesWithSourceNames_WhenSearchFindsMatches() {
        StubRetriever stubRetriever = new StubRetriever(new List<RfxKnowledge.Passage>{
            passage('Managed SOC.pdf', 'UVC runs a 24x7 SOC.', 0.80),
            passage('Capabilities.pptx', 'UVC offers MDR.', 0.90)
        }, false);
        RfxKnowledge.stub = stubRetriever;

        String result = RfxKnowledge.forQuestion(question('Describe your SOC'));

        Assert.areEqual('Source: Capabilities.pptx\nUVC offers MDR.\n\n---\n\nSource: Managed SOC.pdf\nUVC runs a 24x7 SOC.', result, 'Best score first, each passage labelled with its file');
        Assert.areEqual('Describe your SOC', stubRetriever.lastQuery, 'The question text is the search text');
        Assert.areEqual(RfxKnowledge.CANDIDATES, stubRetriever.lastCandidates, 'Asks the index for the candidate count');
    }

    @IsTest
    static void shouldDropPricingFiles() {
        String result = RfxKnowledge.format(new List<RfxKnowledge.Passage>{
            passage('UVC Price Book 2026.xlsx', 'Per-seat price list', 0.95),
            passage('UVC Pricing Template.docx', 'Recommended pricing', 0.94),
            passage('Managed SOC.pdf', 'UVC runs a 24x7 SOC.', 0.60)
        });
        Assert.areEqual('Source: Managed SOC.pdf\nUVC runs a 24x7 SOC.', result, 'Only the non-pricing file is kept');
    }

    @IsTest
    static void shouldDropWeakPassages() {
        Assert.areEqual(RfxDraftJob.NO_KNOWLEDGE, RfxKnowledge.format(new List<RfxKnowledge.Passage>{
            passage('Old.pdf', 'Barely related', 0.49)
        }), 'A score below MIN_SCORE is not grounding');
    }

    @IsTest
    static void shouldKeepPassage_WhenScoreEqualsMinimum() {
        String result = RfxKnowledge.format(new List<RfxKnowledge.Passage>{ passage('Edge.pdf', 'Edge case', RfxKnowledge.MIN_SCORE) });
        Assert.areEqual('Source: Edge.pdf\nEdge case', result, 'A score equal to MIN_SCORE is kept');
    }

    @IsTest
    static void shouldDropIncompletePassages() {
        Assert.areEqual(RfxDraftJob.NO_KNOWLEDGE, RfxKnowledge.format(new List<RfxKnowledge.Passage>{
            null,
            passage('NoText.pdf', ' ', 0.9),
            passage(null, 'No file name', 0.9),
            passage('NoScore.pdf', 'No score', null)
        }), 'Passages without text, file name or score are dropped');
    }

    @IsTest
    static void shouldDropDuplicatePassages() {
        String result = RfxKnowledge.format(new List<RfxKnowledge.Passage>{
            passage('A.pdf', 'Same text', 0.9),
            passage('A.pdf', 'Same text', 0.8)
        });
        Assert.areEqual('Source: A.pdf\nSame text', result, 'The same passage appears once');
    }

    @IsTest
    static void shouldLimitToMaxPassages() {
        List<RfxKnowledge.Passage> many = new List<RfxKnowledge.Passage>();
        for (Integer i = 0; i < RfxKnowledge.MAX_PASSAGES + 3; i++) {
            many.add(passage('File' + i + '.pdf', 'Text ' + i, 0.90 - (i * 0.01)));
        }
        Assert.areEqual(RfxKnowledge.MAX_PASSAGES, RfxKnowledge.format(many).split('\n\n---\n\n').size(), 'At most MAX_PASSAGES passages');
    }

    @IsTest
    static void shouldTruncateLongPassages() {
        String result = RfxKnowledge.format(new List<RfxKnowledge.Passage>{ passage('Long.pdf', 'x'.repeat(5000), 0.9) });
        Assert.areEqual('Source: Long.pdf\n'.length() + RfxKnowledge.MAX_PASSAGE_CHARS, result.length(), 'Passage text is cut to MAX_PASSAGE_CHARS');
    }

    @IsTest
    static void shouldReturnNoKnowledge_WhenPassagesNull() {
        Assert.areEqual(RfxDraftJob.NO_KNOWLEDGE, RfxKnowledge.format(null), 'Null passages mean no knowledge');
    }

    @IsTest
    static void shouldDetectPricingFilesByName() {
        Assert.isTrue(RfxKnowledge.isPricingFile('Sales Kit PRICING.xlsx'), 'Upper case pricing');
        Assert.isTrue(RfxKnowledge.isPricingFile('price-book.xlsx'), 'Price book');
        Assert.isFalse(RfxKnowledge.isPricingFile('Managed SOC.pdf'), 'Ordinary file');
        Assert.isFalse(RfxKnowledge.isPricingFile(null), 'Null name');
    }

    @IsTest
    static void shouldBuildSearchText_OnOneLineWithinLimit() {
        Assert.areEqual('Line one line two', RfxKnowledge.searchText(question('Line one\n\n  line   two ')), 'Whitespace collapsed');
        Assert.areEqual(RfxKnowledge.MAX_QUERY_CHARS, RfxKnowledge.searchText(question('y'.repeat(2000))).length(), 'Cut to MAX_QUERY_CHARS');
    }

    @IsTest
    static void shouldEscapeSearchTextInSql() {
        String sql = RfxKnowledge.buildSql('agency\'s \\ plan; DROP\nTABLE', 12);
        Assert.isTrue(sql.contains('\'agency\'\'s   plan; DROP TABLE\''), 'Quote doubled, backslash and newline replaced: ' + sql);
        Assert.isTrue(sql.contains('hybrid_search(TABLE(SalesKit_Docs_index__dlm), '), 'Searches the SalesKit_Docs index');
        Assert.isTrue(sql.contains(', \'\', 12) v'), 'Asks for 12 candidates');
        Assert.isTrue(sql.contains('JOIN SalesKit_Docs__dlm d ON d.id__c = c.SourceRecordId__c'), 'Joins the document table for the file name');
    }

    @IsTest
    static void shouldMapRowsToPassages_ByPosition() {
        List<RfxKnowledge.Passage> passages = RfxKnowledge.toPassages(new List<List<Object>>{
            new List<Object>{ 'Managed SOC.pdf', 'https://example.test/soc', 'UVC runs a 24x7 SOC.', '0.760040402412414600' },
            new List<Object>{ 'No score.pdf', null, 'Text', null },
            new List<Object>{ 'Too short' },
            null
        });

        Assert.areEqual(2, passages.size(), 'Short and null rows are skipped');
        Assert.areEqual('Managed SOC.pdf', passages[0].fileName, 'Cell 0 is the file name');
        Assert.areEqual('https://example.test/soc', passages[0].fileUrl, 'Cell 1 is the file URL');
        Assert.areEqual('UVC runs a 24x7 SOC.', passages[0].text, 'Cell 2 is the passage text');
        Assert.areEqual(0.760040402412414600, passages[0].score, 'Cell 3 is the score');
        Assert.isNull(passages[1].score, 'A missing score stays null');
    }

    @IsTest
    static void shouldMapNoPassages_WhenRowsNull() {
        Assert.isTrue(RfxKnowledge.toPassages(null).isEmpty(), 'Null rows give an empty list');
    }

    // ---- catalog block ----

    private static Id insertOffering(String name) {
        RFx_Offering__c o = new RFx_Offering__c(Name = name, Offering_Id__c = 'id-' + name, Active__c = true,
            Description__c = 'Catalog description of ' + name + '.');
        insert o;
        return o.Id;
    }

    private static RFx_Question__c questionWithOffering(String text, Id offeringId) {
        RFx_Question__c q = question(text);
        q.Offering__c = offeringId;
        return q;
    }

    @IsTest
    static void catalogTextComesBeforeSalesKit() {
        RfxTestData.grantRunner();
        System.runAs(new User(Id = UserInfo.getUserId())) {
            Id oid = insertOffering('Pentest');
            RfxKnowledge.stub = new StubRetriever(new List<RfxKnowledge.Passage>{ passage('Kit.pdf', 'Kit text.', 0.9) }, false);
            String text = RfxKnowledge.forQuestion(questionWithOffering('Describe testing', oid));
            Assert.isTrue(text.startsWith('Source: UVC Catalog \u2013 Pentest\n'), text);
            Assert.isTrue(text.indexOf('Source: UVC Catalog') < text.indexOf('Source: Kit.pdf'), text);
            Assert.isTrue(text.contains('\n\n---\n\nSource: Kit.pdf\nKit text.'), text);
        }
    }

    @IsTest
    static void salesKitUnchangedWhenNoOffering() {
        RfxKnowledge.stub = new StubRetriever(new List<RfxKnowledge.Passage>{ passage('Kit.pdf', 'Kit text.', 0.9) }, false);
        Assert.areEqual('Source: Kit.pdf\nKit text.', RfxKnowledge.forQuestion(question('Describe testing')));
    }

    @IsTest
    static void catalogOnlyWhenSalesKitEmpty() {
        RfxTestData.grantRunner();
        System.runAs(new User(Id = UserInfo.getUserId())) {
            Id oid = insertOffering('Pentest');
            RfxKnowledge.stub = new StubRetriever(new List<RfxKnowledge.Passage>(), false);
            RfxKnowledge.Result r = RfxKnowledge.build(questionWithOffering('Describe testing', oid));
            Assert.isTrue(r.text.startsWith('Source: UVC Catalog \u2013 Pentest'), r.text);
            Assert.isFalse(r.text.contains('---'), 'No Sales Kit part');
            Assert.areEqual(0, r.salesKitPassages);
            Assert.isTrue(r.salesKitSources.isEmpty());
        }
    }

    @IsTest
    static void buildReportsSuppliedSources() {
        RfxTestData.grantRunner();
        System.runAs(new User(Id = UserInfo.getUserId())) {
            Id oid = insertOffering('Pentest');
            RfxKnowledge.stub = new StubRetriever(new List<RfxKnowledge.Passage>{
                passage('A.pdf', 'First passage.', 0.9),
                passage('A.pdf', 'Second passage.', 0.8),
                passage('B.pdf', 'Third passage.', 0.7)
            }, false);
            RfxKnowledge.Result r = RfxKnowledge.build(questionWithOffering('Describe testing', oid));
            Assert.areEqual(new List<String>{ 'UVC Catalog \u2013 Pentest' }, r.catalogSources);
            Assert.areEqual(new List<String>{ 'A.pdf', 'B.pdf' }, r.salesKitSources, 'Distinct file names');
            Assert.areEqual(3, r.salesKitPassages, 'Repeats counted');
        }
    }

    @IsTest
    static void linkIsClickableOnlyForHttpUrls() {
        Assert.areEqual('<a href="https://x.test/a?b=1&amp;c=2" target="_blank" rel="noopener noreferrer">A &amp; B.pdf</a>',
            RfxKnowledge.link('A & B.pdf', 'https://x.test/a?b=1&c=2'));
        Assert.areEqual('Kit.pdf', RfxKnowledge.link('Kit.pdf', null), 'No URL: plain name');
        Assert.areEqual('Kit.pdf', RfxKnowledge.link('Kit.pdf', 'javascript:alert(1)'), 'Other schemes are never linked');
    }

    @IsTest
    static void priceInFileNameIsDropped() {
        RfxKnowledge.stub = new StubRetriever(new List<RfxKnowledge.Passage>{
            passage('Rates $500.pdf', 'Plain passage text.', 0.95),
            passage('Kit.pdf', 'Kit text.', 0.9)
        }, false);
        RfxKnowledge.Result r = RfxKnowledge.build(question('Describe testing'));
        Assert.areEqual('Source: Kit.pdf\nKit text.', r.text);
        Assert.isFalse(r.text.contains('Rates'), r.text);
        Assert.areEqual(new List<String>{ 'Kit.pdf' }, r.salesKitSources);
        Assert.areEqual(1, r.salesKitPassages, 'The dropped passage is not counted');
    }

    @IsTest
    static void questionWithoutLookupsStillWorks() {
        // The question was not queried with the lookup fields, as in RfxDraftTest.
        RFx_Question__c q = new RFx_Question__c(Allowed_Values__c = 'C', Answer_Type__c = 'Fixed choice', Question_Text__c = 'Q');
        RfxKnowledge.stub = new StubRetriever(new List<RfxKnowledge.Passage>(), false);
        Assert.areEqual(RfxDraftJob.NO_KNOWLEDGE, RfxKnowledge.forQuestion(q));
        Assert.isTrue(RfxKnowledge.build(q).catalogSources.isEmpty());
    }

    @IsTest
    static void searchFailureStillReturnsCatalog() {
        RfxTestData.grantRunner();
        System.runAs(new User(Id = UserInfo.getUserId())) {
            Id oid = insertOffering('Pentest');
            RfxKnowledge.stub = new StubRetriever(null, true);
            RfxKnowledge.Result r = RfxKnowledge.build(questionWithOffering('Describe testing', oid));
            Assert.isTrue(r.text.startsWith('Source: UVC Catalog \u2013 Pentest'), r.text);
            Assert.areEqual(0, r.salesKitPassages);
        }
    }

    @IsTest
    static void salesKitPassageWithPriceIsScrubbed() {
        String text = RfxKnowledge.format(new List<RfxKnowledge.Passage>{
            passage('Kit.pdf', 'UVC runs a SOC. It costs $500 per month. Analysts are US based.', 0.9)
        });
        Assert.areEqual('Source: Kit.pdf\nUVC runs a SOC. Analysts are US based.', text);
        Assert.areEqual(RfxDraftJob.NO_KNOWLEDGE, RfxKnowledge.format(new List<RfxKnowledge.Passage>{
            passage('Kit.pdf', 'Only $500 per month.', 0.9)
        }), 'A passage that is all price wording is dropped');
    }
}