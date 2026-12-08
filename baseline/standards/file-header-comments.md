# Start every source file with a one-line header comment

## End result
Every source file in `app/`, `deploy/`, and `.github/` that supports comments starts with a single-line plain-English summary of what the file is for, ending with a period, placed on line 1 or immediately after a required shebang (`#!`) or `# syntax=` directive.

## Snippets
```elixir
# The rule for who may see a poll's results.
defmodule OpenPollStreams.Polls.Visibility do
```

```bash
#!/usr/bin/env bash
# Runs a Mix task in the Mix container.
```

## Exceptions
Markdown files, JSON files, lock files (`mix.lock`), binary files, vendored third-party files (`app/assets/vendor/`), generated build output, and recorded load-test result files (`deploy/loadtest/results/`).
