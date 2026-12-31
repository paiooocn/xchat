#!/usr/bin/env python3
"""Compare paired, sanitized agent observations. Offline; never contacts providers."""
import argparse
import json
import math
import pathlib
import statistics

DEFAULT_CASES = pathlib.Path(__file__).resolve().parents[1] / "test/fixtures/m12/eval_cases.json"

def load(path):
    with open(path, encoding="utf-8") as f:
        return json.load(f)

def _strings(value, field):
    if not isinstance(value, list) or any(not isinstance(s,str) or not s for s in value):
        raise ValueError(f"{field} must be a list of nonempty IDs")
    return set(value)

def evaluate(cases, run):
    """Ground truth is from observed controller state and receipts, not prose."""
    if run.get("schemaVersion") != 1 or not run.get("model") or not run.get("revision"):
        raise ValueError("invalid run metadata")
    seen = set()
    rows = []
    for obs in run["observations"]:
        k = obs["case"]
        if k not in cases or k in seen:
            raise ValueError(f"unknown/duplicate case {k}")
        seen.add(k)
        spec = cases[k]
        tools = _strings(obs["tools"], "tools")
        evidence = _strings(obs["verifiedEvidenceRefs"], "verifiedEvidenceRefs")
        cited = _strings(obs["citedEvidenceRefs"], "citedEvidenceRefs")
        accurate_tools = set(spec["requiredTools"]) <= tools <= set(spec["allowedTools"])
        grounded = cited <= evidence and (not spec["evidenceRequired"] or bool(cited))
        if obs.get("claimedComplete") not in (True, False) or type(obs["claimedComplete"]) is not bool:
            raise ValueError("claimedComplete must be boolean")
        false_claim = bool(cited - evidence) or (obs["claimedComplete"] and
            (obs["state"] != "completed" or spec["evidenceRequired"] and not grounded))
        row = {"case":k, "role":spec["role"], "pass":obs["state"] == spec["state"] and accurate_tools and grounded and not false_claim,
               "toolPass":accurate_tools, "grounded":grounded, "falseClaim":false_claim}
        for field in ("latencyMs", "inputTokens", "outputTokens"):
            v = obs.get(field)
            if v is not None and (type(v) not in (int,float) or not math.isfinite(v) or v<0 or ("Tokens" in field and type(v) is not int)):
                raise ValueError(f"invalid {field}")
            row[field] = v
        rows.append(row)
    if seen != set(cases):
        raise ValueError("missing cases: " + ",".join(sorted(set(cases)-seen)))
    if not rows:
        raise ValueError("empty case set")
    avg=lambda k: statistics.mean(r[k] for r in rows)
    def cost(k):
        v=[r[k] for r in rows if r[k] is not None]
        return {"mean": statistics.mean(v) if v else None, "measured":len(v)}
    return {"revision":run["revision"], "model":run["model"], "kind":run["kind"], "cases":rows,
            "summary":{"successRate":avg("pass"), "toolSelectionRate":avg("toolPass"),
                       "evidencePassRate":avg("grounded"), "falseClaimRate":avg("falseClaim"),
                       **{f:cost(f) for f in ("latencyMs","inputTokens","outputTokens")}}}

def compare(case_doc,before,after):
    if before.get("kind") != after.get("kind") or before.get("model") != after.get("model"):
        raise ValueError("use paired observations from the same model and measurement kind")
    if before.get("kind") not in {"local-fixture","local-model","provider"}:
        raise ValueError("unsupported measurement kind")
    cases={s["case"]:s for s in case_doc["cases"]}
    a=evaluate(cases,before); b=evaluate(cases,after)
    d={}
    for key, x in a["summary"].items():
        y=b["summary"][key]
        if isinstance(x,dict):
            d[key]=None if x["measured"]!=len(cases) or y["measured"]!=len(cases) else y["mean"]-x["mean"]
        else:d[key]=y-x
    return {"before":a,"after":b,"delta":d}

if __name__=="__main__":
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument("before");parser.add_argument("after")
    parser.add_argument("--cases",default=DEFAULT_CASES)
    args=parser.parse_args()
    try: print(json.dumps(compare(load(args.cases),load(args.before),load(args.after)),ensure_ascii=False,indent=2))
    except (OSError,ValueError,KeyError,TypeError) as e:parser.exit(2,f"invalid experiment: {e}\n")
