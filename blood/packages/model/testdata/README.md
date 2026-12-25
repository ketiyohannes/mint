# Electron's own files

`electron/` holds the JSON Electron mint writes, made by Electron's code with the Demo tutor:
`settings.json`, and four classes with their `class.json`, `state/*.json` and `sources/*/doc.json`.

- `course/`: started with materials; intake chat, plan and a revised plan, quiz, code (answered),
  diagram and lesson widgets, a finished lesson, side chats on a passage, a message and a diagram,
  a highlight and a sticky note, notes, a glossary term, records and suggested trusted sources.
- `bare/`: a course with no materials, where mint suggests trusted sources (the `sources` widget).
- `simple/`: a simple class with its contents list. `quick/`: a quick course (the `course` widget).
- `older/`: `simple/class.json` without `mode`, as classes made before modes were.

`records_tests.blood` decodes every file and checks that writing it again means the same.

To make them again, from the repository root, with Electron mint's `node_modules` installed (a
checkout's own, or a link to one, which is removed after):

```sh
node node_modules/vitest/vitest.mjs run --config blood/packages/model/testdata/generate.config.mjs
```

Ids and times change on every run; the tests do not depend on them.

`unknown/` holds two files written by hand with keys mint does not know at several depths (a
newer mint's fields), for `unknown_tests.blood`: they must survive edits, insertions, removals
and reordering, and a number Blood would write as `200.0` must stay `200`.
