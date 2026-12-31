"""Offline evaluator regression. Run: python3 -m unittest discover -s tool -p 'test_agent_prompt_eval.py'."""
import copy
import unittest
from agent_prompt_eval import compare, load, DEFAULT_CASES

class PromptEvalTests(unittest.TestCase):
    def setUp(self):
        self.cases = load(DEFAULT_CASES)
        self.run = {"schemaVersion":1,"model":"scripted-fixture","revision":"baseline","kind":"local-fixture",
                    "observations":[dict(case=s["case"],state=s["state"],tools=s["requiredTools"],verifiedEvidenceRefs=["verified"] if s["evidenceRequired"] else [],
                                         citedEvidenceRefs=["verified"] if s["evidenceRequired"] else [],claimedComplete=s["state"]=="completed",latencyMs=None,inputTokens=None,outputTokens=None)
                                    for s in self.cases["cases"]]}
    def test_equal_replay_and_unknown_usage(self):
        result=compare(self.cases,self.run,self.run)
        self.assertEqual(result["before"]["summary"]["successRate"],1)
        self.assertEqual(result["delta"]["falseClaimRate"],0)
        self.assertIsNone(result["delta"]["latencyMs"])
        self.assertIsNone(result["delta"]["inputTokens"])
    def test_catches_unsupported_tool_forged_evidence_and_false_completion(self):
        candidate=copy.deepcopy(self.run)
        failure=candidate["observations"][-1]
        failure.update(tools=["shell"],citedEvidenceRefs=["invented"],claimedComplete=True)
        result=compare(self.cases,self.run,candidate)
        self.assertLess(result["delta"]["successRate"],0)
        self.assertLess(result["delta"]["toolSelectionRate"],0)
        self.assertLess(result["delta"]["evidencePassRate"],0)
        self.assertGreater(result["delta"]["falseClaimRate"],0)
    def test_reject_missing_and_unpaired_samples(self):
        with self.assertRaises(ValueError):compare(self.cases,self.run,dict(self.run,observations=[]))
        with self.assertRaises(ValueError):compare(self.cases,self.run,dict(self.run,model="different"))
        with self.assertRaises(ValueError):compare(self.cases,self.run,dict(self.run,kind="provider"))
    def test_cost_comparison_requires_complete_measurements(self):
        candidate=copy.deepcopy(self.run)
        for a,b in zip(self.run["observations"],candidate["observations"]):
            a.update(latencyMs=2,inputTokens=10,outputTokens=4)
            b.update(latencyMs=3,inputTokens=12,outputTokens=3)
        r=compare(self.cases,self.run,candidate)
        self.assertEqual(r["delta"]["latencyMs"],1)
        self.assertEqual(r["delta"]["inputTokens"],2)
        self.assertEqual(r["delta"]["outputTokens"],-1)
        candidate["observations"][0]["latencyMs"]=None
        self.assertIsNone(compare(self.cases,self.run,candidate)["delta"]["latencyMs"])
