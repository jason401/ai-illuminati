import argparse
import sys


def sort_lines(lines, unique=False):
    if unique:
        lines = set(lines)
    return sorted(lines)


def main(argv=None, stdin=sys.stdin, stdout=sys.stdout):
    parser = argparse.ArgumentParser(description="Sort lines from stdin.")
    parser.add_argument("--unique", action="store_true", help="drop repeated lines")
    args = parser.parse_args(argv)
    lines = [line.rstrip("\n") for line in stdin]
    for line in sort_lines(lines, unique=args.unique):
        stdout.write(line + "\n")


if __name__ == "__main__":
    main()
