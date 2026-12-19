#!/usr/bin/env python3
"""App Intents metadata helpers for the pokimuse build.

list   Write the .swiftconstvalues file list for x86sim's appintentsmetadataprocessor,
       with duplicate typeNames reduced to the best definition.
prune  Remove duplicate typeNames from the per-file .swiftconstvalues in place, before
       xcodebuild runs its own App Intents metadata step.
verify Check that a built bundle carries Metadata.appintents (extract.actionsdata and
       version.json) and that the app's App Shortcuts are present.

swiftc can emit one type into several files' const-values: an extension file that
references a type declared elsewhere (Entry/TalkHereIntent.swift references the
TalkHereIntent declared in Shared/PokiEntry.swift) emits a partial entry, and the same
typeName then appears twice. x86sim 0.15.0's processor refuses duplicates ("appears in
more than one const values file"). The entry from the file whose name matches the type's
declaration file wins; ties go to the entry with more properties, then the newer file.
"""
import glob
import json
import os
import shutil
import sys


def load_files(objects_dir):
    files = []
    for path in sorted(glob.glob(os.path.join(objects_dir, "*.swiftconstvalues"))):
        try:
            with open(path, encoding="utf-8") as handle:
                entries = json.load(handle)
        except (OSError, ValueError) as error:
            raise SystemExit("invalid const-values file %s: %s" % (path, error))
        if not isinstance(entries, list):
            raise SystemExit("invalid const-values file %s: not an array" % path)
        files.append((path, os.path.getmtime(path), entries))
    return files


def winners(files):
    best = {}
    for path, mtime, entries in files:
        stem = os.path.basename(path)[: -len(".swiftconstvalues")]
        for entry in entries:
            if not isinstance(entry, dict):
                continue
            name = entry.get("typeName")
            if not name:
                continue
            src = os.path.basename(entry.get("file") or "")
            score = (1 if src == stem + ".swift" else 0, len(entry.get("properties") or []), mtime, path)
            if name not in best or score > best[name][0]:
                best[name] = (score, path)
    return {name: path for name, (_score, path) in best.items()}


def kept_entries(path, entries, owner):
    return [e for e in entries if isinstance(e, dict) and owner.get(e.get("typeName")) == path]


def cmd_list(objects_dir, out_path):
    files = load_files(objects_dir)
    owner = winners(files)
    filtered_dir = out_path + ".filtered"
    shutil.rmtree(filtered_dir, ignore_errors=True)
    chosen = []
    duplicates = set()
    for path, _mtime, entries in files:
        kept = kept_entries(path, entries, owner)
        if not kept:
            duplicates.add(path)
            continue
        if len(kept) != len(entries):
            os.makedirs(filtered_dir, exist_ok=True)
            target = os.path.join(filtered_dir, os.path.basename(path))
            with open(target, "w", encoding="utf-8") as handle:
                json.dump(kept, handle)
            chosen.append(target)
        else:
            chosen.append(path)
    with open(out_path, "w", encoding="utf-8") as handle:
        handle.write("\n".join(sorted(chosen)) + ("\n" if chosen else ""))
    for path in sorted(duplicates):
        print("App Intents: dropped duplicate-only const-values %s" % os.path.basename(path))
    total = sum(len(kept_entries(p, e, owner)) for p, _m, e in files)
    print("App Intents: %d const-values files, %d types" % (len(chosen), total))
    return 0 if chosen and total else 1


def cmd_prune(objects_dir):
    files = load_files(objects_dir)
    owner = winners(files)
    pruned = 0
    for path, _mtime, entries in files:
        kept = kept_entries(path, entries, owner)
        if len(kept) != len(entries):
            with open(path, "w", encoding="utf-8") as handle:
                json.dump(kept, handle)
            removed = sorted({e.get("typeName") for e in entries if isinstance(e, dict)} - {e.get("typeName") for e in kept})
            print("App Intents: pruned duplicate %s from %s" % (", ".join(removed), os.path.basename(path)))
            pruned += 1
    if not pruned:
        print("App Intents: no duplicate const-values in %s" % objects_dir)
    return 0


def cmd_verify(bundle, module):
    root = os.path.join(bundle, "Metadata.appintents")
    actions_path = os.path.join(root, "extract.actionsdata")
    version_path = os.path.join(root, "version.json")
    for path in (actions_path, version_path):
        if not os.path.isfile(path) or os.path.getsize(path) == 0:
            raise SystemExit("missing or empty %s" % path)
    with open(actions_path, encoding="utf-8") as handle:
        data = json.load(handle)
    with open(version_path, encoding="utf-8") as handle:
        version = json.load(handle)
    actions = data.get("actions") or {}
    shortcuts = data.get("autoShortcuts") or []
    if not actions:
        raise SystemExit("%s: extract.actionsdata has no actions" % module)
    if module == "Poki":
        required = {"SendTaskToPokiIntent", "TalkHereIntent", "ReconnectPokiIntent"}
        missing = sorted(required - set(actions))
        if missing:
            raise SystemExit("%s: extract.actionsdata is missing actions %s" % (module, ", ".join(missing)))
        found = {item.get("actionIdentifier") for item in shortcuts if isinstance(item, dict)}
        wanted = {"SendTaskToPokiIntent", "TalkHereIntent"}
        if not wanted <= found:
            raise SystemExit("%s: App Shortcuts missing: %s" % (module, ", ".join(sorted(wanted - found))))
        for item in shortcuts:
            title = (item.get("shortTitle") or {}).get("key", "")
            print("App Shortcuts: %s -> %s (%s)" % (item.get("actionIdentifier"), title, item.get("systemImageName", "")))

    print("App Intents metadata: %s: %d actions, %d App Shortcuts, toolsVersion %s, metadata version %s" % (
        os.path.relpath(bundle), len(actions), len(shortcuts), version.get("toolsVersion"), version.get("version")))
    return 0


def main(argv):
    if len(argv) == 4 and argv[1] == "list":
        return cmd_list(argv[2], argv[3])
    if len(argv) == 4 and argv[1] == "verify":
        return cmd_verify(argv[2], argv[3])
    if len(argv) == 3 and argv[1] == "prune":
        return cmd_prune(argv[2])
    print(__doc__, file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv))
