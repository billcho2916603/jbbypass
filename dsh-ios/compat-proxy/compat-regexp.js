function __dshCompatRegExp(pattern, flags) {
  var N = __dshCompatRegExp._N || (__dshCompatRegExp._N = RegExp);
  var C = __dshCompatRegExp._C;
  if (!C) {
    function parseLeading(src) {
      if (src.slice(0, 4) !== "(?<=" && src.slice(0, 4) !== "(?<!") return null;
      var i = 4, depth = 1, inClass = false;
      for (; i < src.length; i++) {
        var ch = src.charAt(i);
        if (ch === "\\") { i++; continue; }
        if (inClass) { if (ch === "]") inClass = false; continue; }
        if (ch === "[") { inClass = true; continue; }
        if (ch === "(") depth++;
        else if (ch === ")") { depth--; if (depth === 0) break; }
      }
      if (depth !== 0) return null;
      var negative = src.charAt(3) === "!";
      var inner = src.slice(4, i);
      var remaining = src.slice(i + 1);
      var alts = [], start = 0, d = 0, cls = false;
      for (var j = 0; j <= inner.length; j++) {
        var c = j < inner.length ? inner.charAt(j) : "|";
        if (j < inner.length) {
          if (c === "\\") { j++; continue; }
          if (cls) { if (c === "]") cls = false; continue; }
          if (c === "[") { cls = true; continue; }
          if (c === "(") d++;
          else if (c === ")") d--;
        }
        if (c === "|" && d === 0) { alts.push(inner.slice(start, j)); start = j + 1; }
      }
      return { negative: negative, alts: alts, remaining: remaining };
    }
    function prevChar(input, pos, unicode) {
      if (pos <= 0) return null;
      if (unicode && pos >= 2) {
        var low = input.charCodeAt(pos - 1), high = input.charCodeAt(pos - 2);
        if (low >= 0xDC00 && low <= 0xDFFF && high >= 0xD800 && high <= 0xDBFF) return input.slice(pos - 2, pos);
      }
      return input.charAt(pos - 1);
    }
    function advanceIndex(input, pos, unicode) {
      if (!unicode || pos >= input.length) return pos + 1;
      var c = input.charCodeAt(pos);
      if (c >= 0xD800 && c <= 0xDBFF && pos + 1 < input.length) {
        var d = input.charCodeAt(pos + 1);
        if (d >= 0xDC00 && d <= 0xDFFF) return pos + 2;
      }
      return pos + 1;
    }
    function isSingleAtom(alt) {
      return /^(?:\\[sSdDwW]|\\[pP]\{[^}]+\}|\\u[0-9a-fA-F]{4}|\\x[0-9a-fA-F]{2}|\\c[A-Za-z]|\\[^a-zA-Z0-9]|\[[^\]]*\]|[^\\()[\]{}*+?|^$])$/.test(alt);
    }
    C = class CompatRegExp extends N {
      constructor(p, f, parsed) {
        var src, fl;
        if (p && p.__dshCompatRegex === true) {
          src = p.__dshOriginalSource;
          fl = f === undefined ? p.flags : String(f);
        } else if (p instanceof N) {
          src = p.source;
          fl = f === undefined ? p.flags : String(f);
        } else {
          src = String(p === undefined ? "" : p);
          fl = f === undefined ? "" : String(f);
        }
        var parsedLocal = parsed || parseLeading(src);
        if (!parsedLocal) {
          super(src, fl);
          this.__dshCompatRegex = false;
          this.__dshOriginalSource = src;
          this.__dshMatcher = null;
          return;
        }
        super(parsedLocal.remaining, fl);
        this.__dshCompatRegex = true;
        this.__dshOriginalSource = src;
        this.__dshLookbehind = parsedLocal;
        this.__dshMatcher = new N(parsedLocal.remaining, fl + (/[gy]/.test(fl) ? "" : "g"));
        var cleanFlags = fl.replace(/[gyd]/g, "");
        var unicode = /[uv]/.test(fl);
        this.__dshLookbehind.compiled = parsedLocal.alts.map(function (alt) {
          if (alt === "^") return { start: true };
          if (isSingleAtom(alt)) return { single: new N("^(?:" + alt + ")$", cleanFlags) };
          return { prefix: new N("(?:" + alt + ")$", cleanFlags) };
        });
        this.__dshLookbehind.multiline = fl.indexOf("m") !== -1;
        this.__dshLookbehind.unicode = unicode;
      }
      get source() { return this.__dshOriginalSource || super.source; }
      exec(str) {
        var lb = this.__dshLookbehind;
        if (!lb) return super.exec(str);
        var input = String(str);
        var global = this.global || this.sticky;
        var sticky = this.sticky;
        var matcher = this.__dshMatcher;
        var start = global ? Number(this.lastIndex) || 0 : 0;
        if (start < 0 || start > input.length) { if (global) this.lastIndex = 0; return null; }
        var unicode = lb.unicode;
        var searchStart = start;
        while (searchStart <= input.length) {
          matcher.lastIndex = searchStart;
          var m = matcher.exec(input);
          if (!m) { if (global) this.lastIndex = 0; return null; }
          var pos = m.index;
          var any = false, prev = null, prevReady = false;
          for (var i = 0; i < lb.compiled.length; i++) {
            var part = lb.compiled[i], hit;
            if (part.start) {
              hit = pos === 0 || (lb.multiline && /[\n\r\u2028\u2029]/.test(input.charAt(pos - 1)));
            } else {
              if (!prevReady) { prev = prevChar(input, pos, unicode); prevReady = true; }
              if (prev === null) hit = false;
              else if (part.single) hit = part.single.test(prev);
              else hit = part.prefix.test(input.slice(0, pos));
            }
            if (hit) { any = true; break; }
          }
          if (lb.negative ? !any : any) {
            if (global || sticky) this.lastIndex = pos + m[0].length;
            return m;
          }
          if (sticky) { this.lastIndex = 0; return null; }
          var next = advanceIndex(input, pos, unicode);
          searchStart = next > searchStart ? next : searchStart + 1;
          if (searchStart > input.length) { if (global) this.lastIndex = 0; return null; }
        }
        if (global) this.lastIndex = 0;
        return null;
      }
      test(str) { return this.exec(str) !== null; }
    };
    __dshCompatRegExp._C = C;
  }
  var src, fl;
  if (pattern && pattern.__dshCompatRegex === true) {
    src = pattern.__dshOriginalSource;
    fl = flags === undefined ? pattern.flags : String(flags);
  } else if (pattern instanceof N) {
    src = pattern.source;
    fl = flags === undefined ? pattern.flags : String(flags);
  } else {
    src = String(pattern === undefined ? "" : pattern);
    fl = flags === undefined ? "" : String(flags);
  }
  var looksBehind = src.indexOf("(?<=") !== -1 || src.indexOf("(?<!") !== -1;
  if (!looksBehind) return new N(src, fl);
  return new C(pattern, flags);
}
