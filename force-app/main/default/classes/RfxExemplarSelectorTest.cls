@IsTest
private class RfxExemplarSelectorTest {
    private static RFx_Exemplar__c ex(String question, String answer, String category, String shape) {
        return new RFx_Exemplar__c(Question__c = question, Answer__c = answer, Category__c = category, Shape__c = shape);
    }

    private static User me() {
        return new User(Id = UserInfo.getUserId());
    }

    /** Standard User plus a test permission set with read access to RFx Exemplar, or none. */
    private static User reader(Boolean exemplarRead) {
        Profile p = [SELECT Id FROM Profile WHERE Name = 'Standard User' LIMIT 1];
        String uniq = String.valueOf(Crypto.getRandomInteger()).replace('-', '');
        User u = new User(Alias = 'rfxsel', Email = 'rfxsel' + uniq + '@example.test', EmailEncodingKey = 'UTF-8',
            LastName = 'Selector', LanguageLocaleKey = 'en_US', LocaleSidKey = 'en_US', ProfileId = p.Id,
            TimeZoneSidKey = 'America/New_York', Username = 'rfxsel' + uniq + '@example.test');
        System.runAs(me()) {
            insert u;
            if (exemplarRead) {
                PermissionSet ps = new PermissionSet(Name = 'RfxSelTest' + uniq.left(10), Label = 'RfxSelTest' + uniq.left(10));
                insert ps;
                insert new ObjectPermissions(ParentId = ps.Id, SobjectType = 'RFx_Exemplar__c', PermissionsRead = true);
                List<FieldPermissions> fps = new List<FieldPermissions>();
                for (String f : new List<String>{ 'Answer__c', 'Category__c', 'Question__c', 'Shape__c' }) {
                    fps.add(new FieldPermissions(ParentId = ps.Id, SobjectType = 'RFx_Exemplar__c',
                        Field = 'RFx_Exemplar__c.' + f, PermissionsRead = true));
                }
                insert fps;
                insert new PermissionSetAssignment(AssigneeId = u.Id, PermissionSetId = ps.Id);
            }
        }
        return u;
    }

    private static void insertSample() {
        insert new List<RFx_Exemplar__c>{
            new RFx_Exemplar__c(Key__c = 'k|s|1', Question__c = 'Do you perform background checks on all employees?',
                Answer__c = 'Yes. [UVC] screens every employee before access is granted.', Category__c = 'Human Resources',
                Shape__c = 'yes_no_with_explanation'),
            new RFx_Exemplar__c(Key__c = 'k|s|2', Question__c = 'Describe your incident response retainer.',
                Answer__c = '[UVC] offers an incident response retainer with a [NUMBER]-hour callback.', Category__c = 'Support',
                Shape__c = 'narrative'),
            new RFx_Exemplar__c(Key__c = 'k|s|3', Question__c = 'What is the contact phone number?',
                Answer__c = '[PHONE].', Category__c = 'Contact Information', Shape__c = 'short_fact')
        };
    }

    // ---------- pure helpers ----------

    @IsTest
    static void keywordsAreLowercaseLongWordsWithoutStopwordsOrPlaceholders() {
        Set<String> k = RfxExemplarSelector.keywords('Does [CLIENT] require Background CHECKS for your employees, and the SOC?');
        Assert.isTrue(k.contains('background'), String.valueOf(k));
        Assert.isTrue(k.contains('checks'), String.valueOf(k));
        Assert.isTrue(k.contains('employees'), String.valueOf(k));
        Assert.isTrue(k.contains('require'), String.valueOf(k));
        Assert.isFalse(k.contains('client'), 'placeholder tokens are not keywords');
        Assert.isFalse(k.contains('does'), 'stopword');
        Assert.isFalse(k.contains('your'), 'stopword');
        Assert.isFalse(k.contains('soc'), '3 characters or fewer');
        Assert.isFalse(k.contains('and'));
        Assert.isTrue(RfxExemplarSelector.keywords(null).isEmpty());
        Assert.isTrue(RfxExemplarSelector.keywords('  ').isEmpty());
    }

    @IsTest
    static void scoreWeighsCategoryShapeAndKeywords() {
        Set<String> words = RfxExemplarSelector.keywords('Do you perform background checks on employees?');
        RFx_Exemplar__c e = ex('Are background checks done for new employees?', 'Yes.', 'HUMAN resources', 'yes_no_with_explanation');
        Integer all = RfxExemplarSelector.score(words, 'Human Resources', 'yes_no_with_explanation', e);
        Assert.areEqual(RfxExemplarSelector.CATEGORY_WEIGHT + RfxExemplarSelector.SHAPE_WEIGHT + 3, all,
            'category (case-insensitive) + shape + 3 shared keywords (background, checks, employees)');
        Assert.areEqual(3, RfxExemplarSelector.score(words, 'Support', 'narrative', e), 'keywords only');
        Assert.areEqual(RfxExemplarSelector.CATEGORY_WEIGHT, RfxExemplarSelector.score(new Set<String>(), 'human resources', null, e));
        Assert.areEqual(RfxExemplarSelector.SHAPE_WEIGHT, RfxExemplarSelector.score(new Set<String>(), null, 'yes_no_with_explanation', e));
        Assert.areEqual(0, RfxExemplarSelector.score(new Set<String>(), null, null, ex('x', 'y', null, null)), 'blank never matches blank');
        Assert.isTrue(RfxExemplarSelector.CATEGORY_WEIGHT > RfxExemplarSelector.SHAPE_WEIGHT);
    }

    @IsTest
    static void rankTakesTopScoringAndDropsZero() {
        List<RFx_Exemplar__c> pool = new List<RFx_Exemplar__c>{
            ex('Unrelated question about parking', 'A', 'Facilities', 'list'),
            ex('Do you check employees backgrounds?', 'B', 'Human Resources', 'yes_no_with_explanation'),
            ex('Are background checks performed?', 'C', 'Compliance', 'narrative'),
            ex('Describe onboarding of employees', 'D', 'Human Resources', 'narrative')
        };
        List<RFx_Exemplar__c> top = RfxExemplarSelector.rank('Do you perform background checks on employees?',
            'Human Resources', 'yes_no_with_explanation', pool, 2);
        Assert.areEqual(2, top.size());
        Assert.areEqual('B', top[0].Answer__c, 'category + shape + keyword wins');
        Assert.areEqual('D', top[1].Answer__c, 'category + keyword beats keywords only');

        List<RFx_Exemplar__c> three = RfxExemplarSelector.rank('Do you perform background checks on employees?',
            'Human Resources', 'yes_no_with_explanation', pool, 10);
        Assert.areEqual(RfxExemplarSelector.MAX_EXEMPLARS, three.size(), 'never more than MAX_EXEMPLARS');
        for (RFx_Exemplar__c e : three) {
            Assert.areNotEqual('A', e.Answer__c, 'score 0 is never picked');
        }
        Assert.isTrue(RfxExemplarSelector.rank('Parking garage?', null, null, new List<RFx_Exemplar__c>{
            ex('Describe onboarding', 'x', 'HR', 'narrative') }, 2).isEmpty());
        Assert.isTrue(RfxExemplarSelector.rank('anything', null, null, null, 2).isEmpty());
    }

    @IsTest
    static void rankSkipsBlankAnswersAndKeepsInputOrderOnTies() {
        List<RFx_Exemplar__c> pool = new List<RFx_Exemplar__c>{
            ex('Background checks?', '  ', 'HR', 'list'),
            ex('Background checks first', 'first', 'HR', 'list'),
            ex('Background checks second', 'second', 'HR', 'list')
        };
        List<RFx_Exemplar__c> top = RfxExemplarSelector.rank('background checks', null, null, pool, 2);
        Assert.areEqual(2, top.size());
        Assert.areEqual('first', top[0].Answer__c);
        Assert.areEqual('second', top[1].Answer__c);
    }

    @IsTest
    static void formatNumbersExamplesAndCapsLengths() {
        String block = RfxExemplarSelector.format(new List<RFx_Exemplar__c>{
            ex('Q one?', 'A one.', null, null), ex('Q two?', 'A two.', null, null) });
        Assert.areEqual('Example 1\nQuestion: Q one?\nAnswer: A one.\n\nExample 2\nQuestion: Q two?\nAnswer: A two.', block);

        String longAnswer = 'word '.repeat(2000);
        String capped = RfxExemplarSelector.format(new List<RFx_Exemplar__c>{
            ex('Q1', longAnswer, null, null), ex('Q2', longAnswer, null, null), ex('Q3', longAnswer, null, null) });
        Assert.isTrue(capped.length() <= RfxExemplarSelector.MAX_BLOCK_CHARS, 'block cap: ' + capped.length());
        Assert.isTrue(capped.contains('Example 2'), 'two capped answers fit');
        for (String part : capped.split('\n')) {
            if (part.startsWith('Answer: ')) {
                Assert.isTrue(part.length() - 'Answer: '.length() <= RfxExemplarSelector.MAX_ANSWER_CHARS, 'answer cap');
            }
        }
        Assert.areEqual('', RfxExemplarSelector.format(new List<RFx_Exemplar__c>()));
        Assert.areEqual('', RfxExemplarSelector.format(null));
    }

    @IsTest
    static void formatDropsPriceSentences() {
        String block = RfxExemplarSelector.format(new List<RFx_Exemplar__c>{
            ex('Pricing model?', 'Pricing is agreed for each contract term. It costs $500 per month.', null, null),
            ex('Rates?', 'Fee is USD 900 yearly.', null, null) });
        Assert.isFalse(RfxCatalogParser.wouldScrub(block), block);
        Assert.isTrue(block.contains('Pricing is agreed for each contract term.'), block);
        Assert.isFalse(block.contains('Example 2'), 'an answer that is all price text is dropped: ' + block);
    }

    @IsTest
    static void shapeOfQuestion() {
        Assert.areEqual('yes_no_with_explanation', RfxExemplarSelector.shapeOf(new RFx_Question__c(Question_Text__c = 'Do you test your BCP?')));
        Assert.areEqual('yes_no_with_explanation', RfxExemplarSelector.shapeOf(new RFx_Question__c(Question_Text__c = 'Is the service 24x7?')));
        Assert.areEqual('yes_no_with_explanation', RfxExemplarSelector.shapeOf(new RFx_Question__c(Question_Text__c = 'Comply',
            Allowed_Values__c = 'C;PC;NC', Answer_Location__c = '{"sheet":"S","answer":"D7","choice":"C7"}')));
        Assert.areEqual('list', RfxExemplarSelector.shapeOf(new RFx_Question__c(Question_Text__c = 'List all certifications held.')));
        Assert.areEqual('narrative', RfxExemplarSelector.shapeOf(new RFx_Question__c(Question_Text__c = 'Describe your SOC.')));
        Assert.areEqual('narrative', RfxExemplarSelector.shapeOf(new RFx_Question__c(Question_Text__c = 'Explain how you triage alerts.')));
        Assert.isNull(RfxExemplarSelector.shapeOf(new RFx_Question__c(Question_Text__c = 'Company name')));
        Assert.isNull(RfxExemplarSelector.shapeOf(new RFx_Question__c()));
        Assert.isNull(RfxExemplarSelector.shapeOf(null));
        Assert.areEqual('narrative', RfxExemplarSelector.shapeOf(new RFx_Question__c(Question_Text__c = 'Describe your SOC.\nInclude staffing.')),
            'multi-line text still matches the opening word');
        Assert.isNull(RfxExemplarSelector.shapeOf(new RFx_Question__c(Question_Text__c = 'Island locations')), '"Is" must be a whole word');
        Assert.areEqual('yes_no_with_explanation', RfxExemplarSelector.shapeOf(new RFx_Question__c(Question_Text__c = 'Do x?',
            Answer_Location__c = '{not json')), 'a bad Answer Location falls back to the text');
    }

    // ---------- eligibility (review fix I1) ----------

    @IsTest
    static void domainWordsAreStopwords() {
        Set<String> k = RfxExemplarSelector.keywords('Security service services cyber company organization support data '
            + 'information provider solution solutions customer customers');
        Assert.isTrue(k.isEmpty(), String.valueOf(k));
    }

    @IsTest
    static void shapeOnlyMatchIsNotEligible() {
        List<RFx_Exemplar__c> pool = new List<RFx_Exemplar__c>{ ex('Describe onboarding steps', 'x', 'HR', 'list') };
        Assert.isTrue(RfxExemplarSelector.rank('Parking garage hours?', 'Facilities', 'list', pool, 2).isEmpty(),
            'shape alone never makes an exemplar eligible');
    }

    @IsTest
    static void oneSharedKeywordIsNotEligible() {
        List<RFx_Exemplar__c> pool = new List<RFx_Exemplar__c>{
            ex('Security monitoring hours for the data center?', 'x', 'Other', 'narrative') };
        // Shares "monitoring" only: "security" and "data" are stopwords. Same shape does not help.
        Assert.isTrue(RfxExemplarSelector.rank('Which security monitoring tools handle your data?', 'Technical Approach',
            'narrative', pool, 2).isEmpty());
    }

    @IsTest
    static void categoryMatchAloneIsEligible() {
        List<RFx_Exemplar__c> pool = new List<RFx_Exemplar__c>{ ex('Unrelated wording entirely', 'x', 'human RESOURCES', null) };
        List<RFx_Exemplar__c> top = RfxExemplarSelector.rank('Parking garage?', 'Human Resources', null, pool, 2);
        Assert.areEqual(1, top.size());
    }

    @IsTest
    static void twoSharedKeywordsAreEligible() {
        List<RFx_Exemplar__c> pool = new List<RFx_Exemplar__c>{ ex('Are background checks done?', 'x', 'Other', 'list') };
        Assert.areEqual(1, RfxExemplarSelector.rank('Background checks for staff?', 'Technical Approach', null, pool, 2).size());
    }

    @IsTest
    static void shapeRanksAmongEligible() {
        List<RFx_Exemplar__c> pool = new List<RFx_Exemplar__c>{
            ex('Background checks performed?', 'plain', 'Other', 'list'),
            ex('Background checks performed?', 'shaped', 'Other', 'yes_no_with_explanation') };
        List<RFx_Exemplar__c> top = RfxExemplarSelector.rank('Background checks performed yearly?', null, 'yes_no_with_explanation', pool, 2);
        Assert.areEqual(2, top.size());
        Assert.areEqual('shaped', top[0].Answer__c, 'shape is a ranking boost');
    }

    @IsTest
    static void forRfxQuestionNeverThrows() {
        Assert.areEqual('', RfxExemplarSelector.forQuestion(new RFx_Question__c(Question_Text__c = 'Do you run background checks?',
            Answer_Location__c = '{not json')));
    }

    // ---------- with records ----------

    @IsTest
    static void forQuestionReturnsBestMatchesFromRecords() {
        insertSample();
        User u = reader(true);
        String block;
        Test.startTest();
        System.runAs(u) {
            block = RfxExemplarSelector.forQuestion('Do you run background checks on employees?', 'Human Resources', 'yes_no_with_explanation');
        }
        Test.stopTest();
        Assert.isTrue(block.startsWith('Example 1\nQuestion: Do you perform background checks on all employees?\nAnswer: Yes. [UVC] screens'), block);
        Assert.isFalse(block.contains('Example 2'), 'the other records score 0: ' + block);
    }

    @IsTest
    static void forQuestionDefaultsToTwo() {
        insert new List<RFx_Exemplar__c>{
            new RFx_Exemplar__c(Key__c = 'k|a|1', Question__c = 'Background checks one?', Answer__c = 'One.', Category__c = 'HR'),
            new RFx_Exemplar__c(Key__c = 'k|a|2', Question__c = 'Background checks two?', Answer__c = 'Two.', Category__c = 'HR'),
            new RFx_Exemplar__c(Key__c = 'k|a|3', Question__c = 'Background checks three?', Answer__c = 'Three.', Category__c = 'HR')
        };
        User u = reader(true);
        String block;
        System.runAs(u) {
            block = RfxExemplarSelector.forQuestion('Background checks?', 'HR', null);
        }
        Assert.isTrue(block.contains('Example 2'), block);
        Assert.isFalse(block.contains('Example 3'), 'default is ' + RfxExemplarSelector.DEFAULT_EXEMPLARS);
        Assert.areEqual(2, RfxExemplarSelector.DEFAULT_EXEMPLARS);
        Assert.areEqual(3, RfxExemplarSelector.MAX_EXEMPLARS);
    }

    @IsTest
    static void forQuestionEmptyWhenNothingMatches() {
        insertSample();
        User u = reader(true);
        String block;
        System.runAs(u) {
            block = RfxExemplarSelector.forQuestion('Parking garage hours?', 'Facilities', 'table');
        }
        Assert.areEqual('', block);
    }

    @IsTest
    static void forQuestionEmptyWhenNoRecords() {
        User u = reader(true);
        String block;
        System.runAs(u) {
            block = RfxExemplarSelector.forQuestion('Do you run background checks?', 'Human Resources', 'yes_no_with_explanation');
        }
        Assert.areEqual('', block);
    }

    @IsTest
    static void forQuestionEmptyWithoutAccess() {
        insertSample();
        User u = reader(false);
        String block;
        System.runAs(u) {
            block = RfxExemplarSelector.forQuestion('Do you perform background checks on all employees?', 'Human Resources',
                'yes_no_with_explanation');
        }
        Assert.areEqual('', block, 'no access to RFx Exemplar: no exemplars, no error');
    }

    @IsTest
    static void forRfxQuestionUsesTopicAndShapeAndSkipsFixedChoice() {
        insertSample();
        User u = reader(true);
        String free;
        String fixed;
        System.runAs(u) {
            free = RfxExemplarSelector.forQuestion(new RFx_Question__c(Question_Text__c = 'Describe your retainer for incident response.',
                Topic__c = 'Support', Answer_Type__c = 'Free text'));
            fixed = RfxExemplarSelector.forQuestion(new RFx_Question__c(Question_Text__c = 'Describe your retainer for incident response.',
                Topic__c = 'Support', Answer_Type__c = 'Fixed choice', Allowed_Values__c = 'Yes;No'));
        }
        Assert.isTrue(free.contains('incident response retainer'), free);
        Assert.areEqual('', fixed, 'Fixed choice answers are one allowed value: no exemplars');
        Assert.areEqual('', RfxExemplarSelector.forQuestion((RFx_Question__c) null));
    }
}
