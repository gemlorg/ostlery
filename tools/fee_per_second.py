#!/usr/bin/env python3
"""Convert a yearly stability fee to the per-second value used in the market configs, and back.

    tools/fee_per_second.py 2.5                     # percent a year
    tools/fee_per_second.py --raw 627937192491029810
"""

import argparse
from decimal import Decimal, getcontext

getcontext().prec = 60

RAY = Decimal(10) ** 27
YEAR = 365 * 24 * 60 * 60


def to_per_second(percent: Decimal) -> int:
    return int(((1 + percent / 100).ln() / YEAR).exp() * RAY - RAY)


def to_percent(raw: int) -> Decimal:
    return ((1 + raw / RAY) ** YEAR - 1) * 100


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("percent", nargs="?", type=Decimal, help="fee in percent a year")
    parser.add_argument("--raw", type=int, help="per-second fee to convert back to percent a year")
    args = parser.parse_args()
    if (args.percent is None) == (args.raw is None):
        parser.error("pass either a percentage or --raw")
    if args.raw is not None:
        print(f"{to_percent(args.raw):.6f}")
    else:
        print(to_per_second(args.percent))


if __name__ == "__main__":
    main()
