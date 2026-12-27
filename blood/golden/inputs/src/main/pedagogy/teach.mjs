// Edge cases of the "## " section split: frontmatter that closes at once, headings of only
// spaces, line breaks inside and after a heading, a repeated heading, and CRLF text.
export default {
  parseSections: [
    ['---\n---\n## A\nx\n'],
    ['---\n\n---\n## A\nx\n'],
    ['---\nname: x\n## A\nno end to the frontmatter\n'],
    ['## A\none\n## A\ntwo\n## B\nthree'],
    ['##  \nspace heading\n##   \t\nspaces and a tab\n'],
    ['## A\rB\nnot a heading\n## C\r\nCRLF heading\r\nbody\r\n'],
    ['## \u2028\nline separator\n## D\u2028\nafter\n## E é 😀  \nunicode\n'],
    ['##\nno space\n## \nempty\n### three\n#  one\n'],
    ['preamble only\n'],
    ['']
  ]
}
