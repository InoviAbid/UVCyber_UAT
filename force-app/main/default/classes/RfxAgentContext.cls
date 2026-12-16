/**
 * Lookup action for the RFP agent: finds the RFx Opportunity the user means (by name or Id) and,
 * optionally, one RFx Question by its item number, and summarises where the bid stands.
 * Read-only, runs in user mode, so the agent only sees what the user can see.
 */
public with sharing class RfxAgentContext {
    public class Request {
        @InvocableVariable(required=true label='Opportunity' description='The Opportunity name, part of it, or its Id')
        public String opportunity;

        @InvocableVariable(label='Item Number' description='Optional item number on the questionnaire, for example 2.1')
        public String itemRef;
    }

    public class Result {
        @InvocableVariable(label='Found' description='True when exactly one RFx Opportunity matched')
        public Boolean found = false;

        @InvocableVariable(label='Opportunity Id')
        public String opportunityId = '';

        @InvocableVariable(label='Opportunity Name')
        public String opportunityName = '';

        @InvocableVariable(label='RFx Question Id' description='Set when Item Number matched one item')
        public String questionId = '';

        @InvocableVariable(label='Summary' description='Where the bid stands, or why nothing matched')
        public String summary = '';
    }

    @InvocableMethod(label='Get RFx Status' description='Find the RFx Opportunity by name or Id (and optionally one item by number) and summarise its RFx Status, item counts, output file and last error.' category='RFx')
    public static List<Result> lookup(List<Request> requests) {
        List<Result> out = new List<Result>();
        for (Request r : requests) {
            out.add(lookupOne(r));
        }
        return out;
    }

    private static Result lookupOne(Request r) {
        Result res = new Result();
        String term = r.opportunity == null ? '' : r.opportunity.trim();
        if (String.isBlank(term)) {
            res.summary = 'Say which Opportunity (its name).';
            return res;
        }
        List<Opportunity> opps = findOpportunities(term);
        if (opps.isEmpty()) {
            res.summary = 'No RFx Opportunity matches "' + term + '" (it needs an RFx File URL, and you need access to it).';
            return res;
        }
        if (opps.size() > 1) {
            List<String> names = new List<String>();
            for (Opportunity o : opps) {
                names.add(o.Name);
            }
            res.summary = opps.size() + ' RFx Opportunities match "' + term + '": ' + String.join(names, '; ') + '. Ask which one.';
            return res;
        }
        Opportunity o = opps[0];
        res.found = true;
        res.opportunityId = o.Id;
        res.opportunityName = o.Name;

        Map<String, Integer> counts = new Map<String, Integer>();
        for (AggregateResult ar : [SELECT Status__c s, COUNT(Id) n FROM RFx_Question__c
                                   WHERE Opportunity__c = :o.Id WITH USER_MODE GROUP BY Status__c]) {
            counts.put((String) ar.get('s'), (Integer) ar.get('n'));
        }
        List<String> parts = new List<String>();
        for (String s : new List<String>{ 'New', 'Drafted', 'Submitted', 'Rejected', 'Approved', 'Skipped' }) {
            if (counts.containsKey(s)) {
                parts.add(counts.get(s) + ' ' + s);
            }
        }
        String summary = o.Name + ': RFx Status is ' + (o.RFx_Status__c == null ? 'Not started' : o.RFx_Status__c) + '. '
            + (parts.isEmpty() ? 'No RFx Questions yet.' : 'RFx Questions: ' + String.join(parts, ', ') + '.');
        if (String.isNotBlank(o.RFx_Output_URL__c)) {
            summary += ' Response file: ' + o.RFx_Output_URL__c;
        }
        if (String.isNotBlank(o.RFx_Last_Error__c)) {
            summary += ' Last message: ' + o.RFx_Last_Error__c.abbreviate(500);
        }

        String itemRef = r.itemRef == null ? '' : r.itemRef.trim();
        if (String.isNotBlank(itemRef)) {
            List<RFx_Question__c> qs = [SELECT Id, Item_Ref__c, Status__c, Answer_Type__c FROM RFx_Question__c
                                        WHERE Opportunity__c = :o.Id AND Item_Ref__c = :itemRef WITH USER_MODE LIMIT 2];
            if (qs.size() == 1) {
                res.questionId = qs[0].Id;
                summary += ' Item ' + itemRef + ' is ' + qs[0].Status__c + ' (' + qs[0].Answer_Type__c + ').';
            } else {
                summary += ' Item ' + itemRef + (qs.isEmpty() ? ' was not found on this Opportunity.' : ' matches more than one item.');
            }
        }
        res.summary = summary;
        return res;
    }

    private static List<Opportunity> findOpportunities(String term) {
        Id asId;
        try {
            asId = Id.valueOf(term);
        } catch (Exception notAnId) {
            asId = null;
        }
        if (asId != null && asId.getSobjectType() == Opportunity.SObjectType) {
            List<Opportunity> byId = [SELECT Id, Name, RFx_Status__c, RFx_Output_URL__c, RFx_Last_Error__c
                                      FROM Opportunity WHERE Id = :asId AND RFx_File_URL__c != null WITH USER_MODE LIMIT 1];
            if (!byId.isEmpty()) {
                return byId;
            }
        }
        String pattern = '%' + String.escapeSingleQuotes(term).replace('%', '\\%').replace('_', '\\_') + '%';
        List<Opportunity> exact = [SELECT Id, Name, RFx_Status__c, RFx_Output_URL__c, RFx_Last_Error__c
                                   FROM Opportunity WHERE Name = :term AND RFx_File_URL__c != null WITH USER_MODE LIMIT 2];
        if (exact.size() == 1) {
            return exact;
        }
        return [SELECT Id, Name, RFx_Status__c, RFx_Output_URL__c, RFx_Last_Error__c
                FROM Opportunity WHERE Name LIKE :pattern AND RFx_File_URL__c != null WITH USER_MODE ORDER BY LastModifiedDate DESC LIMIT 6];
    }
}