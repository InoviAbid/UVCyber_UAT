@IsTest
private class RfxCatalogTest {
    @TestSetup
    static void setup() {
        RfxTestData.grantRunner();
    }

    private static RFx_Offering__c offering(String name, Boolean active, String searchText) {
        return new RFx_Offering__c(Name = name, Offering_Id__c = 'id-' + name, Active__c = active, Search_Text__c = searchText,
            Description__c = 'Description of ' + name + '.', Methodology__c = 'Method of ' + name + '.');
    }

    private static Id idOf(String name) {
        return [SELECT Id FROM RFx_Offering__c WHERE Name = :name].Id;
    }

    @IsTest
    static void activeOfferingsExcludesRetired() {
        System.runAs(new User(Id = UserInfo.getUserId())) {
            insert new List<RFx_Offering__c>{ offering('Beta', true, 'x'), offering('Alpha', true, 'x'), offering('Old', false, 'x') };
            List<RFx_Offering__c> rows = RfxCatalog.activeOfferings();
            Assert.areEqual(2, rows.size());
            Assert.areEqual('Alpha', rows[0].Name, 'Ordered by name');
            Assert.areEqual('Beta', rows[1].Name);
        }
    }

    @IsTest
    static void offeringListForPromptHasOneLinePerActive() {
        System.runAs(new User(Id = UserInfo.getUserId())) {
            insert new List<RFx_Offering__c>{ offering('Alpha', true, 'x'), offering('Beta', true, 'x'), offering('Old', false, 'x') };
            List<String> lines = RfxCatalog.offeringListForPrompt().split('\n');
            Assert.areEqual(2, lines.size());
            Assert.areEqual('id-Alpha: Alpha', lines[0]);
            Assert.areEqual('id-Beta: Beta', lines[1]);
        }
    }

    @IsTest
    static void matchByKeywordsFindsBest() {
        System.runAs(new User(Id = UserInfo.getUserId())) {
            insert new List<RFx_Offering__c>{
                offering('Pentest', true, 'penetration testing web application security assessment'),
                offering('Cloud', true, 'cloud migration architecture review')
            };
            List<Id> hits = RfxCatalog.matchByKeywords('Describe your penetration testing approach for web applications');
            Assert.areEqual(new List<Id>{ idOf('Pentest') }, hits);
        }
    }

    /**
     * Real Search Text (name, short name, aliases, description, service concept, methodology) of five active
     * offerings in uvc_services.json, built as RfxCatalogSync.searchText builds it. No price text.
     * Key -> { Name, Search_Text__c }.
     */
    private static Map<String, List<String>> realOfferings() {
        return new Map<String, List<String>>{
            'oss_apppt_webapi' => new List<String>{ 'Web & API Penetration Testing',
                'Web & API Penetration Testing\nPT\nWeb/API Penetration Testing; API Penetration Testing; PT\nAn UltraViolet Cyber, Inc. (hereafter referred to as "UltraViolet") Web & API Penetration Test ("PT") is a point-in-time service that uses manual and tool-assisted security analysis and testing of Customer-authorized web applications and APIs to identify and validate coding weaknesses and exploitable vulnerabilities. The service produces a final report that includes an executive summary, detailed findings, supporting evidence, and remediation guidance for each vulnerability reported.\nInputs: Customer provides the approved application or API, user roles, authentication, populated test data, demonstrations, and relevant API or architecture documentation.\n\nParticipants: UltraViolet practitioners test the target with Customer technical coordination.\n\nWork flow: Tool-assisted discovery feeds manual adversarial testing of accessible functions, authorization boundaries, and business logic. Practitioners validate weaknesses, assess risk, and report evidence and remediation guidance.\n\nDecisions: Customer authorizes the target and restrictions and makes scoped workflows accessible. The selected service option controls coverage and any included revalidation.\n\nOutputs: Customer receives risk-ranked findings and remediation guidance, with revalidation status when included in the selected option.\n\nBoundaries: Testing is limited to approved targets and accessible functionality. Mobile, thick-client, network, source-code, third-party, and denial-of-service testing require separate scope or authorization.\nThe UltraViolet approach to PT is a structured process that entails performing multiple activities on assessment Targets (see Target). UltraViolet performs automated scanning to detect potential vulnerabilities within the application. Automated scanning is followed by manual penetration testing to locate coding weaknesses and application vulnerabilities. The vulnerabilities identified through the scanning and manual penetration test are risk-ranked and reported alongside the remediation guidance for each finding.\n\nUpon Customer\'s request within fourteen (14) days of delivery of the final report, UltraViolet will provide one 60-minute readout call corresponding to the final report.\n\nWhere included in the selected service option, upon Customer\'s request within 90 days of delivery of the final report, UltraViolet will perform one revalidation assessment of findings. Revalidation is limited to critical, high and medium findings on the original final report and can be prioritized. UltraViolet will provide an updated report commenting on the status of the finding for each revalidation assessment.' },
            'dss_managed_soc' => new List<String>{ 'Managed Security Operations Center (SOC)',
                'Managed Security Operations Center (SOC)\nMSOC\nManaged SOC; MSOC; Managed Detection and Response\nAn UltraViolet Cyber, Inc. (hereafter referred to as "UltraViolet") Managed Security Operations Center ("Managed SOC") service is a continuous monitoring, investigation, detection-engineering, threat-hunting, and response service delivered through either Customer\'s approved SIEM and security technology environment or an UltraViolet-provided and operated SIEM/SOAR platform, as identified in the Statement of Work. UltraViolet analysts use the agreed platforms, telemetry, detections, workflows, automation, and AI-assisted investigation capabilities to triage, enrich, correlate, investigate, escalate, and support or perform authorized response actions. The service may also include Purple Team validation of selected detections and response workflows when that value add is identified in the approved service design.\nInputs: Customer supplies approved telemetry sources, environment information, access, escalation contacts, response authorities, and service-design requirements.\n\nParticipants: UltraViolet analysts and detection engineers work through either Customer\'s approved SIEM and tools or an UltraViolet-provided SIEM/SOAR platform, according to the selected delivery model.\n\nWork flow: After onboarding and readiness validation, telemetry feeds ongoing monitoring, triage, investigation, and escalation. Authorized response and detection engineering feed operations; service reviews bring incident trends, coverage gaps, and improvement priorities back into the service.\n\nDecisions: The agreed service design sets supported telemetry, escalation paths, and response authority. Analysts review AI-assisted work; Customer-controlled actions require the agreed authorization.\n\nOutputs: Customer receives incident tickets, investigation context and recommendations, service visibility, detection-change records, and cadenced operations reviews within the approved service design.\n\nBoundaries: Coverage and response expectations follow the selected service level. Purple Team exercises are optional and follow approved Rules of Engagement; unsupported telemetry, autonomous AI response, and capabilities beyond the approved delivery model are excluded.\nUltraViolet and Customer select the delivery model, coverage hours, supported telemetry, integrations, runbooks, escalation paths, and response authority. For Operate Your Stack, UltraViolet validates and operates through the Customer\'s approved SIEM and security tools. For Full Stack, UltraViolet provisions the managed SIEM/SOAR environment and onboards the approved telemetry.\n\nUltraViolet analysts continuously monitor, triage, enrich, correlate, investigate, and threat-hunt across the supported environment, and coordinate or perform authorized response actions. AI-assisted runbooks may support enrichment, correlation, and investigation; analysts review the results and retain decision authority for response actions. Detection engineers tune and develop behavioral detections using threat intelligence, observed telemetry, and relevant offensive findings.\n\nWhen the Purple Team value add is selected, approved adversary behaviors are used to observe whether selected telemetry, detections, investigation steps, and response workflows perform as intended. Identified gaps are documented and prioritized for tuning or other corrective action, with revalidation performed where included. Regular governance reviews communicate service activity, incident trends, detection coverage, response performance, and any applicable Purple Team results and prioritized improvements.' },
            'oss_apppt_thickclient' => new List<String>{ 'Thick Client Penetration Testing',
                'Thick Client Penetration Testing\nTC\nThick Client Testing; TC\nAn UltraViolet Cyber, Inc. (hereafter referred to as "UltraViolet") Thick Client Penetration Test is a point-in-time adversarial assessment of Customer\'s in-scope client-installed application and the server-side APIs with which it communicates. UltraViolet evaluates relevant local storage, binaries, configuration, trust boundaries, communications, authentication, authorization, and exposed interfaces to identify and validate exploitable weaknesses.\nInputs: Customer supplies the approved client application, architecture and functionality information, roles, restrictions, and available supporting interfaces.\n\nParticipants: UltraViolet testers assess the scoped application with Customer technical coordination.\n\nWork flow: Testers examine local application behavior, component interactions, communications, and approved supporting functions for compromise paths. Findings are evaluated against controls and business context and translated into remediation guidance.\n\nDecisions: Customer confirms the application boundary and makes selected functions and components available.\n\nOutputs: Customer receives risk-ranked findings and remediation or mitigation recommendations for the assessed software.\n\nBoundaries: Coverage follows the approved components and features. Unrelated host or network testing, source-code review, and supporting services not made available are excluded unless separately scoped.\nThe UltraViolet Thick Client Penetration Test follows a structured process based on an overall assessment of the software, its interactions and interfaces from a functional perspective, and the overall goals of the evaluation or test. Testing evaluates how the software may be compromised and performing a risk analysis to determine the likelihood and impact of the documented vulnerabilities based on the existing controls and business objectives. The risk of each threat is then quantified, and remediation or mitigation strategies are recommended.\nTesting may include a combination of host evaluation, component interaction via various communications protocols, specific function testing reverse engineering, or other avenues dependent on the software characteristics.\n\nUpon Customer\'s request within fourteen (14) days of delivery of the final report, UltraViolet will provide one 60-minute readout call corresponding to the final report.' },
            'oss_infra_cloud_container_pt' => new List<String>{ 'Cloud and Container Penetration Testing',
                'Cloud and Container Penetration Testing\nAn UltraViolet Cyber, Inc. (hereafter referred to as "UltraViolet") Cloud and Container Penetration Testing service is an authorized adversarial assessment of in-scope cloud-hosted network assets and container environments. UltraViolet uses network penetration-testing methods and container-specific analysis to identify and validate exploitable weaknesses within the agreed target boundary.\nInputs: Customer supplies approved scope, available artifacts, context, and access.\n\nParticipants: UltraViolet practitioners work with the customer owners of the selected systems or workflows.\n\nWork flow: Confirm the approved cloud-hosted network assets, images, registries, workloads, clusters, access, and Rules of Engagement. Perform reconnaissance, service discovery, vulnerability triage, and authorized manual network testing. Review relevant image, registry, identity, orchestrator, isolation, and runtime controls to identify container attack paths. Validate approved exploitation, privilege escalation, lateral movement, and isolation weaknesses only within the authorized scope and safety limits. Prioritize supported findings and explain remediation and coverage limitations. Provider-managed infrastructure, destructive escape testing, and cloud identity or control-plane testing require explicit authorization and agreed scope.\n\nDecisions: The parties agree scope, authorization, priorities, validation criteria, and ownership before implementation or testing.\n\nOutputs: - Report of the agreed target boundary and tested perspective - Validated findings, supporting evidence, practical impact, and prioritized remediation - Coverage limitations and any validation activities expressly agreed in the Statement of Work\n\nBoundaries: Work and outputs are limited to the agreed Statement of Work; unresolved pricing, duration, and service levels require engagement-specific agreement.\nConfirm the approved cloud-hosted network assets, images, registries, workloads, clusters, access, and Rules of Engagement. Perform reconnaissance, service discovery, vulnerability triage, and authorized manual network testing. Review relevant image, registry, identity, orchestrator, isolation, and runtime controls to identify container attack paths. Validate approved exploitation, privilege escalation, lateral movement, and isolation weaknesses only within the authorized scope and safety limits. Prioritize supported findings and explain remediation and coverage limitations. Provider-managed infrastructure, destructive escape testing, and cloud identity or control-plane testing require explicit authorization and agreed scope.' },
            'sub_vst' => new List<String>{ 'Virtual Security Team (VST)',
                'Virtual Security Team (VST)\nVST\nVST; VST Subscription\nAn UltraViolet Cyber, Inc. (hereafter referred to as "UltraViolet") Virtual Security Team (VST) is a fixed-term subscription that provides a dedicated team for customized application-security and secure-development work. UltraViolet staffs agreed delivery roles and applies subscription capacity to standard, advanced, or custom services that may be performed sequentially or in parallel.\nInputs: Customer supplies program outcomes, a prioritized backlog, release forecasts, approved targets, access, and relevant engineering context.\n\nParticipants: An embedded UltraViolet team includes the assigned Technical Lead, Assessment Coordinator, and practitioners, working with Customer stakeholders.\n\nWork flow: Customer priorities feed a shared work backlog. The Assessment Coordinator sequences ready work; practitioners deliver eligible tasks; the Technical Lead provides oversight and quality review. Progress and dependencies feed recurring reprioritization.\n\nDecisions: Customer prioritizes the backlog. The selected service level defines the team roles, capacity, and eligible work; Customer and UltraViolet agree methods, tools, and governance.\n\nOutputs: Customer receives the outputs of authorized work and the agreed collaboration and progress reporting, followed by the scoped transition or closeout.\n\nBoundaries: Work can be sequential or parallel within the available capacity. Advanced or custom work must fit the selected service level; the subscription does not confer independent managed-service accountability or ownership of Customer management decisions.\nUltraViolet and Customer establish the program outcomes, eligible services, team roles, delivery capacity, backlog, governance cadence, and customer-specific methods or tooling defined in the SOW. UltraViolet onboards the assigned Technical Lead, Assessment Coordinator, and practitioners. Customer prioritizes the work backlog; the Assessment Coordinator sequences ready work; practitioners execute each authorized work item using the applicable service methodology or approved custom method; and the Technical Lead provides technical oversight, quality review, and strategic guidance. Recurring governance reviews address progress, capacity, dependencies, and changing priorities, and the team completes the agreed transition or closeout at the end of the term.' }
        };
    }

    private static Map<String, Id> insertRealOfferings() {
        List<RFx_Offering__c> rows = new List<RFx_Offering__c>();
        Map<String, List<String>> real = realOfferings();
        for (String key : real.keySet()) {
            rows.add(new RFx_Offering__c(Name = real.get(key)[0], Offering_Id__c = key, Active__c = true, Search_Text__c = real.get(key)[1]));
        }
        insert rows;
        Map<String, Id> idByKey = new Map<String, Id>();
        for (RFx_Offering__c o : rows) {
            idByKey.put(o.Offering_Id__c, o.Id);
        }
        return idByKey;
    }

    @IsTest
    static void realCatalogIgnoresGenericQuestions() {
        System.runAs(new User(Id = UserInfo.getUserId())) {
            insertRealOfferings();
            RfxCatalog.KeywordIndex index = new RfxCatalog.KeywordIndex(RfxCatalog.activeOfferings());
            for (String q : new List<String>{ 'Describe your parking policy.', 'Provide three client references.',
                    'Describe your insurance coverage and limits.', 'Does your firm have any pending litigation?' }) {
                Assert.areEqual(new List<Id>(), index.match(q), q);
            }
        }
    }

    @IsTest
    static void realCatalogMatchesServiceQuestions() {
        System.runAs(new User(Id = UserInfo.getUserId())) {
            Map<String, Id> idByKey = insertRealOfferings();
            RfxCatalog.KeywordIndex index = new RfxCatalog.KeywordIndex(RfxCatalog.activeOfferings());
            Assert.areEqual(new List<Id>{ idByKey.get('oss_apppt_webapi') },
                index.match('Describe your methodology for penetration testing of web applications and APIs.'));
            Assert.areEqual(new List<Id>{ idByKey.get('dss_managed_soc') },
                index.match('Describe your 24x7 managed security operations center and monitoring services.'));
            Assert.areEqual(new List<Id>{ idByKey.get('oss_apppt_thickclient') },
                index.match('How do you test thick client desktop applications?'));
        }
    }

    @IsTest
    static void oneSharedTokenIsNotEnough() {
        System.runAs(new User(Id = UserInfo.getUserId())) {
            insert offering('Cloud', true, 'cloud migration architecture review');
            Assert.isTrue(RfxCatalog.matchByKeywords('Cloud?').isEmpty(), 'a single shared token never matches');
            Assert.areEqual(new List<Id>{ idOf('Cloud') }, RfxCatalog.matchByKeywords('Cloud architecture?'));
        }
    }

    @IsTest
    static void tokensDropStopwordsAndPlurals() {
        Assert.areEqual(new Set<String>{ 'threat', 'insider', 'mdr', 'class' }, RfxCatalog.tokens('Your firm: insider threats, MDR, class, and services.'));
        Assert.isTrue(RfxCatalog.tokens('Describe your company and does it have this?').isEmpty());
    }

    @IsTest
    static void noOverlapReturnsEmpty() {
        System.runAs(new User(Id = UserInfo.getUserId())) {
            insert new List<RFx_Offering__c>{ offering('Pentest', true, 'penetration testing web application security assessment') };
            Assert.isTrue(RfxCatalog.matchByKeywords('Describe your parking policy').isEmpty());
            Assert.isTrue(RfxCatalog.matchByKeywords(null).isEmpty());
        }
    }

    @IsTest
    static void blockStartsWithSourceLine() {
        System.runAs(new User(Id = UserInfo.getUserId())) {
            insert offering('Pentest', true, 'x');
            RfxCatalog.Block b = RfxCatalog.catalogBlock(new List<Id>{ idOf('Pentest') }, 'Technical Approach');
            Assert.isTrue(b.text.startsWith('Source: UVC Catalog – Pentest\n'), b.text);
            Assert.isTrue(b.text.contains('Description of Pentest.'));
            Assert.isTrue(b.text.contains('Method of Pentest.'));
            Assert.areEqual(new List<String>{ 'UVC Catalog – Pentest' }, b.sources);
        }
    }

    @IsTest
    static void blockCappedAt4000() {
        System.runAs(new User(Id = UserInfo.getUserId())) {
            RFx_Offering__c big = offering('Big', true, 'x');
            big.Description__c = 'Plain words only. '.repeat(500);
            insert big;
            RfxCatalog.Block b = RfxCatalog.catalogBlock(new List<Id>{ big.Id }, 'Company Information');
            Assert.isTrue(b.text.length() <= RfxCatalog.MAX_CATALOG_CHARS, 'Length ' + b.text.length());
            Assert.areEqual(RfxCatalog.MAX_CATALOG_CHARS, b.text.length(), 'Long content is cut to the cap');
        }
    }

    @IsTest
    static void blockScrubsPriceText() {
        System.runAs(new User(Id = UserInfo.getUserId())) {
            RFx_Offering__c o = offering('Priced', true, 'x');
            o.Description__c = 'Great service. It costs $500 per month. Delivered fast.';
            insert o;
            insert new RFx_Catalog_Text__c(Key__c = 'marketing.mission', Text__c = 'Our mission. We charge $99 per hour.');
            RfxCatalog.Block b = RfxCatalog.catalogBlock(new List<Id>{ o.Id }, 'Company Information');
            Assert.isTrue(b.text.contains('Great service.'));
            Assert.isTrue(b.text.contains('Delivered fast.'));
            Assert.isTrue(b.text.contains('Our mission.'));
            Assert.isFalse(b.text.contains('$'), b.text);
            Assert.isFalse(RfxCatalogParser.wouldScrub(b.text));
        }
    }

    @IsTest
    static void companyTextForCompanyInformationWithoutOffering() {
        System.runAs(new User(Id = UserInfo.getUserId())) {
            insert new List<RFx_Catalog_Text__c>{
                new RFx_Catalog_Text__c(Key__c = 'a_other', Text__c = 'Other text.'),
                new RFx_Catalog_Text__c(Key__c = 'marketing.mission', Text__c = 'Mission text.'),
                new RFx_Catalog_Text__c(Key__c = 'marketing.company_description', Text__c = 'Company description text.')
            };
            RfxCatalog.Block b = RfxCatalog.catalogBlock(new List<Id>(), 'Company Information');
            Assert.areEqual(new List<String>{ 'UVC Catalog – Company text' }, b.sources);
            Assert.areEqual('Source: UVC Catalog – Company text\nCompany description text.\nMission text.\nOther text.', b.text);
        }
    }

    @IsTest
    static void noCompanyTextForOtherTopics() {
        System.runAs(new User(Id = UserInfo.getUserId())) {
            insert new RFx_Catalog_Text__c(Key__c = 'marketing.mission', Text__c = 'Mission text.');
            RfxCatalog.Block b = RfxCatalog.catalogBlock(new List<Id>(), 'Technical Approach');
            Assert.isNull(b.text);
            Assert.isTrue(b.sources.isEmpty());
        }
    }

    @IsTest
    static void retiredOfferingNeverReturned() {
        System.runAs(new User(Id = UserInfo.getUserId())) {
            insert offering('Old', false, 'x');
            RfxCatalog.Block b = RfxCatalog.catalogBlock(new List<Id>{ idOf('Old') }, null);
            Assert.isNull(b.text);
            Assert.isTrue(b.sources.isEmpty());
        }
    }

    @IsTest
    static void priceInOfferingNameIsSkipped() {
        System.runAs(new User(Id = UserInfo.getUserId())) {
            insert new List<RFx_Offering__c>{ offering('Gold $500 plan', true, 'x'), offering('Pentest', true, 'x') };
            RfxCatalog.Block b = RfxCatalog.catalogBlock(new List<Id>{ idOf('Gold $500 plan'), idOf('Pentest') }, null);
            Assert.areEqual(new List<String>{ 'UVC Catalog \u2013 Pentest' }, b.sources);
            Assert.isFalse(b.text.contains('Gold'), b.text);
            Assert.isFalse(RfxCatalogParser.wouldScrub(b.text), b.text);

            RfxCatalog.Block only = RfxCatalog.catalogBlock(new List<Id>{ idOf('Gold $500 plan') }, null);
            Assert.isNull(only.text);
            Assert.isTrue(only.sources.isEmpty());
        }
    }

    @IsTest
    static void runsInUserMode() {
        Profile p = [SELECT Id FROM Profile WHERE Name = 'Standard User' LIMIT 1];
        User u = new User(Alias = 'nocat', Email = 'nocat@example.test', EmailEncodingKey = 'UTF-8', LastName = 'NoCat',
            LanguageLocaleKey = 'en_US', LocaleSidKey = 'en_US', ProfileId = p.Id, TimeZoneSidKey = 'America/New_York',
            UserName = 'nocat' + System.currentTimeMillis() + '@example.test');
        insert u;
        System.runAs(new User(Id = UserInfo.getUserId())) {
            insert offering('Pentest', true, 'x');
        }
        System.runAs(u) {
            try {
                List<RFx_Offering__c> rows = RfxCatalog.activeOfferings();
                Assert.isTrue(rows.isEmpty(), 'A user without access must not see data');
            } catch (System.QueryException e) {
                Assert.isTrue(true);
            }
        }
    }
}