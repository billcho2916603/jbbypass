// Optional developer helper. Requires: npm install tree-sitter tree-sitter-swift
// Run from a directory where those modules resolve (or set NODE_PATH to that node_modules):
//   node scripts/check-swift-syntax.cjs
const fs = require('fs');
const path = require('path');
const Parser = require('tree-sitter');
const Swift = require('tree-sitter-swift');
const parser = new Parser();
parser.setLanguage(Swift);
const root = path.resolve(__dirname, '..', 'DSHMobile');
function walk(dir) {
  let out = [];
  for (const entry of fs.readdirSync(dir, { withFileTypes: true })) {
    const full = path.join(dir, entry.name);
    if (entry.isDirectory()) out = out.concat(walk(full));
    else if (entry.name.endsWith('.swift')) out.push(full);
  }
  return out;
}
let bad = 0;
for (const file of walk(root)) {
  const src = fs.readFileSync(file, 'utf8');
  const tree = parser.parse(src);
  const errors = [];
  function visit(node) {
    if (node.type === 'ERROR' || node.isMissing) {
      errors.push({
        type: node.type,
        missing: node.isMissing,
        start: node.startPosition,
        end: node.endPosition,
        text: src.slice(Math.max(0, node.startIndex - 40), Math.min(src.length, node.endIndex + 40)).replace(/\n/g, ' ')
      });
    }
    for (const child of node.children) visit(child);
  }
  visit(tree.rootNode);
  if (errors.length) {
    bad += 1;
    console.log('FILE', path.relative(root, file), 'errors', errors.length);
    for (const error of errors.slice(0, 8)) console.log(' ', JSON.stringify(error));
  }
}
console.log('done; files with syntax errors:', bad);
if (bad > 0) process.exit(1);
