"""Windows-style file lookup for the build and test tools.

Every one of these tools names the game's files the way the 1996 code does:
DAYTONA.EXE, RES_USA.DLL, DAYTONA.INI. On the Windows machines the game was
installed on, case did not matter, so a tree copied off a CD, unzipped, or
rsynced from a Windows box can legitimately hold "daytona.exe" instead. Rejecting
such a tree would be this project inventing a requirement the game never had.

This is only about finding a file. Whether the file is the right one is still
decided by config/fingerprints.json.
"""

import os


def resolve(directory, name):
    """Path of `name` inside `directory`, ignoring case as a last resort.

    Returns the path as spelled when nothing matches, so the caller's "missing"
    message points at the name the code asked for.
    """
    exact = os.path.join(directory, name)
    if os.path.isfile(exact):
        return exact

    try:
        entries = os.listdir(directory)
    except OSError:
        return exact

    wanted = name.lower()
    for entry in sorted(entries):
        if entry.lower() == wanted:
            candidate = os.path.join(directory, entry)
            if os.path.isfile(candidate):
                return candidate
    return exact


def exists(directory, name):
    return os.path.isfile(resolve(directory, name))
