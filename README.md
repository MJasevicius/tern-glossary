# Glossary for Tern

A [Tern](https://github.com/stencil-hq/tern) plugin that marks your own glossary terms in omp replies.

- Terms you keep in a glossary file get a thin underline in omp replies.
- Hover a term: the widget bar shows a one-line explanation.
- Click a term: a card opens with the longer description, aliases, tags and links.
- Select a word and press ⌃⌥⌘G: omp opens in a new tab and writes the entry for you, using the reply around the word.

## Install

```sh
tern plugin install github.com/MJasevicius/tern-glossary
```

Or clone it and link the folder, so edits take effect on reload:

```sh
git clone https://github.com/MJasevicius/tern-glossary
tern plugin link tern-glossary
```

Then run **Glossary: Add widget to the widget bar** from the palette.

## Commands

| Command | Shortcut | What it does |
| --- | --- | --- |
| Glossary: Define selected term with omp | ⌃⌥⌘G | Opens omp in a new tab to write the short line and the description |
| Glossary: Add or update term by hand… | | Asks for the term, the short line, then the description |
| Glossary: Look up term… | | Pick a term and open its card |
| Glossary: Explain last hovered term | | Opens the card of the term shown in the widget bar |
| Glossary: Edit glossary file | | Opens the JSON file |
| Glossary: Reload and mark again | | Reads the file again and redraws every mark |
| Glossary: Turn marks on or off | | Hides or shows the underlines |
| Glossary: Add widget to the widget bar | | Places the widget |

Tern's plugin API can't add items to the right-click menu, so defining a term uses the shortcut or the palette.

## Defining a term with omp

1. Select a word in an omp reply and press ⌃⌥⌘G. Without a usable selection, it asks for the term.
2. omp starts in a new tab, in the chat's folder. Its prompt holds the term, the reply text around it and the existing entry, if any.
3. omp writes the entry to a file in `~/.config/tern-glossary/inbox/`.
4. When omp's turn ends, the plugin checks the file and saves it into the glossary. A toast shows the short line.
5. To change it, ask omp in that tab. It writes the file again and the plugin saves it again.

If the file is invalid, the plugin asks omp to fix it, at most twice. Closing the tab deletes the inbox file.

## The glossary file

`~/.config/tern-glossary/glossary.json`:

```json
{
  "version": 1,
  "options": { "mark": "first", "tone": "info", "max_notes_per_pane": 400 },
  "terms": [
    {
      "term": "PR",
      "aliases": ["pull request"],
      "short": "A proposed change to a repo, reviewed before merge",
      "definition": "Pull request: a proposed change to a repository. Reviewers approve it, CI runs on it, then it is merged.",
      "tags": ["git"],
      "links": ["https://docs.github.com/pull-requests"]
    }
  ]
}
```

| Field | Required | Meaning |
| --- | --- | --- |
| `term` | yes | The word to mark |
| `definition` | yes | The longer description, Markdown, shown in the card |
| `short` | no | One plain line, at most 70 characters, shown in the widget bar. Without it, the first sentence of `definition` is used |
| `aliases` | no | Other spellings to mark |
| `case` | no | `smart` (default), `sensitive` or `insensitive` |
| `plural` | no | `false` stops plurals from matching |
| `tags`, `links` | no | Shown in the card |

Options:

| Option | Default | Meaning |
| --- | --- | --- |
| `mark` | `first` | `first` marks a term once per block of reply text; `all` marks every time |
| `tone` | `info` | Underline color: `accent`, `info`, `success`, `warning`, `error`, `pending`, `neutral`, `muted`, `user` |
| `max_notes_per_pane` | `400` | Most marks per chat, newest replies first |

The file is read again when a reply finishes, when you switch to an agent tab and on **Reload**. If it has an error, a toast says so and the last good version stays loaded. Adding a term is refused until the file is fixed.

## Matching

- Acronyms (all capitals) match exact case. A plain `s` plural counts: `PRs`.
- Other words ignore case and accept `s` and `es` plurals.
- The longer term wins when two overlap.
- Thinking, tool output, your own prompts, code blocks, inline code and URLs are skipped.

## Limits

- Works in omp's native chat view only. `tern plain omp` and ACP agents get no marks.
- Marks appear when a reply finishes, not while it streams.

## Tests

Run inside a Tern pane; the tests run in Tern's Lua VM:

```sh
./scripts/test.sh
```
