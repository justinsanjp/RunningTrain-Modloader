# What is and is not in this repository

## Not here, on purpose

**No game content.** No assets, no packages, no `.pak`, `.ucas`, `.utoc`,
`.uasset`, no mapping files, no extracted meshes, textures or audio. Nothing
in this repository came out of the game's installation.

**No third-party binaries.** UE4SS is not bundled; `loader/install.ps1`
downloads it from [its own
releases](https://github.com/UE4SS-RE/RE-UE4SS), and nothing else is shipped
in compiled form.

**No mods.** Not the trains, not their meshes, textures or audio, and no
example packages either. This is the loader; what it loads lives elsewhere.
The format those packages follow is written down in
[docs/MOD_FORMAT.md](docs/MOD_FORMAT.md).

**Not the tools.** The converter, the editor and the package-inspection tools
are a separate release for when they are finished. Some of the documentation
here names them, because that is what the findings were made with.

**No personal data.** No applicant lists, no account data, no e-mail
addresses, no absolute paths from anybody's machine.

## You need the game

This is a mod loader. It is not a game, it does not contain one, and it is
not a way to obtain one. It does nothing without an installed, legitimately
owned copy of RUNNING TRAIN.

## Reverse engineering

`docs/GAME_INTERNALS.md` and `docs/UE4SS_FINDINGS.md` describe structures,
class names and property names observed in the game, which is what makes
interoperable modding possible. They contain descriptions and names, not
copied content.

The loader does not patch, crack, or circumvent anything. It attaches
components to actors the game spawns itself, at runtime, and changes nothing
on disk.

## Trademarks

RUNNING TRAIN, and the names and liveries of real railway operators and
rolling stock, belong to their respective owners. They appear here only to
say what a thing is. This project is unofficial and unendorsed.

## If you are the developer or publisher

You were written to on **18 October 2026 at 05:12 CEST** about this loader
and about releasing it publicly, and this went out on **30 November 2026**.
There has been no reply so far, which is entirely your right — a message
about somebody else's project is easy to miss, and you have a game to build.

It is published in the open rather than passed around quietly, so you can see
exactly what it is and judge it for yourself.

Nothing here is a claim on your work. The loader replaces none of it, writes
nothing into your install, and this repository holds no content of yours.
The licence was written so that nobody can take this and do as they please
with something built on top of your game.

**Discord: `justinsan`** — I am on your Discord too. Write at any time. If
you want this taken down, renamed, restricted, or handled some other way
entirely, say so and that is what will happen.
