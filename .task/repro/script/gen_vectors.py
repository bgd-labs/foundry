import random, sys
n = int(sys.argv[1]); out = sys.argv[2]
rng = random.Random(7)
rows = []
for i in range(n):
    x = rng.randrange(1, 10**24); y = rng.randrange(1, 10**18); d = rng.randrange(1, 10**18)
    rows.append((x, y, d, x * y // d))
body = "\n".join(f"        v[{i}] = Vector({x}, {y}, {d}, {z});" for i, (x, y, d, z) in enumerate(rows))
open(out, "w").write(f"""// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {{FixedPointMath}} from "../src/FixedPointMath.sol";

/// Known-answer vectors for `mulDivDown`, computed off-chain with exact integer arithmetic.
contract FixedPointMathTest {{
    struct Vector {{
        uint256 x;
        uint256 y;
        uint256 denominator;
        uint256 expected;
    }}

    function test_mulDivDown_knownAnswers() external pure {{
        Vector[{n}] memory v = _vectors();
        for (uint256 i; i < v.length; ++i) {{
            require(FixedPointMath.mulDivDown(v[i].x, v[i].y, v[i].denominator) == v[i].expected, "vector");
        }}
    }}

    function _vectors() private pure returns (Vector[{n}] memory v) {{
{body}
    }}
}}
""")
