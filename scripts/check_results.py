#!/usr/bin/env python3
"""
check_results.py: scores --solve-image reports for the practice page's 15
questions against the right answers.

Usage: python3 scripts/check_results.py /folder/with/q1.json ... q15.json
"""
import json
import re
import sys
from pathlib import Path

# The right answers, as numbers or plain text, one list per answer box.
EXPECTED = {
    1: [["5"]], 2: [["5"]], 3: [["13/8", "1 5/8"]], 4: [["4x^2"]], 5: [["6sqrt(2)"]],
    6: [["7,-2", "-2,7"]], 7: [["3"], ["2"]], 8: "B", 9: [["2"], ["-1"]], 10: [["7.0", "7"]],
    11: [["18"]], 12: [["x<-5"]], 13: [["(2x+1)(x+3)", "(x+3)(2x+1)"]], 14: [["x^(2n+1)"]],
    15: [["2 1/6"]],
}


def plain(latex):
    """A rough plain form of a LaTeX answer, good enough to compare."""
    s = latex.replace("\\left", "").replace("\\right", "").replace(" ", "")
    s = re.sub(r"(\d)\\frac\{(\d+)\}\{(\d+)\}", r"\1 \2/\3", s)        # mixed number
    s = re.sub(r"\\frac\{([^{}]+)\}\{([^{}]+)\}", r"\1/\2", s)
    s = re.sub(r"\\sqrt\{([^{}]+)\}", r"sqrt(\1)", s)
    s = re.sub(r"\^\{\(?([^{}]+?)\)?\}", lambda m: "^" + (m.group(1) if len(m.group(1)) == 1 else "(" + m.group(1) + ")"), s)
    return s.replace("\\le", "<=").replace("\\ge", ">=").replace("{", "").replace("}", "")


def main(folder):
    right = 0
    for n in range(1, 16):
        path = Path(folder) / f"q{n}.json"
        if not path.exists():
            print(f"q{n:<2}  missing")
            continue
        report = json.loads(path.read_text())
        if "error" in report:
            print(f"q{n:<2}  ERROR {report['error']}")
            continue
        solution = report["solution"]
        analysis = solution["analysis"]
        expected = EXPECTED[n]
        if isinstance(expected, str):
            got = [c["label"] for c in analysis["choices"] if c["correct"]]
            ok = got == [expected]
        else:
            got = [plain(b["answerLatex"]) for b in analysis["boxes"]]
            ok = len(got) == len(expected) and all(g in e for g, e in zip(got, expected))
        right += ok
        verification = solution["verification"]
        checks = "".join({"passed": "✓", "failed": "✗", "couldNotEvaluate": "–"}[c["outcome"]] for c in verification["checks"])
        print(f"q{n:<2} {'RIGHT' if ok else 'WRONG'}  {str(got):<28} conf={solution['confidence']:<6} "
              f"checks={checks:<4} second={verification['agreement']:<9} "
              f"{'reconciled ' if verification['reconciled'] else ''}{round(solution['seconds'])}s  {analysis['topic']}")
        if solution["confidence"] != "high":
            print(f"      why: {solution['reasons']}")
    print(f"\n{right} of 15 right")


if __name__ == "__main__":
    main(sys.argv[1])
