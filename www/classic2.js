/* ==========================================================================
   classic2.js -- "Classic v2", a hidden look while it is being tried out.

   Off unless the address says so, and never saved:
     ?look=classic2         new layout (tools in a header), dark
     ?look=classic2-light   the same, light home page
     ?look=clean            today's layout, new style, dark
     ?look=clean-light      the same, light home page
   (classic2-light covers the home page only; clean-light covers it all.)
   Everyone else sees the site exactly as before.

   It puts class "c2" (and "c2-light") on <html>, which switches on
   www/classic2.css, and lets the header's tool links open the same
   explainers as the feature cards (which this look hides) by clicking them.
   Loaded in <head> after gotham.js, before the first paint.
   ========================================================================== */
(function () {
  "use strict";
  var m = /[?&]look=(classic2|clean)(-light)?(?:&|$)/.exec(window.location.search);
  if (!m) return;

  var root = document.documentElement;
  root.classList.remove("gotham");
  root.classList.add("c2");
  if (m[1] === "clean") root.classList.add("c2-keep");   // today's layout, new style
  if (m[2]) root.classList.add("c2-light");

  // Header links: <a data-c2-open="card_dedup"> clicks the hidden card's
  // Shiny actionLink, so the explainer and its "Try it" button are the same.
  document.addEventListener("click", function (e) {
    var link = e.target.closest ? e.target.closest("[data-c2-open]") : null;
    if (!link) return;
    e.preventDefault();
    var target = document.getElementById(link.getAttribute("data-c2-open"));
    if (target) target.click();
  });
})();
