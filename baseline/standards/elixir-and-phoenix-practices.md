# Follow official Elixir, Phoenix, Phoenix LiveView, and Ecto practices

## End result
Application code, templates, schemas, LiveViews, and tests follow the official documentation and idioms of Elixir, Phoenix, Phoenix LiveView, and Ecto for the versions pinned in `app/mix.exs` and `deploy/dev/versions.env` (alongside the project guidelines in `app/AGENTS.md`).

## Snippets
```elixir
# Assign forms with to_form/2 and render streams with phx-update="stream"
assign(socket, form: to_form(changeset, as: "poll"))
```

## Exceptions
None.
