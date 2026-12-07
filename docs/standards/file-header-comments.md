# Start every source file with a one-line header comment

**Rule:** Start every source file that can hold a comment with one line that says what the file is for, in plain English. Put it at the very top, or directly after a first line that has to stay first (a `#!` line or a `# syntax=` line). A new file gets its header when it is created. The line says what the file is for and not how it works, ends with a full stop and fits on one line.

- **Reason:** The file map, the list of every file with one line on what it does, is meant to be generated from these headers, so a map written by hand does not drift from the code. The Software Engineer approved the practice when the docs agent reported that no source file had one: "Yes. (If this is something that needs to be in the baseline log the gap in notion)". (the Software Engineer)
- **Scope:** Every source file in `app/`, `deploy/` and `.github/` that has a comment syntax: Elixir, HEEx, shell, YAML, Containerfile, Caddyfile, systemd and Quadlet unit files, env examples, CSS and JavaScript that the project wrote. Not covered: Markdown (it describes itself), JSON, lock files, binary files, vendored third-party files, generated output and recorded results.
- **Date:** 2026-11-25
- **Source:** The conversation of 2026-11-25: the docs agent's report listed the missing headers as a decision for the Software Engineer, the controller recommended adding them, and the Software Engineer answered yes.
