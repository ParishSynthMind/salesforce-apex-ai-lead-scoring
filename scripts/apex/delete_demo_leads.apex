// Removes every demo lead created by insert_demo_leads.apex.
delete [SELECT Id FROM Lead WHERE LastName LIKE '%(Demo)'];
