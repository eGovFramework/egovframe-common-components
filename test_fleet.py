from datetime import datetime,timezone,timedelta
import json
import unittest
from prototypes import fleet


class OfflineFleet(unittest.TestCase):
    def setUp(self):
        self.now = datetime.now(timezone.utc)
        self.brain = dict(role="brain",overall="OK",counts={"OK":11,"INFO":1},ts=self.now.isoformat(),
                          results=[{"details":"sensitive"}])
        self.home = dict(self.brain,role="home",overall="UNKNOWN",counts={"OK":5,"UNKNOWN":1})
        self.models = {"data":[{"id":"local/selected","owned_by":"sensitive"}]}

    def check(self,model="local/selected"):
        return fleet.evaluate(self.home,self.brain,self.models,model,self.now)

    def test_redaction(self):
        state = self.check()
        self.assertEqual(state["devices"][0]["status"],"UNKNOWN")
        self.assertTrue(state["eligibleForLiveCheck"])
        self.assertNotIn("sensitive",json.dumps(state))
        self.assertNotIn("local/selected",json.dumps(state))

    def test_missing_model(self):
        state = self.check("other")
        self.assertFalse(state["eligibleForLiveCheck"] or state["externalFallback"])

    def test_expiry_and_clock(self):
        for minutes in (-16,2):
            self.brain["ts"] = (self.now+timedelta(minutes=minutes)).isoformat()
            self.assertFalse(self.check()["eligibleForLiveCheck"])

    def test_stop_on_bad_state(self):
        for update in [dict(role="home"),dict(counts={"FAIL":1}),dict(overall="WARN",counts={"WARN":1}),dict(counts={"OK":True})]:
            with self.subTest(update=update):
                self.assertNotEqual(fleet.summary("brain",{**self.brain,**update},self.now)["status"],"OK")
