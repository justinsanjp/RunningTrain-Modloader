# Security

## Scope

This project loads and runs Lua inside a running game process. Two things
are worth reporting:

1. **The loader doing damage.** Anything that makes RTModLoader write
   outside the game's `Mods` folder, modify stock game files, or crash in a
   way that loses a save.
2. **A mod escaping containment.** Script mods are wrapped so one that
   throws is switched off rather than taking the loader down. A way to get
   past that wrapping, or to make the loader run a file it was not asked to,
   is a bug worth reporting.

What is *not* a vulnerability: a script mod reaching the engine. That is what
a script mod is. The wrapping contains mistakes, not intent, and the README
says so. Do not run a script mod you have not read.

## Reporting

Open a **private security advisory** through this repository's Security tab.
That keeps it out of the public issue list until it is fixed.

If the advisory route is unavailable, open an ordinary issue saying only that
you have found something and how to be reached — no details in the open.

Please give it a reasonable period before publishing. This is a side project
maintained by one person, so an answer takes days rather than hours.

## Please do not

- Attack other people's machines or game sessions.
- Post anything that circumvents the game's own protections, or that would
  help somebody obtain the game without buying it. That is out of scope here
  and will be removed.
