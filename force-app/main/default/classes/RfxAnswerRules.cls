/**
 * Answer Rules checks in Apex, matching the validation rules and the approval entry criteria:
 *  - length: Max Length in Characters (LEN) or Words (split on whitespace);
 *  - Fixed choice: the response must be one of Allowed Values;
 *  - choice cell: Choice must be one of Allowed Values.
 * Values are matched case-insensitively and returned in the spelling of Allowed Values, so a model
 * answer of "pc" becomes "PC".
 */
public with sharing class RfxAnswerRules {
    public static List<String> allowed(RFx_Question__c q) {
        List<String> out = new List<String>();
        if (String.isNotBlank(q.Allowed_Values__c)) {
            for (String v : q.Allowed_Values__c.split(';')) {
                if (String.isNotBlank(v)) {
                    out.add(v.trim());
                }
            }
        }
        return out;
    }

    /** The allowed value matching v (ignoring case and spaces), or null. */
    public static String canonical(RFx_Question__c q, String v) {
        if (String.isBlank(v)) {
            return null;
        }
        String wanted = v.trim().toLowerCase();
        for (String a : allowed(q)) {
            if (a.toLowerCase() == wanted) {
                return a;
            }
        }
        return null;
    }

    public static Integer wordCount(String text) {
        return String.isBlank(text) ? 0 : text.trim().split('\\s+').size();
    }

    public static Integer lengthOf(RFx_Question__c q, String text) {
        if (text == null) {
            return 0;
        }
        return q.Length_Unit__c == 'Words' ? wordCount(text) : text.length();
    }

    /** True when the item has a separate choice cell in its Answer Location. */
    public static Boolean hasChoiceCell(RFx_Question__c q) {
        if (String.isBlank(q.Answer_Location__c)) {
            return false;
        }
        Object loc = JSON.deserializeUntyped(q.Answer_Location__c);
        return loc instanceof Map<String, Object> && ((Map<String, Object>) loc).get('choice') != null;
    }

    /** Problems with a response and choice for this item, as short sentences. Empty when it passes. */
    public static List<String> problems(RFx_Question__c q, String response, String choice) {
        List<String> out = new List<String>();
        if (String.isBlank(response)) {
            out.add('The response is empty.');
        }
        if (q.Max_Length__c != null && response != null) {
            Integer len = lengthOf(q, response);
            if (len > q.Max_Length__c) {
                String unit = q.Length_Unit__c == 'Words' ? 'words' : 'characters';
                out.add('The response has ' + len + ' ' + unit + '; the limit is ' + q.Max_Length__c.intValue() + ' ' + unit + '.');
            }
        }
        if (q.Answer_Type__c == 'Fixed choice' && !allowed(q).isEmpty() && canonical(q, response) == null) {
            out.add('The response must be exactly one of: ' + String.join(allowed(q), ', ') + '.');
        }
        if (hasChoiceCell(q) && !allowed(q).isEmpty() && canonical(q, choice) == null) {
            out.add('The choice must be one of: ' + String.join(allowed(q), ', ') + '.');
        }
        return out;
    }
}