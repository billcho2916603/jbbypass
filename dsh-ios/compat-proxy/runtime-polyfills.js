(function () {
  // Safari 16.0-16.3 lacks URL.canParse (Safari 17) and URL.parse (Safari 18).
  // DSH's markdown/path renderer calls URL.canParse unconditionally, which made
  // assistant text bodies disappear on iOS 16.1 with an uncaptured TypeError.
  try {
    if (typeof URL !== "undefined") {
      if (typeof URL.canParse !== "function") {
        var canParse = function (url, base) {
          try { new URL(url, base); return true; } catch (e) { return false; }
        };
        try { Object.defineProperty(URL, "canParse", { value: canParse, writable: true, configurable: true }); }
        catch (e) { URL.canParse = canParse; }
      }
      if (typeof URL.parse !== "function") {
        var parse = function (url, base) {
          try { return new URL(url, base); } catch (e) { return null; }
        };
        try { Object.defineProperty(URL, "parse", { value: parse, writable: true, configurable: true }); }
        catch (e) { URL.parse = parse; }
      }
    }
  } catch (e) {}
})();
