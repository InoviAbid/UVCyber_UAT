@isTest
private class ExceptionLogServicesTest 
{
	 static testMethod void createExceptionLogTest()
	 {
	 	Test.startTest();
        	ExceptionLogServices.createExceptionLog('My Class', 'testMethod', 205, 'Unknown Exception', 'Long trace Message', 'Error occured and exception thrown');
        	ExceptionLogServices.createExceptionLogPresent('My Class2', 'testMethod2', 206, 'Unknown Exception2', 'Long trace Message2', 'Error occured and exception thrown2');
         	ExceptionLogServices.bulkifyExceptionLog('My Class3', 'testMethod3', 207, 'Unknown Exception3', 'Long trace Message3', 'Error occured and exception thrown3');
        Test.stopTest();
	 }
}