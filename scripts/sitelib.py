#!/usr/bin/env python3
"""Read sites.yaml and answer questions about the fleet.

Every shell script in this repo goes through here instead of parsing YAML with
sed, so there is exactly one place that knows the file's shape.

Usage:
  sitelib.py list                    enabled site names, one per line
  sitelib.py all                     every site name, enabled or not
  sitelib.py get NAME FIELD          one field of one site (name, domain, stack,
                                     db_engine, enabled, notes)
  sitelib.py defaults FIELD          one value from the defaults block
  sitelib.py rows                    name<TAB>domain<TAB>stack<TAB>db_engine
  sitelib.py check                   validate the registry, exit non-zero if broken
"""

import os
import sys

try:
    import yaml
except ImportError:  # pragma: no cover - the message is the point
    sys.exit("sitelib: PyYAML is missing. On Debian/Ubuntu: apt install python3-yaml")


def registry_path():
    here = os.path.dirname(os.path.abspath(__file__))
    return os.path.join(os.path.dirname(here), "sites.yaml")


def load():
    path = registry_path()
    try:
        with open(path, "r", encoding="utf-8") as handle:
            data = yaml.safe_load(handle) or {}
    except FileNotFoundError:
        sys.exit("sitelib: %s not found" % path)
    except yaml.YAMLError as exc:
        sys.exit("sitelib: %s is not valid YAML: %s" % (path, exc))
    sites = data.get("sites") or []
    if not isinstance(sites, list):
        sys.exit("sitelib: 'sites' must be a list")
    return data, sites


def find(sites, name):
    for site in sites:
        if str(site.get("name", "")) == name:
            return site
    sys.exit("sitelib: no site named %r in sites.yaml" % name)


def as_bool(value):
    return str(value).strip().lower() in ("1", "true", "yes", "on")


def main(argv):
    if len(argv) < 2:
        sys.exit(__doc__)
    command = argv[1]
    data, sites = load()

    if command == "list":
        for site in sites:
            if as_bool(site.get("enabled", True)):
                print(site["name"])
    elif command == "all":
        for site in sites:
            print(site["name"])
    elif command == "get":
        if len(argv) != 4:
            sys.exit("usage: sitelib.py get NAME FIELD")
        site = find(sites, argv[2])
        if argv[3] not in site:
            sys.exit("sitelib: site %r has no field %r" % (argv[2], argv[3]))
        print(site[argv[3]])
    elif command == "defaults":
        if len(argv) != 3:
            sys.exit("usage: sitelib.py defaults FIELD")
        defaults = data.get("defaults") or {}
        print(defaults.get(argv[2], ""))
    elif command == "rows":
        for site in sites:
            if as_bool(site.get("enabled", True)):
                print("\t".join(str(site.get(f, "")) for f in
                                ("name", "domain", "stack", "db_engine")))
    elif command == "check":
        problems = []
        seen_names, seen_domains = set(), set()
        for site in sites:
            name = str(site.get("name", ""))
            domain = str(site.get("domain", ""))
            stack = str(site.get("stack", ""))
            engine = str(site.get("db_engine", ""))
            if not name or not domain or not stack or not engine:
                problems.append("site %r is missing name, domain, stack or db_engine" % name)
            if name in seen_names:
                problems.append("duplicate site name %r" % name)
            if domain in seen_domains:
                problems.append("duplicate domain %r" % domain)
            seen_names.add(name)
            seen_domains.add(domain)
            if engine not in ("mariadb", "postgres"):
                problems.append("site %r: db_engine must be mariadb or postgres" % name)
            if stack not in ("wordpress", "node-postgres"):
                problems.append("site %r: stack must be wordpress or node-postgres" % name)
        if problems:
            for problem in problems:
                print("sitelib: " + problem, file=sys.stderr)
            return 1
        print("%d sites, registry ok" % len(sites))
    else:
        sys.exit("sitelib: unknown command %r" % command)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
