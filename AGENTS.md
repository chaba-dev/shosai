# Version control

- Use `.agents/dev jj` for repository version-control operations, including status, diffs, logs, and commits. It guarantees that the Nix-provided Jujutsu binary is available in non-login shells.
- Use Git only when an external integration specifically requires a Git command.
- This checkout is colocated with Git. Before a Git-only integration, point the intended JJ bookmark at the integration revision, run `.agents/dev jj git export`, and, when the integration requires an attached `HEAD`, run `git switch <branch>` immediately before it. Do not use Git staging, reset, or rebase commands.

# Commit messages

- Use Conventional Commit titles: `<type>(optional-scope): <description>`.
- Allowed types are `feat`, `fix`, `doc`, `docs`, `test`, `ci`, `refactor`, `perf`, `chore`, `revert`, `style`, and `security`.
- Use `docs(plan): ...` for planning-only changes; these are excluded from changelogs and version inference.
- Use `!` or a `BREAKING CHANGE:` footer for breaking changes.
- Pull request titles are validated because squash merges use the title as the commit message. Keep this list aligned with `.github/workflows/commits.yml` and `cliff.toml`.

# Design system

- Follow `docs/typography.md` when adding, replacing, or applying fonts in the application or website.
- Follow `docs/design-system.md` when designing or building Shōsai interface: its tokens, components, words and reading-surface rules. Preview it with `make design-system`; regenerate `docs/design-system/tokens.css` with `make design-system-css` after editing its `tokens.json`.

# Flutter architecture

- Follow `docs/flutter-architecture.md` for Flutter reader, engine and application-core work.
- Preserve the Elm boundary: widgets render immutable model state and dispatch typed messages; message handling computes transitions and starts controller-owned effects; effects report results by dispatching typed completion messages.
- Never mutate reader model state from a widget, timer, future completion, or bridge callback. Guard asynchronous completions with the document generation and operation revision that started them.
- Route dialogs and other platform effects through controller-injected adapters. Widgets dispatch intent messages and never await effects themselves.
- Keep document parsing, durable anchors, persistence, and resource admission in the Dart document engines and the Dart application core (`packages`, `lib/reader/pdf`, `lib/core`). Flutter widgets own presentation, gestures, focus, navigation, and platform UI adapters. The application is Dart only: do not add Rust code.
- On every platform, including desktop, do not download, load, or run code that was not in the Shōsai build. Follow the [extension boundary](docs/flutter-architecture.md#extension-boundary) for files and services.
