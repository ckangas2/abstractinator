/* ==========================================================================
   classic2.js -- "Classic v2", a hidden look while it is being tried out.

   Off unless the address says so, and never saved:
     ?look=classic2         dark
     ?look=classic2-light   light home page (results stay dark for now)
   Everyone else sees the site exactly as before.

   It puts class "c2" (and "c2-light") on <html>, which switches on
   www/classic2.css, and lets the header's tool links open the same
   explainers as the feature cards (which this look hides) by clicking them.
   Loaded in <head> after gotham.js, before the first paint.
   ========================================================================== */
(function () {
  "use strict";
  var m = /[?&]look=(classic2(?:-light)?)(?:&|$)/.exec(window.location.search);
  if (!m) return;

  var root = document.documentElement;
  root.classList.remove("gotham");
  root.classList.add("c2");
  if (m[1] === "classic2-light") root.classList.add("c2-light");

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
