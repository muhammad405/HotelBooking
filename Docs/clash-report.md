# A clash, reported

| Edit | Based on | Stored then | Answer |
|---|---|---|---|
| Maya's phone: late checkout | {} | {} | 200, version {"A":1} |
| Maya's phone: early check-in | {} | {"A":1} | 409 VersionStale: older |
| The tablet: extra bed | {"B":1} | {"A":1} | 409 EditClash: kept both |

R101 still says "late checkout"; the clashes table holds both requests for the front desk.

With a timestamp instead, the tablet's clock - 200 ms fast - would have won, and the late checkout would
have disappeared without an error or a log line.
