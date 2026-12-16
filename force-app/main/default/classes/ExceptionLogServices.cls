/**
=========== CHANGE LOG ====================
LastModifiedBy      | LastModifiedDate      | Change description
--------------------------------------------------------------------

Pallavi Geddam		| 2023-03-15			| POD1-478 - Quote Line Item Save - Apex CPU Time Out Error
***************************************/

global class ExceptionLogServices {
	@future
	public static void createExceptionLog(String className, String method, Integer lineNumber, String expType, String traceMessage, String notes){
		ExceptionLog__c exceptionLog = new ExceptionLog__c();
        exceptionLog.ApexClass__c = className;
        exceptionLog.Method__c = method;
        exceptionLog.LineNumber__c = lineNumber;
        exceptionLog.Type__c = expType;
        exceptionLog.StackTraceMessage__c = traceMessage;
        exceptionLog.Note__c = notes;
        Database.insert(exceptionLog,false);
	}
	
	public static void createExceptionLogPresent(String className, String method, Integer lineNumber, String expType, String traceMessage, String notes){
		ExceptionLog__c exceptionLog = new ExceptionLog__c();
        exceptionLog.ApexClass__c = className;
        exceptionLog.Method__c = method;
        exceptionLog.LineNumber__c = lineNumber;
        exceptionLog.Type__c = expType;
        exceptionLog.StackTraceMessage__c = traceMessage;
        exceptionLog.Note__c = notes;
        Database.insert(exceptionLog,false);
	}
    //POD1-478
    public static ExceptionLog__c bulkifyExceptionLog(String className, String method, Integer lineNumber, String expType, String traceMessage, String notes){
		ExceptionLog__c exceptionLog = new ExceptionLog__c();
        exceptionLog.ApexClass__c = className;
        exceptionLog.Method__c = method;
        exceptionLog.LineNumber__c = lineNumber;
        exceptionLog.Type__c = expType;
        exceptionLog.StackTraceMessage__c = traceMessage;
        exceptionLog.Note__c = notes;
        return exceptionLog;
	}
}