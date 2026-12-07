---
project: open-poll-streams
software_engineer: Chandan
standards_enabled: true
knowledge_areas:
  - name: real-time web applications
    level: beginner
  - name: concurrency on the BEAM
    level: beginner
  - name: relational data and PostgreSQL
    level: beginner
  - name: containers and server operations
    level: beginner
  - name: CI/CD
    level: beginner
  - name: web security and abuse resistance
    level: beginner
technologies:
  - name: Elixir
    level: beginner
    compare_with: none
  - name: Phoenix and LiveView
    level: beginner
    compare_with: none
  - name: Ecto and PostgreSQL
    level: beginner
    compare_with: none
  - name: Podman
    level: beginner
    compare_with: none
  - name: Vultr
    level: beginner
    compare_with: none
  - name: GitHub Actions
    level: beginner
    compare_with: none
  - name: Caddy
    level: beginner
    compare_with: none
  - name: Docker Compose files
    level: beginner
    compare_with: none
  - name: Bash scripts
    level: beginner
    compare_with: none
  - name: Tailwind CSS and daisyUI
    level: beginner
    compare_with: none
  - name: HEEx templates
    level: beginner
    compare_with: none
  - name: systemd and Quadlet
    level: beginner
    compare_with: none
  - name: Mermaid
    level: beginner
    compare_with: none
  - name: LiveView in the browser
    level: beginner
    compare_with: none
---

# Reader profile

## What this file is

This file records who the documents in this repository are written for. The header, the block between the two `---` lines at the top, is its machine-readable source: the docs agent (the fresh agent that writes the descriptive documents from the finished code) reads it to decide which basics each document explains. The text below the header explains how to read it and how to change it.

The profile describes the team the documents are written for, not the Software Engineer's own skill. It is also the bar the Software Engineer hires against: "average in Mermaid, advanced in the software delivery process" says both how a document is pitched and who is brought onto the project.

The header has five keys:

| Key | What it holds |
|---|---|
| `project` | The project's name. |
| `software_engineer` | The person who decides. |
| `standards_enabled` | The answer to the intake's one question about standards: whether to build standards from the Software Engineer's preferences over time. The intake is the set of questions asked when a project starts. `true` means the `docs/standards/` folder exists, and its [README](standards/README.md) explains how it fills. |
| `knowledge_areas` | The subjects the project depends on, each with a `level`. |
| `technologies` | The languages, frameworks and tools the project uses, each with a `level` and a `compare_with` setting. |

A `level` tells a document how much to explain to that reader:

| Level | What a document does for that reader |
|---|---|
| `beginner` | The reader is new to it. The document explains from the first line of syntax. |
| `average` | The reader is comfortable programming. The document skips basic syntax and constructs such as loops and variables, and still explains idioms, conventions and sharp edges. |
| `advanced` | The reader is fluent. The document explains only what is specific to this project or non-obvious. |

`compare_with` names a stack the reader already knows, or says `none`. A named stack adds marked "Coming from X" asides that say where the analogy breaks and never replace the explanation native to the technology. `none` means treat the technology as brand new. Every entry here says `none`, so no document in this repository carries such an aside.

Read for this repository, the header says:

- **Beginner:** every entry. That is the technologies Elixir, Phoenix and LiveView, Ecto and PostgreSQL, Podman, Vultr, GitHub Actions, Caddy, Docker Compose files, Bash scripts, Tailwind CSS and daisyUI, HEEx templates, systemd and Quadlet, Mermaid and LiveView in the browser, and the knowledge areas real-time web applications, concurrency on the BEAM, relational data and PostgreSQL, containers and server operations, CI/CD, and web security and abuse resistance. A document explains each from the first line of syntax.
- **Average and advanced:** no entry.

The levels decide only which basics get explained. Detail is always at its maximum and the architecture is always fully documented, so the profile never changes the code, the scope or the architecture. Because: a reader's level shapes the documents only and never lowers what is built.

From the header the docs agent generates three more sections inside this file: who can contribute (the hiring bar, per technology and per knowledge area), prerequisites (what a reader must know before the first chapter) and reading paths by role. It writes them when it writes the docs section.

## Changing it

Edit the header. Leave the generated sections to the docs agent. Because: it regenerates them from the header, so a hand edit would be replaced.

- **The Software Engineer decides every change.** An agent that thinks a level is wrong proposes the change and asks; it does not edit the header. Because: the levels say who the documents are for and who is hired, and both are the Software Engineer's call.
- **A change is a thinking PR.** A thinking PR is the kind of pull request that holds prescriptive documents: the spec, the plan, decisions, standards updates, the playbooks and this file. Because: the profile is a prescriptive input that decides how every descriptive document is pitched, so it is read for intent and soundness before any document is regenerated from it, and apart from code and descriptions. Git keeps the history of the profile, so the file holds only the current answers.
- **A technology needs an entry before the docs agent writes about it.** An entry is a `name`, a `level` and a `compare_with`. A knowledge area needs a `name` and a `level`. A docs agent that finds a technology with no entry stops and asks the Software Engineer. Because: without an entry it cannot know how much of the technology the reader already knows, and a guessed level either repeats what the reader knows or leaves out what they need.
- **The docs agent regenerates what depends on the header.** That is the three generated sections and the lessons whose basics a change would add or remove, in a docs-only stack of description PRs above the thinking PR. Because: documents pitched at the old level contradict the new header until they are regenerated.

<!-- The docs agent adds three sections below, generated from the header (standard/04-reader-profile.md, "What is generated from it"): who can contribute, prerequisites, and reading paths by role. Do not edit them by hand: change the header, and they are regenerated. -->
