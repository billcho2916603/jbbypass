const fs = require("fs"), vm = require("vm");
const helper = fs.readFileSync("dsh-compat-proxy/compat-regexp.js", "utf8");
const ctx = vm.createContext({ console });
vm.runInContext(helper, ctx);
const make = (pattern, flags) => vm.runInContext("new __dshCompatRegExp(" + JSON.stringify(pattern) + "," + JSON.stringify(flags) + ")", ctx);
const patterns = [
  ["(?<!\\S)\\/", "gu"],
  ["(?<!\\S)(@\"[^\"\\n]+\"|@[^\\s]+)", "gu"],
  ["(?<!\\S)\\/([\\w-]+)(?!\\S)", "gu"],
  ["(?<=^|\\s|\\p{P}|\\p{S})([-.\\w+]+)@([-\\w]+(?:\\.[-\\w]+)+)", "gu"],
];
const samples = [
  "hello /skill foo /skill-bar \\/not /? /",
  "cmd /fix now, then /other and /z",
  "mail me: foo.bar+tag@example.com, x@y.io; (@bob) and @alice and \"@quoted name\" test",
  "中文，foo@example.com；a@b.co.uk ！ @用户 /技能 开始",
  "no boundary: a/b c@d.com x/y /z",
  "\n/next line\nfoo@bar.com\n",
  "\u{1F600}foo@bar.com \u{1F600}/cmd",
];
let fails = 0;
function normMatch(m) { return m ? { arr: Array.from(m), index: m.index, groups: m.groups, lastIndex: m.regexp ? m.regexp.lastIndex : undefined } : null; }
for (const [pat, flags] of patterns) {
  const native = new RegExp(pat, flags);
  const compat = make(pat, flags);
  for (const s of samples) {
    // exec sequences
    native.lastIndex = 0; compat.lastIndex = 0;
    for (let i=0;i<20;i++) {
      const a = native.exec(s), b = compat.exec(s);
      const sa = a ? JSON.stringify([Array.from(a), a.index, native.lastIndex]) : "null";
      const sb = b ? JSON.stringify([Array.from(b), b.index, compat.lastIndex]) : "null";
      if (sa !== sb) { fails++; console.log("EXEC MISMATCH", pat, JSON.stringify(s), "\n native", sa, "\n compat", sb); break; }
      if (!a) break;
      if (a[0] === "") { native.lastIndex++; compat.lastIndex++; }
    }
    // test with lastIndex
    native.lastIndex = 1; compat.lastIndex = 1;
    const ta = native.test(s), tb = compat.test(s);
    if (ta !== tb || native.lastIndex !== compat.lastIndex) { fails++; console.log("TEST MISMATCH", pat, JSON.stringify(s), ta, tb, native.lastIndex, compat.lastIndex); }
    // String methods
    const nReg = new RegExp(pat, flags), cReg = make(pat, flags);
    const nMatch = s.match(nReg), cMatch = s.match(cReg);
    if (JSON.stringify(nMatch && Array.from(nMatch), null, 0) !== JSON.stringify(cMatch && Array.from(cMatch), null, 0)) { fails++; console.log("MATCH MISMATCH", pat, JSON.stringify(s), nMatch && Array.from(nMatch), cMatch && Array.from(cMatch)); }
    const nRep = s.replace(new RegExp(pat, flags), "[$&]"), cRep = s.replace(make(pat, flags), "[$&]");
    if (nRep !== cRep) { fails++; console.log("REPLACE MISMATCH", pat, JSON.stringify(s), JSON.stringify(nRep), JSON.stringify(cRep)); }
    const nAll = Array.from(s.matchAll(new RegExp(pat, flags)), m => [Array.from(m), m.index]);
    const cAll = Array.from(s.matchAll(make(pat, flags)), m => [Array.from(m), m.index]);
    if (JSON.stringify(nAll) !== JSON.stringify(cAll)) { fails++; console.log("MATCHALL MISMATCH", pat, JSON.stringify(s), JSON.stringify(nAll), JSON.stringify(cAll)); }
  }
  // non-global test / sticky / source
  const ngN = new RegExp(pat, flags.replace("g","")), ngC = make(pat, flags.replace("g",""));
  for (const s of samples) {
    const a = ngN.exec(s), b = ngC.exec(s);
    if (JSON.stringify(a && [Array.from(a), a.index]) !== JSON.stringify(b && [Array.from(b), b.index])) { fails++; console.log("NONGLOBAL MISMATCH", pat, JSON.stringify(s)); }
  }
  console.log("pattern tested:", pat, "source:", compat.source === pat, "flags:", compat.flags === flags, "instanceof RegExp:", vm.runInContext("(function(x){return x instanceof RegExp})", ctx)(compat), "toString:", compat.toString());
}
console.log(fails === 0 ? "COMPAT REGEXP TESTS PASSED" : "FAILS " + fails);
process.exit(fails ? 1 : 0);

