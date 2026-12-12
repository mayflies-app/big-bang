// Keep Markdown rendering synchronous while deferring library initialization
// until a note actually uses math or a code fence with a language.
module.exports = {
  get katex() { return require('katex'); },
  get highlight() { return require('highlight.js'); }
};
