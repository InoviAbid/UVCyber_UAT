@isTest(SeeAllData=true)
private class Test_KC_KimbleStaffedAssignments{
    @isTest static void test_countStaffedAssignment() {
        List<KC_KimbleStaffedAssignments.KC_CountStaffedAssignmentRequest> requests = new List<KC_KimbleStaffedAssignments.KC_CountStaffedAssignmentRequest>();

        KC_KimbleStaffedAssignments.KC_CountStaffedAssignmentRequest request1 = new KC_KimbleStaffedAssignments.KC_CountStaffedAssignmentRequest();
        request1.deliveryElementId = null;
        request1.includeCancelled = false;
        requests.add(request1);

        KC_KimbleStaffedAssignments.KC_CountStaffedAssignmentRequest request2 = new KC_KimbleStaffedAssignments.KC_CountStaffedAssignmentRequest();
        request2.deliveryElementId = null;
        request2.includeCancelled = true;
        requests.add(request2);
      
        Test.startTest();
        List<Integer> results = KC_KimbleStaffedAssignments.countStaffedAssignment(requests);
        Test.stopTest();
    }
}